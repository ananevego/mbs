import Foundation
import AVFoundation
import CoreAudio
import Accelerate

/// Independent microphone capture engine providing live VU levels before recording and isolated PCM capture during recording.
/// Automatically reconfigures on `AVAudioEngineConfigurationChange` (e.g. AirPods switching between 48 kHz A2DP and 24 kHz HFP).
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
    private var configObserver: NSObjectProtocol?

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

        let newEngine = AVAudioEngine()
        engine = newEngine
        currentDeviceUID = deviceUID
        voiceProcessingEnabled = voiceProcessing

        let inputNode = newEngine.inputNode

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

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard self.isRunning else { return }
                MBSLog.trace("audio", "AVAudioEngineConfigurationChange detected; reconfiguring microphone")
                self.stopLocked()
                try? self.startLocked(deviceUID: self.currentDeviceUID, voiceProcessing: self.voiceProcessingEnabled)
            }
        }

        // Passing `format: nil` uses the input node's native hardware format dynamically and avoids AVAudioEngine format mismatch crashes/silence.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            guard let samples = self.resampler.convert(pcmBuffer: buffer), !samples.isEmpty else { return }

            let (level, clipping) = AudioMeterMath.computeLevel(samples: samples)
            self.onLevelUpdate?(level, clipping)
            self.onAudioSamples?(samples)
        }

        newEngine.prepare()
        try newEngine.start()
        isRunning = true
        MBSLog.audio.info("Microphone engine started (sr=\(hwFormat.sampleRate), ch=\(hwFormat.channelCount))")
        MBSLog.trace("audio", "Microphone engine started (sr=\(hwFormat.sampleRate), ch=\(hwFormat.channelCount))")
    }

    private func stopLocked() {
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        onLevelUpdate?(0, false)
    }
}
