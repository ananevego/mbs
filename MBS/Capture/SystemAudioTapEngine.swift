import Foundation
import CoreAudio
@preconcurrency import AVFoundation
import AudioToolbox

/// Captures system-wide audio directly via CoreAudio Process Tap (`macOS 15+ AudioHardwareSystem`),
/// avoiding ScreenCaptureKit (`replayd`) mid-recording dropouts and capturing audio even in Window/Area modes.
@available(macOS 15.0, *)
public final class SystemAudioTapEngine: @unchecked Sendable {
    public var onAudioSamples: (@Sendable ([Float]) -> Void)?
    public var onError: (@Sendable (String) -> Void)?

    private let ioQueue = DispatchQueue(label: "com.mbs.systemaudiotap.io", qos: .userInteractive)
    private let stateLock = NSLock()
    private let resampler = AudioResampler()

    private var tap: AudioHardwareTap?
    private var aggregateDevice: AudioHardwareAggregateDevice?
    private var ioProcID: AudioDeviceIOProcID?
    private var inputFormat: AVAudioFormat?
    private var bytesPerFrame: Int = 8
    private var isRunning = false
    private var excludeOwnProcess = true
    private var callbackCount: Int64 = 0
    private var loggedAudibleSignal = false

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
            self.inputFormat = avFormat
            self.bytesPerFrame = max(1, Int(tapASBD.mBytesPerFrame))
            self.callbackCount = 0
            self.loggedAudibleSignal = false

            var procID: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&procID, createdAgg.id, ioQueue) { [weak self] _, inInputData, _, _, _ in
                self?.handleIOInput(inInputData)
            }
            guard status == noErr, let procID else {
                try? system.destroyAggregateDevice(createdAgg)
                try? system.destroyProcessTap(createdTap)
                self.tap = nil
                self.aggregateDevice = nil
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
            let msg = "SystemAudioTapEngine started (output=\(outputUID), sr=\(tapASBD.mSampleRate), ch=\(tapASBD.mChannelsPerFrame), interleaved=\(avFormat.isInterleaved), bpf=\(self.bytesPerFrame))"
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
        inputFormat = nil
    }

    private func handleIOInput(_ inputData: UnsafePointer<AudioBufferList>) {
        guard let fmt = inputFormat else { return }

        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard !abl.isEmpty else { return }
        let firstBuf = abl[0]
        guard firstBuf.mData != nil, firstBuf.mDataByteSize > 0 else { return }

        let frameCount = Int(firstBuf.mDataByteSize) / bytesPerFrame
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
                MBSLog.trace("audio", "First SystemAudioTap IO callback: frames=\(frameCount), outSamples=\(samples.count), level=\(lvl)")
            } else if !loggedAudibleSignal {
                let (lvl, _) = AudioMeterMath.computeLevel(samples: samples)
                if lvl > 0.01 {
                    loggedAudibleSignal = true
                    MBSLog.trace("audio", "SystemAudioTap audible signal detected! level=\(lvl)")
                }
            }
            onAudioSamples?(samples)
        }
    }
}
