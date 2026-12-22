import Foundation
import CoreMedia
import AVFoundation
import Accelerate

/// Coordinates System Audio + Microphone streams on a continuous 20 ms heartbeat grid so MediaMuxer never sees timestamp gaps or dropouts.
public final class AudioPipelineCoordinator: @unchecked Sendable {
    public static let sampleRate: Double = MBSStandardAudioFormat.sampleRate
    public static let channels: Int = Int(MBSStandardAudioFormat.channelCount)
    public static let chunkFrames: Int = MBSStandardAudioFormat.chunkFrames

    public var onPacketReady: (@Sendable (AudioTrackPacket) -> Void)?
    public var onMeterSnapshot: (@Sendable (AudioMeterSnapshot) -> Void)?
    public var onSystemAudioStallDetected: (@Sendable (Bool) -> Void)?

    private let systemRing = StereoAudioRingBuffer(capacityFrames: Int(MBSStandardAudioFormat.sampleRate) * 4)
    private let micRing = StereoAudioRingBuffer(capacityFrames: Int(MBSStandardAudioFormat.sampleRate) * 4)
    private let systemResampler = AudioResampler()

    private let timerQueue = DispatchQueue(label: "com.mbs.audiopipeline.ticker", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    private let stateLock = NSLock()
    private var isRunning = false
    private var isPaused = false
    private var captureSystemAudio = true
    private var captureMicrophone = true
    private var micMuted = false
    private var systemGain: Float = 1.0
    private var micGain: Float = 1.0
    private var separateTracks = false

    private var chunkIndex: Int64 = 0
    private var lastSystemPacketTime: CFAbsoluteTime = 0
    private var didReportStall = false
    private var meterEmitCounter = 0
    private var receivedSystemBuffersCount: Int64 = 0
    private var receivedMicBuffersCount: Int64 = 0

    // Pre-allocated scratch buffers for zero-allocation mixing on tick
    private var sysScratch = [Float](repeating: 0, count: chunkFrames * channels)
    private var micScratch = [Float](repeating: 0, count: chunkFrames * channels)
    private var mixScratch = [Float](repeating: 0, count: chunkFrames * channels)
    private let audioFormatDescription: CMAudioFormatDescription

    public init() {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: MBSStandardAudioFormat.bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: MBSStandardAudioFormat.bytesPerFrame,
            mChannelsPerFrame: MBSStandardAudioFormat.channelCount,
            mBitsPerChannel: MBSStandardAudioFormat.bitsPerChannel,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        self.audioFormatDescription = desc!
    }

    public func configure(
        captureSystemAudio: Bool,
        captureMicrophone: Bool,
        systemGain: Float,
        micGain: Float,
        micMuted: Bool,
        separateTracks: Bool
    ) {
        stateLock.lock()
        self.captureSystemAudio = captureSystemAudio
        self.captureMicrophone = captureMicrophone
        self.systemGain = systemGain
        self.micGain = micGain
        self.micMuted = micMuted
        self.separateTracks = separateTracks
        stateLock.unlock()
    }

    public func setPaused(_ paused: Bool) {
        stateLock.lock()
        isPaused = paused
        if paused {
            systemRing.reset()
            micRing.reset()
        }
        stateLock.unlock()
    }

    public func start() {
        stateLock.lock()
        guard !isRunning else {
            stateLock.unlock()
            return
        }
        isRunning = true
        isPaused = false
        chunkIndex = 0
        lastSystemPacketTime = CFAbsoluteTimeGetCurrent()
        didReportStall = false
        receivedSystemBuffersCount = 0
        receivedMicBuffersCount = 0
        systemRing.reset()
        micRing.reset()
        stateLock.unlock()

        let t = DispatchSource.makeTimerSource(flags: .strict, queue: timerQueue)
        t.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in
            self?.processTick()
        }
        timer = t
        t.resume()
    }

    public func stop() {
        stateLock.lock()
        guard isRunning else {
            stateLock.unlock()
            return
        }
        let sysCount = receivedSystemBuffersCount
        let micCount = receivedMicBuffersCount
        isRunning = false
        stateLock.unlock()

        MBSLog.audio.info("AudioPipeline stopped: sysBuffers=\(sysCount), micBuffers=\(micCount)")
        MBSLog.trace("audio", "AudioPipeline stopped: sysBuffers=\(sysCount), micBuffers=\(micCount)")

        timer?.cancel()
        timer = nil
        systemRing.reset()
        micRing.reset()
    }

    public func pushSystemAudio(sampleBuffer: CMSampleBuffer) {
        guard let samples = systemResampler.convert(sampleBuffer: sampleBuffer), !samples.isEmpty else {
            return
        }
        pushSystemAudioSamples(samples)
    }

    public func pushSystemAudioSamples(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        stateLock.lock()
        let active = isRunning && !isPaused && captureSystemAudio
        let shouldEmitPreview = !isRunning
        if active {
            receivedSystemBuffersCount += 1
            if receivedSystemBuffersCount == 1 {
                let (lvl, _) = AudioMeterMath.computeLevel(samples: samples)
                MBSLog.audio.info("First system audio packet received (samples=\(samples.count))")
                MBSLog.trace("audio", "First system audio packet received (samples=\(samples.count), level=\(lvl))")
            }
            lastSystemPacketTime = CFAbsoluteTimeGetCurrent()
            if didReportStall {
                didReportStall = false
                onSystemAudioStallDetected?(false)
            }
        }
        stateLock.unlock()

        if shouldEmitPreview {
            let (level, clip) = AudioMeterMath.computeLevel(samples: samples)
            onMeterSnapshot?(AudioMeterSnapshot(systemLevel: level, systemClipping: clip, micLevel: 0, micClipping: false))
        }

        guard active else { return }
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                systemRing.write(frames: base, frameCount: samples.count / Self.channels)
            }
        }
    }

    public func pushMicrophoneSamples(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        stateLock.lock()
        let active = isRunning && !isPaused && captureMicrophone && !micMuted
        if active {
            receivedMicBuffersCount += 1
            if receivedMicBuffersCount == 1 {
                MBSLog.audio.info("First microphone audio packet received (samples=\(samples.count))")
            }
        }
        stateLock.unlock()
        guard active else { return }

        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                micRing.write(frames: base, frameCount: samples.count / Self.channels)
            }
        }
    }

    /// Exposed internally for deterministic testing of heartbeat ticks.
    public func emitSingleTickForTesting() {
        processTick()
    }

    private func processTick() {
        stateLock.lock()
        guard isRunning else {
            stateLock.unlock()
            return
        }
        if isPaused {
            stateLock.unlock()
            return
        }
        let sysEnabled = captureSystemAudio
        let micEnabled = captureMicrophone && !micMuted
        let sysGain = systemGain
        let mGain = micGain
        let split = separateTracks
        let currentChunk = chunkIndex
        chunkIndex += 1

        let now = CFAbsoluteTimeGetCurrent()
        let stalled = sysEnabled && (now - lastSystemPacketTime > 2.5) && systemRing.availableFrames == 0
        if stalled && !didReportStall {
            didReportStall = true
            onSystemAudioStallDetected?(true)
        }
        stateLock.unlock()

        let sampleCount = Self.chunkFrames * Self.channels

        sysScratch.withUnsafeMutableBufferPointer { dst in
            if sysEnabled {
                systemRing.read(into: dst.baseAddress!, frameCount: Self.chunkFrames)
            } else {
                dst.initialize(repeating: 0)
            }
        }

        micScratch.withUnsafeMutableBufferPointer { dst in
            if micEnabled {
                micRing.read(into: dst.baseAddress!, frameCount: Self.chunkFrames)
            } else {
                dst.initialize(repeating: 0)
            }
        }

        if sysEnabled && sysGain != 1.0 {
            var g = sysGain
            vDSP_vsmul(sysScratch, 1, &g, &sysScratch, 1, vDSP_Length(sampleCount))
        }
        if micEnabled && mGain != 1.0 {
            var g = mGain
            vDSP_vsmul(micScratch, 1, &g, &micScratch, 1, vDSP_Length(sampleCount))
        }

        meterEmitCounter += 1
        if meterEmitCounter >= 3 {
            meterEmitCounter = 0
            let (sLvl, sClip) = AudioMeterMath.computeLevel(samples: sysScratch)
            let (mLvl, mClip) = AudioMeterMath.computeLevel(samples: micScratch)
            onMeterSnapshot?(AudioMeterSnapshot(systemLevel: sLvl, systemClipping: sClip, micLevel: mLvl, micClipping: mClip))
        }

        let pts = CMTime(value: currentChunk * Int64(Self.chunkFrames), timescale: Int32(Self.sampleRate))

        if split {
            applySoftLimiter(buffer: &sysScratch)
            applySoftLimiter(buffer: &micScratch)
            if let sysSB = makeCMSampleBuffer(from: sysScratch, pts: pts),
               let micSB = makeCMSampleBuffer(from: micScratch, pts: pts) {
                onPacketReady?(.separated(system: sysSB, mic: micSB))
            }
        } else {
            vDSP_vadd(sysScratch, 1, micScratch, 1, &mixScratch, 1, vDSP_Length(sampleCount))
            applySoftLimiter(buffer: &mixScratch)
            if let mixSB = makeCMSampleBuffer(from: mixScratch, pts: pts) {
                onPacketReady?(.mixed(mixSB))
            }
        }
    }

    private func applySoftLimiter(buffer: inout [Float]) {
        for i in buffer.indices {
            let x = buffer[i]
            if x > 0.92 || x < -0.92 {
                buffer[i] = tanhf(x)
            }
        }
    }

    private func makeCMSampleBuffer(from samples: [Float], pts: CMTime) -> CMSampleBuffer? {
        let byteSize = samples.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteSize,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteSize,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let replaceStatus = samples.withUnsafeBytes { rawPtr -> OSStatus in
            guard let base = rawPtr.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteSize
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: audioFormatDescription,
            sampleCount: Self.chunkFrames,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr else { return nil }
        return sampleBuffer
    }
}
