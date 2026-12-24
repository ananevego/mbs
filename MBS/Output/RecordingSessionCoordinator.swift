import Foundation
import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Coordinates one complete recording session across Capture, SystemAudioTap, Compositor, AudioPipeline, and MediaMuxer.
@MainActor
public final class RecordingSessionCoordinator {
    private let settings: RecordingSettings
    private let outputURL: URL
    private let screenEngine = ScreenCaptureEngine()
    private let systemAudioTap = SystemAudioTapEngine()
    private let compositor: any VideoFrameCompositor
    private let audioCoordinator = AudioPipelineCoordinator()
    private let deviceMonitor = AudioDeviceMonitor()
    private let pauseMapper = PauseTimeMapper()

    private var muxer: (any MediaMuxingOutput)?
    private var currentTarget: ScreenCaptureEngine.CaptureTargetInfo?
    private var isPaused = false
    private var isReconfiguringAudio = false
    private var usingCoreAudioTap = false
    private var statusTimer: Timer?

    public var onMetersUpdated: ((AudioMeterSnapshot) -> Void)?
    public var onProgressUpdated: ((_ elapsedSeconds: TimeInterval, _ estimatedSizeBytes: Int64) -> Void)?
    public var onAudioWarningChanged: ((String?) -> Void)?
    public var onUnexpectedFailure: ((String) -> Void)?

    public init(
        settings: RecordingSettings,
        outputURL: URL,
        compositor: any VideoFrameCompositor = MetalFrameCompositor()
    ) {
        self.settings = settings
        self.outputURL = outputURL
        self.compositor = compositor
    }

    public func start(using micEngine: MicrophoneCaptureEngine) async throws {
        let target = try await screenEngine.resolveTarget(settings: settings)
        currentTarget = target

        try compositor.configure(outputGeometry: target.geometry)

        let encConfig = EncoderConfiguration(
            outputURL: outputURL,
            containerFormat: settings.containerFormat,
            geometry: target.geometry,
            videoCodec: settings.videoCodec,
            videoBitrate: settings.qualityPreset.targetVideoBitrate,
            separateAudioTracks: settings.audioTrackLayout == .separateTracks,
            fragmentIntervalSeconds: 5.0
        )
        let activeMuxer = try MediaMuxer(config: encConfig)
        self.muxer = activeMuxer

        audioCoordinator.configure(
            captureSystemAudio: settings.captureSystemAudio,
            captureMicrophone: settings.captureMicrophone,
            systemGain: settings.systemAudioVolume,
            micGain: settings.microphoneVolume,
            micMuted: false,
            separateTracks: settings.audioTrackLayout == .separateTracks
        )

        audioCoordinator.onPacketReady = { packet in
            activeMuxer.appendAudioPacket(packet)
        }

        audioCoordinator.onMeterSnapshot = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.onMetersUpdated?(snapshot)
            }
        }

        audioCoordinator.onSystemAudioStallDetected = { [weak self] isStalled in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if isStalled {
                    self.onAudioWarningChanged?("Системный звук временно молчит — проверяю поток")
                    await self.recoverSystemAudioIfNeeded()
                } else {
                    self.onAudioWarningChanged?(nil)
                }
            }
        }

        let mapper = pauseMapper
        let activeCompositor = compositor
        let hostTimeTracker = LastFrameTimestampBox()

        screenEngine.onVideoFrame = { [weak activeMuxer] frame in
            guard let mappedPTS = mapper.mapVideoPTS(frame.presentationTimeStamp) else { return }
            hostTimeTracker.markNow()
            let retimedInput: VideoFramePacket
            if let sb = frame.sampleBuffer {
                retimedInput = VideoFramePacket(
                    sampleBuffer: sb,
                    presentationTimeStamp: mappedPTS,
                    duration: frame.duration
                )
            } else if let pb = frame.pixelBuffer {
                retimedInput = VideoFramePacket(
                    pixelBuffer: pb,
                    presentationTimeStamp: mappedPTS,
                    duration: frame.duration
                )
            } else {
                return
            }
            if let composed = activeCompositor.processFrame(retimedInput) {
                activeMuxer?.appendVideoFrame(composed)
            }
        }

        let coordinator = audioCoordinator
        screenEngine.onSystemAudioSample = { sampleBuffer in
            coordinator.pushSystemAudio(sampleBuffer: sampleBuffer)
        }

        screenEngine.onStreamStoppedWithError = { [weak self] error in
            Task { @MainActor [weak self] in
                self?.onUnexpectedFailure?(error.localizedDescription)
            }
        }

        micEngine.onAudioSamples = { samples in
            coordinator.pushMicrophoneSamples(samples)
        }

        systemAudioTap.onAudioSamples = { samples in
            coordinator.pushSystemAudioSamples(samples)
        }

        // Try native CoreAudio Process Tap off the main actor so UI/camera preview stay smooth.
        usingCoreAudioTap = false
        if settings.captureSystemAudio {
            let tap = systemAudioTap
            let excludeSelf = settings.excludeMBSFromCapture
            usingCoreAudioTap = await Task.detached(priority: .userInitiated) {
                do {
                    try tap.start(excludeCurrentProcess: excludeSelf)
                    return true
                } catch {
                    MBSLog.audio.warning("CoreAudio Process Tap failed (\(error.localizedDescription, privacy: .public)); falling back to SCStream audio")
                    return false
                }
            }.value
        }

        deviceMonitor.onDefaultOutputChanged = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.recoverSystemAudioIfNeeded()
            }
        }
        deviceMonitor.onDefaultInputChanged = { [weak self, weak micEngine] in
            Task { @MainActor [weak self, weak micEngine] in
                guard let self, let micEngine, self.settings.captureMicrophone, self.settings.microphoneDeviceUID == nil else {
                    return
                }
                try? micEngine.reconfigure(
                    deviceUID: nil,
                    voiceProcessing: self.settings.enableVoiceIsolation
                )
            }
        }
        deviceMonitor.start()

        pauseMapper.reset()
        hostTimeTracker.markNow()
        audioCoordinator.start()

        do {
            try await screenEngine.start(
                target: target,
                settings: settings,
                captureSystemAudioViaSCK: !usingCoreAudioTap
            )
        } catch {
            systemAudioTap.stop()
            audioCoordinator.stop()
            deviceMonitor.stop()
            throw error
        }

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nowHost = CMClockGetTime(CMClockGetHostTimeClock())
                let elapsed = self.pauseMapper.currentElapsedSeconds(at: nowHost)
                let size = self.muxer?.currentEstimatedFileSizeBytes() ?? 0
                self.onProgressUpdated?(elapsed, size)

                if !self.isPaused && self.pauseMapper.hasStarted && hostTimeTracker.secondsSinceLastFrame() > 1.2 {
                    if let mappedNow = self.pauseMapper.mapVideoPTS(nowHost),
                       let keepalive = self.compositor.makeStaticKeepaliveFrame(at: mappedNow) {
                        hostTimeTracker.markNow()
                        self.muxer?.appendVideoFrame(keepalive)
                    }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.statusTimer = timer
    }

    public func updateAudioSettings(
        systemVolume: Float,
        micVolume: Float,
        micMuted: Bool
    ) {
        audioCoordinator.configure(
            captureSystemAudio: settings.captureSystemAudio,
            captureMicrophone: settings.captureMicrophone,
            systemGain: systemVolume,
            micGain: micVolume,
            micMuted: micMuted,
            separateTracks: settings.audioTrackLayout == .separateTracks
        )
    }

    public func pause() {
        guard !isPaused else { return }
        isPaused = true
        pauseMapper.pause()
        audioCoordinator.setPaused(true)
    }

    public func resume() {
        guard isPaused else { return }
        isPaused = false
        pauseMapper.resume()
        audioCoordinator.setPaused(false)
    }

    public func stop(using micEngine: MicrophoneCaptureEngine) async throws -> (URL, TimeInterval, Int64) {
        statusTimer?.invalidate()
        statusTimer = nil
        deviceMonitor.stop()
        micEngine.onAudioSamples = nil
        await screenEngine.stop()
        let tapToStop = systemAudioTap
        await Task.detached(priority: .userInitiated) {
            tapToStop.stop()
        }.value
        audioCoordinator.stop()
        compositor.reset()

        let duration = pauseMapper.currentElapsedSeconds()
        if let activeMuxer = muxer {
            try await activeMuxer.finish()
        }

        let size = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        return (outputURL, duration, size)
    }

    private func recoverSystemAudioIfNeeded() async {
        guard !isReconfiguringAudio, let target = currentTarget, settings.captureSystemAudio else { return }
        isReconfiguringAudio = true
        defer { isReconfiguringAudio = false }

        if usingCoreAudioTap {
            let tap = systemAudioTap
            let restarted = await Task.detached(priority: .userInitiated) {
                do {
                    try tap.restart()
                    return true
                } catch {
                    MBSLog.audio.warning("CoreAudio tap restart failed, falling back to SCStream audio: \(error.localizedDescription, privacy: .public)")
                    return false
                }
            }.value
            if restarted {
                onAudioWarningChanged?(nil)
                return
            }
            usingCoreAudioTap = false
        }

        do {
            try await screenEngine.updateConfiguration(
                target: target,
                settings: settings,
                captureSystemAudioViaSCK: true
            )
            onAudioWarningChanged?(nil)
        } catch {
            onAudioWarningChanged?("Не удалось переподключить системный звук: \(error.localizedDescription)")
        }
    }
}

private final class LastFrameTimestampBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    func markNow() {
        lock.lock()
        lastTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    func secondsSinceLastFrame() -> TimeInterval {
        lock.lock()
        let delta = CFAbsoluteTimeGetCurrent() - lastTime
        lock.unlock()
        return delta
    }
}
