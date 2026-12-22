import Foundation
import AVFoundation
import CoreAudio
import Accelerate

/// Independent microphone capture engine providing live VU levels before recording and isolated PCM capture during recording.
public final class MicrophoneCaptureEngine: @unchecked Sendable {
    public var onAudioSamples: (@Sendable ([Float]) -> Void)?
    public var onLevelUpdate: (@Sendable (Float, Bool) -> Void)?
    public var onError: (@Sendable (String) -> Void)?

    private var engine = AVAudioEngine()
    private let resampler = AudioResampler()
    private let queue = DispatchQueue(label: "com.mbs.micengine")
    private var isRunning = false
    private var currentDeviceUID: String?
    private var voiceProcessingEnabled = false

    public init() {}

    public func start(deviceUID: String?, voiceProcessing: Bool) throws {
        try queue.sync {
            try startLocked(deviceUID: deviceUID, voiceProcessing: voiceProcessing)
        }
    }

    public func stop() {
        queue.sync {
            stopLocked()
        }
    }

    public func reconfigure(deviceUID: String?, voiceProcessing: Bool) throws {
        try queue.sync {
            stopLocked()
            try startLocked(deviceUID: deviceUID, voiceProcessing: voiceProcessing)
        }
    }

    private func startLocked(deviceUID: String?, voiceProcessing: Bool) throws {
        guard !isRunning else { return }

        engine = AVAudioEngine()
        currentDeviceUID = deviceUID
        voiceProcessingEnabled = voiceProcessing

        let inputNode = engine.inputNode

        if let uid = deviceUID, let devID = AudioHardwareUtils.deviceID(forUID: uid),
           let audioUnit = inputNode.audioUnit {
            var mutableID = devID
            AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let shouldEnableVP = voiceProcessing && !AudioHardwareUtils.isDefaultOutputBluetooth()
        if shouldEnableVP {
            try? inputNode.setVoiceProcessingEnabled(true)
        }

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.channelCount > 0, hwFormat.sampleRate > 0 else {
            throw NSError(
                domain: "com.mbs.mic",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Микрофон недоступен или имеет нулевую частоту дискретизации."]
            )
        }

        // Passing `format: nil` uses the input node's native hardware format dynamically and avoids AVAudioEngine format mismatch crashes/silence.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            guard let samples = self.resampler.convert(pcmBuffer: buffer), !samples.isEmpty else { return }

            let (level, clipping) = AudioMeterMath.computeLevel(samples: samples)
            self.onLevelUpdate?(level, clipping)
            self.onAudioSamples?(samples)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
        MBSLog.audio.info("Microphone engine started (sr=\(hwFormat.sampleRate), ch=\(hwFormat.channelCount))")
    }

    private func stopLocked() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        onLevelUpdate?(0, false)
    }
}
