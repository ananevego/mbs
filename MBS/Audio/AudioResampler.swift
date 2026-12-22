import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import AudioToolbox
import Accelerate

/// Shared RMS/Peak VU meter calculation via Accelerate vDSP.
public enum AudioMeterMath {
    public static func computeLevel(samples: [Float]) -> (level: Float, isClipping: Bool) {
        guard !samples.isEmpty else { return (0, false) }
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
        var maxMag: Float = 0
        vDSP_maxmgv(samples, 1, &maxMag, vDSP_Length(samples.count))

        let db = 20 * log10(max(rms, 1e-6))
        let normalized = min(1.0, max(0.0, (db + 55.0) / 53.0))
        let isClipping = maxMag >= 0.98
        return (normalized, isClipping)
    }
}

/// Thread-safe single-producer / single-consumer ring buffer for interleaved Float32 stereo frames.
public final class StereoAudioRingBuffer: @unchecked Sendable {
    private let capacityFrames: Int
    private let channels: Int = Int(MBSStandardAudioFormat.channelCount)
    private var buffer: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var availableFramesCount: Int = 0
    private let lock = NSLock()

    public init(capacityFrames: Int = Int(MBSStandardAudioFormat.sampleRate) * 4) {
        self.capacityFrames = capacityFrames
        self.buffer = [Float](repeating: 0, count: capacityFrames * Int(MBSStandardAudioFormat.channelCount))
    }

    public var availableFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        return availableFramesCount
    }

    public func reset() {
        lock.lock()
        readIndex = 0
        writeIndex = 0
        availableFramesCount = 0
        lock.unlock()
    }

    /// Writes interleaved Float32 stereo frames. Drops oldest frames if overflowing to stay real-time.
    public func write(frames: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        if frameCount >= capacityFrames {
            let offset = (frameCount - capacityFrames) * channels
            for i in 0..<(capacityFrames * channels) {
                buffer[i] = frames[offset + i]
            }
            readIndex = 0
            writeIndex = 0
            availableFramesCount = capacityFrames
            return
        }

        let overflow = (availableFramesCount + frameCount) - capacityFrames
        if overflow > 0 {
            readIndex = (readIndex + overflow) % capacityFrames
            availableFramesCount -= overflow
        }

        let firstChunk = min(frameCount, capacityFrames - writeIndex)
        let secondChunk = frameCount - firstChunk

        buffer.withUnsafeMutableBufferPointer { dst in
            let dstPtr = dst.baseAddress!
            dstPtr.advanced(by: writeIndex * channels)
                .update(from: frames, count: firstChunk * channels)
            if secondChunk > 0 {
                dstPtr.update(from: frames.advanced(by: firstChunk * channels), count: secondChunk * channels)
            }
        }

        writeIndex = (writeIndex + frameCount) % capacityFrames
        availableFramesCount += frameCount
    }

    /// Reads exact `frameCount` stereo frames. Returns real frames read and zero-fills remainder.
    @discardableResult
    public func read(into output: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        lock.lock()
        defer { lock.unlock() }

        let framesToRead = min(frameCount, availableFramesCount)
        if framesToRead > 0 {
            let firstChunk = min(framesToRead, capacityFrames - readIndex)
            let secondChunk = framesToRead - firstChunk

            buffer.withUnsafeBufferPointer { src in
                let srcPtr = src.baseAddress!
                output.update(from: srcPtr.advanced(by: readIndex * channels), count: firstChunk * channels)
                if secondChunk > 0 {
                    output.advanced(by: firstChunk * channels)
                        .update(from: srcPtr, count: secondChunk * channels)
                }
            }

            readIndex = (readIndex + framesToRead) % capacityFrames
            availableFramesCount -= framesToRead
        }

        if framesToRead < frameCount {
            let missingSamples = (frameCount - framesToRead) * channels
            output.advanced(by: framesToRead * channels).initialize(repeating: 0, count: missingSamples)
        }

        return framesToRead
    }
}

/// Converts arbitrary incoming PCM CMSampleBuffers or AVAudioPCMBuffers to 48 kHz Float32 Stereo Interleaved.
public final class AudioResampler: @unchecked Sendable {
    public static let targetSampleRate: Double = MBSStandardAudioFormat.sampleRate
    public static let targetChannels: AVAudioChannelCount = AVAudioChannelCount(MBSStandardAudioFormat.channelCount)

    private let targetFormat: AVAudioFormat
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var currentInputSignature: AudioFormatSignature?

    private struct AudioFormatSignature: Equatable {
        let sampleRate: Double
        let channels: UInt32
        let commonFormat: AVAudioCommonFormat
        let isInterleaved: Bool
    }

    public init() {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.targetSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: MBSStandardAudioFormat.bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: MBSStandardAudioFormat.bytesPerFrame,
            mChannelsPerFrame: MBSStandardAudioFormat.channelCount,
            mBitsPerChannel: MBSStandardAudioFormat.bitsPerChannel,
            mReserved: 0
        )
        self.targetFormat = AVAudioFormat(streamDescription: &asbd)!
    }

    public func convert(sampleBuffer: CMSampleBuffer) -> [Float]? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return nil }

        guard let inputFormat = AVAudioFormat(streamDescription: asbdPtr) else { return nil }
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: pcmBuffer.mutableAudioBufferList
        )
        guard status == noErr else { return nil }

        return convert(pcmBuffer: pcmBuffer)
    }

    public func convert(pcmBuffer: AVAudioPCMBuffer) -> [Float]? {
        let inputFormat = pcmBuffer.format
        let frameLength = Int(pcmBuffer.frameLength)
        guard frameLength > 0 else { return nil }

        let sig = AudioFormatSignature(
            sampleRate: inputFormat.sampleRate,
            channels: inputFormat.channelCount,
            commonFormat: inputFormat.commonFormat,
            isInterleaved: inputFormat.isInterleaved
        )

        // Fast path: already 48 kHz Float32 Stereo Interleaved
        if sig.sampleRate == Self.targetSampleRate &&
           sig.channels == 2 &&
           sig.commonFormat == .pcmFormatFloat32 &&
           sig.isInterleaved,
           let ptr = pcmBuffer.audioBufferList.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) {
            return Array(UnsafeBufferPointer(start: ptr, count: frameLength * 2))
        }

        // Fast path: 48 kHz Float32 Non-Interleaved
        if sig.sampleRate == Self.targetSampleRate &&
           sig.commonFormat == .pcmFormatFloat32 &&
           !sig.isInterleaved,
           let floatData = pcmBuffer.floatChannelData {
            var interleaved = [Float](repeating: 0, count: frameLength * 2)
            let left = floatData[0]
            if sig.channels >= 2 {
                let right = floatData[1]
                for i in 0..<frameLength {
                    interleaved[i * 2] = left[i]
                    interleaved[i * 2 + 1] = right[i]
                }
            } else {
                for i in 0..<frameLength {
                    let s = left[i]
                    interleaved[i * 2] = s
                    interleaved[i * 2 + 1] = s
                }
            }
            return interleaved
        }

        // General path: AVAudioConverter (handles dynamic rate changes e.g. 24k/44.1k/96k -> 48k)
        lock.lock()
        defer { lock.unlock() }

        if currentInputSignature != sig || converter == nil {
            converter = AVAudioConverter(from: inputFormat, to: targetFormat)
            converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            currentInputSignature = sig
        }
        guard let converter else { return nil }

        let ratio = Self.targetSampleRate / max(1.0, inputFormat.sampleRate)
        let outCapacity = max(64, Int(ceil(Double(frameLength) * ratio)) + 32)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(outCapacity)) else {
            return nil
        }

        let fedFlag = AtomicBoolFlag()
        var convError: NSError?
        let convStatus = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if fedFlag.exchange(true) {
                outStatus.pointee = .noDataNow
                return nil
            }
            outStatus.pointee = .haveData
            return pcmBuffer
        }

        if convStatus == .error || convError != nil || outBuffer.frameLength == 0 {
            return nil
        }

        let outFrames = Int(outBuffer.frameLength)
        guard let ptr = outBuffer.audioBufferList.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) else {
            return nil
        }
        return Array(UnsafeBufferPointer(start: ptr, count: outFrames * 2))
    }
}

private final class AtomicBoolFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func exchange(_ newValue: Bool) -> Bool {
        lock.lock()
        let prev = value
        value = newValue
        lock.unlock()
        return prev
    }
}
