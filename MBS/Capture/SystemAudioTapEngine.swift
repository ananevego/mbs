import Foundation
import CoreAudio
@preconcurrency import AVFoundation
import AudioToolbox

/// Captures system-wide audio directly via CoreAudio Process Tap (`macOS 15+ AudioHardwareSystem`),
/// avoiding ScreenCaptureKit (`replayd`) mid-recording dropouts and capturing audio even in Window/Area modes.
/// Tracks real hardware/aggregate device sample rates (e.g. 24 kHz AirPods HFP, 44.1 kHz, 48 kHz) dynamically.
@available(macOS 15.0, *)
public final class SystemAudioTapEngine: @unchecked Sendable {
    public var onAudioSamples: (@Sendable ([Float]) -> Void)?
    public var onError: (@Sendable (String) -> Void)?

    private let ioQueue = DispatchQueue(label: "com.mbs.systemaudiotap.io", qos: .userInteractive)
    private let stateLock = NSLock()
    private let resampler = AudioResampler()

    private var tap: AudioHardwareTap?
    private var aggregateDevice: AudioHardwareAggregateDevice?
    private var watchedOutputDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var tapBaseASBD = AudioStreamBasicDescription()
    private var inputFormat: AVAudioFormat?
    private var currentSampleRate: Double = 48_000
    private var bytesPerFrame: Int = 8
    private var isRunning = false
    private var excludeOwnProcess = true
    private var callbackCount: Int64 = 0
    private var loggedAudibleSignal = false

    private var aggRateListenerBlock: AudioObjectPropertyListenerBlock?
    private var outRateListenerBlock: AudioObjectPropertyListenerBlock?

    public init() {}

    public func start(excludeCurrentProcess: Bool) throws {
        try stateLock.withLock {
            if isRunning { return }
            self.excludeOwnProcess = excludeCurrentProcess
            try startLocked(excludeCurrentProcess: excludeCurrentProcess)
        }
    }

    public func restart() throws {
        try stateLock.withLock {
            let exclude = excludeOwnProcess
            stopLocked()
            try startLocked(excludeCurrentProcess: exclude)
        }
    }

    public func stop() {
        stateLock.withLock {
            stopLocked()
        }
    }

    deinit {
        stop()
    }

    private func startLocked(excludeCurrentProcess: Bool) throws {
        let system = AudioHardwareSystem.shared
        guard let defaultOutput = try system.defaultOutputDevice else {
            throw NSError(
                domain: "com.mbs.systemtap",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Не найдено устройство вывода звука по умолчанию."]
            )
        }
        let outputUID = try defaultOutput.uid

        var excludedProcesses: [AudioObjectID] = []
        if excludeCurrentProcess,
           let selfProc = try? system.process(for: ProcessInfo.processInfo.processIdentifier) {
            excludedProcesses = [selfProc.id]
        }

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcesses)
        tapDescription.name = "MBS System Audio Tap"
        tapDescription.setValue(true, forKey: "privateTap")
        tapDescription.muteBehavior = .unmuted

        guard let createdTap = try system.makeProcessTap(description: tapDescription) else {
            throw NSError(
                domain: "com.mbs.systemtap",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "CoreAudio не смог создать Process Tap для системного звука."]
            )
        }

        do {
            let tapUID = try createdTap.uid
            var tapASBD = try createdTap.format

            // Create a private tap-only aggregate device clocked to the current default output device.
            let aggWithClock: [String: Any] = [
                kAudioAggregateDeviceNameKey: "MBS-System-Tap-Device",
                kAudioAggregateDeviceUIDKey: "com.mbs.tap.\(UUID().uuidString)",
                kAudioAggregateDeviceClockDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapDriftCompensationKey: true,
                        kAudioSubTapUIDKey: tapUID
                    ]
                ]
            ]

            let createdAgg: AudioHardwareAggregateDevice?
            if let agg = try? system.makeAggregateDevice(description: aggWithClock) {
                createdAgg = agg
            } else {
                let aggFallback: [String: Any] = [
                    kAudioAggregateDeviceNameKey: "MBS-System-Tap-Device",
                    kAudioAggregateDeviceUIDKey: "com.mbs.tap.\(UUID().uuidString)",
                    kAudioAggregateDeviceIsPrivateKey: true,
                    kAudioAggregateDeviceTapAutoStartKey: true,
                    kAudioAggregateDeviceTapListKey: [
                        [
                            kAudioSubTapDriftCompensationKey: true,
                            kAudioSubTapUIDKey: tapUID
                        ]
                    ]
                ]
                createdAgg = try system.makeAggregateDevice(description: aggFallback)
            }

            guard let createdAgg else {
                try? system.destroyProcessTap(createdTap)
                throw NSError(
                    domain: "com.mbs.systemtap",
                    code: -3,
                    userInfo: [NSLocalizedDescriptionKey: "Не удалось создать агрегатное устройство для системного звука."]
                )
            }

            if let streams = try? createdAgg.streams,
               let inputStream = streams.first(where: { (try? $0.direction) == .input }),
               let virtualFmt = try? inputStream.virtualFormat {
                tapASBD = virtualFmt
            }

            // CRITICAL: `tap.format` and `inputStream.virtualFormat` often report 48000 Hz even when
            // the underlying hardware/Bluetooth output device (e.g. AirPods HFP 24 kHz or DAC 44.1 kHz)
            // runs IOProc at a different rate. Always resolve the real device rate from the aggregate/output clock!
            let realSampleRate = Self.resolveRealSampleRate(
                aggregate: createdAgg,
                output: defaultOutput,
                fallback: tapASBD.mSampleRate
            )
            tapASBD.mSampleRate = realSampleRate

            guard let avFormat = AVAudioFormat(streamDescription: &tapASBD) else {
                try? system.destroyAggregateDevice(createdAgg)
                try? system.destroyProcessTap(createdTap)
                throw NSError(
                    domain: "com.mbs.systemtap",
                    code: -4,
                    userInfo: [NSLocalizedDescriptionKey: "Неподдерживаемый формат системного аудиопотока."]
                )
            }

            self.tap = createdTap
            self.aggregateDevice = createdAgg
            self.watchedOutputDeviceID = defaultOutput.id
            self.tapBaseASBD = tapASBD
            self.inputFormat = avFormat
            self.currentSampleRate = realSampleRate
            self.bytesPerFrame = max(1, Int(tapASBD.mBytesPerFrame))
            self.callbackCount = 0
            self.loggedAudibleSignal = false

            installSampleRateListeners(aggregateID: createdAgg.id, outputID: defaultOutput.id)

            var procID: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&procID, createdAgg.id, ioQueue) { [weak self] _, inInputData, _, _, _ in
                self?.handleIOInput(inInputData)
            }
            guard status == noErr, let procID else {
                removeSampleRateListeners()
                try? system.destroyAggregateDevice(createdAgg)
                try? system.destroyProcessTap(createdTap)
                self.tap = nil
                self.aggregateDevice = nil
                self.watchedOutputDeviceID = kAudioObjectUnknown
                self.inputFormat = nil
                throw NSError(
                    domain: "com.mbs.systemtap",
                    code: Int(status),
                    userInfo: [NSLocalizedDescriptionKey: "AudioDeviceCreateIOProcIDWithBlock error: \(status)"]
                )
            }

            self.ioProcID = procID
            try createdAgg.start(IOProcID: procID)
            self.isRunning = true
            let msg = "SystemAudioTapEngine started (output=\(outputUID), realSR=\(realSampleRate), ch=\(tapASBD.mChannelsPerFrame), interleaved=\(avFormat.isInterleaved), bpf=\(self.bytesPerFrame))"
            MBSLog.audio.info("\(msg, privacy: .public)")
            MBSLog.trace("audio", msg)
        } catch {
            MBSLog.trace("audio", "SystemAudioTapEngine failed: \(error.localizedDescription)")
            stopLocked()
            throw error
        }
    }

    private func stopLocked() {
        isRunning = false
        removeSampleRateListeners()
        let system = AudioHardwareSystem.shared

        if let agg = aggregateDevice {
            if let procID = ioProcID {
                try? agg.stop(IOProcID: procID)
                AudioDeviceDestroyIOProcID(agg.id, procID)
                ioProcID = nil
            }
            try? system.destroyAggregateDevice(agg)
            aggregateDevice = nil
        }
        if let activeTap = tap {
            try? system.destroyProcessTap(activeTap)
            tap = nil
        }
        watchedOutputDeviceID = kAudioObjectUnknown
        inputFormat = nil
    }

    private func installSampleRateListeners(aggregateID: AudioObjectID, outputID: AudioObjectID) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let aggBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshLiveSampleRateIfChanged()
        }
        aggRateListenerBlock = aggBlock
        AudioObjectAddPropertyListenerBlock(aggregateID, &addr, ioQueue, aggBlock)

        let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshLiveSampleRateIfChanged()
        }
        outRateListenerBlock = outBlock
        AudioObjectAddPropertyListenerBlock(outputID, &addr, ioQueue, outBlock)
    }

    private func removeSampleRateListeners() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        if let agg = aggregateDevice, let block = aggRateListenerBlock {
            AudioObjectRemovePropertyListenerBlock(agg.id, &addr, ioQueue, block)
            aggRateListenerBlock = nil
        }
        if watchedOutputDeviceID != kAudioObjectUnknown, let block = outRateListenerBlock {
            AudioObjectRemovePropertyListenerBlock(watchedOutputDeviceID, &addr, ioQueue, block)
            outRateListenerBlock = nil
        }
    }

    private func refreshLiveSampleRateIfChanged() {
        stateLock.withLock {
            guard isRunning, let agg = aggregateDevice else { return }
            let newRate = Self.querySampleRate(deviceID: agg.id)
                ?? (watchedOutputDeviceID != kAudioObjectUnknown ? Self.querySampleRate(deviceID: watchedOutputDeviceID) : nil)
            guard let newRate, newRate > 0, abs(newRate - currentSampleRate) > 1.0 else { return }

            var updatedASBD = tapBaseASBD
            updatedASBD.mSampleRate = newRate
            guard let newFormat = AVAudioFormat(streamDescription: &updatedASBD) else { return }

            let oldRate = currentSampleRate
            currentSampleRate = newRate
            inputFormat = newFormat
            MBSLog.audio.info("SystemAudioTap sample rate changed dynamically: \(oldRate) -> \(newRate)")
            MBSLog.trace("audio", "SystemAudioTap sample rate changed dynamically: \(oldRate) -> \(newRate)")
        }
    }

    private static func resolveRealSampleRate(
        aggregate: AudioHardwareAggregateDevice,
        output: AudioHardwareDevice,
        fallback: Double
    ) -> Double {
        if let sr = querySampleRate(deviceID: aggregate.id), sr > 0 {
            return sr
        }
        if let sr = querySampleRate(deviceID: output.id), sr > 0 {
            return sr
        }
        return fallback > 0 ? fallback : MBSStandardAudioFormat.sampleRate
    }

    private static func querySampleRate(deviceID: AudioObjectID) -> Double? {
        var actualAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyActualSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sr: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        if AudioObjectGetPropertyData(deviceID, &actualAddr, 0, nil, &size, &sr) == noErr, sr > 0 {
            return sr
        }

        var nominalAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(deviceID, &nominalAddr, 0, nil, &size, &sr) == noErr, sr > 0 {
            return sr
        }
        return nil
    }

    private func handleIOInput(_ inputData: UnsafePointer<AudioBufferList>) {
        // Periodic check (~once per second) in case Bluetooth switched HFP/A2DP without firing nominal rate listener promptly.
        if callbackCount > 0 && callbackCount % 50 == 0 {
            refreshLiveSampleRateIfChanged()
        }

        let (fmt, bpf): (AVAudioFormat?, Int) = stateLock.withLock {
            (inputFormat, bytesPerFrame)
        }
        guard let fmt else { return }

        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard !abl.isEmpty else { return }
        let firstBuf = abl[0]
        guard firstBuf.mData != nil, firstBuf.mDataByteSize > 0 else { return }

        let frameCount = Int(firstBuf.mDataByteSize) / bpf
        guard frameCount > 0 else { return }

        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

        let dstAbl = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let copyBuffers = min(abl.count, dstAbl.count)
        for i in 0..<copyBuffers {
            let src = abl[i]
            guard let srcData = src.mData, let dstData = dstAbl[i].mData else { continue }
            let byteCount = min(Int(src.mDataByteSize), Int(dstAbl[i].mDataByteSize))
            if byteCount > 0 {
                memcpy(dstData, srcData, byteCount)
                dstAbl[i].mDataByteSize = UInt32(byteCount)
            }
        }

        if let samples = resampler.convert(pcmBuffer: pcmBuffer), !samples.isEmpty {
            callbackCount += 1
            if callbackCount == 1 {
                let (lvl, _) = AudioMeterMath.computeLevel(samples: samples)
                MBSLog.trace("audio", "First SystemAudioTap IO callback: frames=\(frameCount), sr=\(fmt.sampleRate), outSamples=\(samples.count), level=\(lvl)")
            } else if !loggedAudibleSignal {
                let (lvl, _) = AudioMeterMath.computeLevel(samples: samples)
                if lvl > 0.01 {
                    loggedAudibleSignal = true
                    MBSLog.trace("audio", "SystemAudioTap audible signal detected! sr=\(fmt.sampleRate), level=\(lvl)")
                }
            }
            onAudioSamples?(samples)
        }
    }
}
