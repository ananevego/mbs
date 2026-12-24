import Foundation
import AppKit
import Observation
@preconcurrency import AVFoundation

@MainActor
@Observable
public final class AppState {
    public static weak var activeInstance: AppState?

    public let settingsStore = SettingsStore()
    public let historyStore = RecordingsHistoryStore()
    public let permissions = PermissionsManager()
    public let compressionQueue = CompressionQueue()

    public var phase: RecordingPhase = .idle
    public var elapsedSeconds: TimeInterval = 0
    public var currentFileSizeBytes: Int64 = 0
    public var isMicMuted: Bool = false

    public var systemMeterLevel: Float = 0
    public var systemMeterClipping: Bool = false
    public var micMeterLevel: Float = 0
    public var micMeterClipping: Bool = false
    public var audioWarningMessage: String?

    public var availableDisplays: [CaptureSourceCatalog.DisplayInfo] = []
    public var availableWindows: [CaptureSourceCatalog.WindowInfo] = []
    public var availableMicrophones: [AudioInputDeviceInfo] = []
    public var availableCameras: [VideoInputDeviceInfo] = []

    public var isSelectingArea: Bool = false
    public var openRecorderWindowHandler: (() -> Void)?

    private let micEngine = MicrophoneCaptureEngine()
    private let cameraEngine = CameraCaptureEngine()
    private let previewSystemTap = SystemAudioTapEngine()
    private let hotkeyManager = HotkeyManager()
    private var activeSession: RecordingSessionCoordinator?
    private var hudController: FloatingHUDWindowController?
    private var cameraOverlayController: CameraOverlayWindowController?
    private var areaOverlayController: AreaSelectionWindowController?
    private var activePreviewClients: Int = 0

    public var cameraSession: AVCaptureSession {
        cameraEngine.session
    }

    public init() {
        Self.activeInstance = self
        setupCallbacks()
        refreshAudioDevices()
    }

    public var settings: RecordingSettings {
        get { settingsStore.settings }
        set { settingsStore.settings = newValue }
    }

    public var formattedElapsed: String {
        Self.formatDuration(elapsedSeconds)
    }

    public var menuBarTitle: String {
        switch phase {
        case .recording:
            return Self.formatDuration(elapsedSeconds)
        case .paused:
            return "Пауза"
        default:
            if compressionQueue.isCompressing {
                return "\(Int(compressionQueue.activeProgress * 100))%"
            }
            return ""
        }
    }

    public var menuBarIconName: String {
        switch phase {
        case .recording: "record.circle.fill"
        case .paused: "pause.circle.fill"
        case .preparing, .finalizing: "ellipsis.circle"
        default:
            compressionQueue.isCompressing ? "bolt.circle.fill" : "record.circle"
        }
    }

    public func refreshAllSources() async {
        permissions.refresh()
        await refreshDevicesAsync()

        let busyOrActive = phase.isActive || phase == .preparing || phase == .finalizing

        if permissions.microphoneStatus == .notDetermined && settings.captureMicrophone {
            let granted = await permissions.requestMicrophoneAccess()
            if granted {
                startMicPreviewIfPossible()
            }
        } else if permissions.hasMicrophonePermission && settings.captureMicrophone && !busyOrActive {
            startMicPreviewIfPossible()
        }

        if settings.captureSystemAudio && !busyOrActive {
            startSystemAudioPreviewIfPossible()
        }

        if settings.cameraPreviewEnabled {
            if permissions.hasCameraPermission {
                startCameraPreviewIfPossible()
            } else if permissions.cameraStatus == .denied || permissions.cameraStatus == .restricted {
                settings.cameraPreviewEnabled = false
            }
        }

        guard permissions.hasScreenRecordingPermission else { return }
        do {
            let catalog = try await CaptureSourceCatalog.fetchDisplaysAndWindows()
            availableDisplays = catalog.displays
            availableWindows = catalog.windows

            if settings.selectedDisplayID == nil || !availableDisplays.contains(where: { $0.id == settings.selectedDisplayID }) {
                settings.selectedDisplayID = availableDisplays.first?.id
            }

            if settings.selectedWindowID == nil || !availableWindows.contains(where: { $0.id == settings.selectedWindowID }) {
                settings.selectedWindowID = availableWindows.first?.id
                settings.selectedWindowTitle = availableWindows.first.map { "\($0.appName) — \($0.title)" }
            }
        } catch {
            // Transient SCShareableContent error is safe to ignore on refresh
        }
    }

    public func refreshAudioDevices() {
        Task {
            await refreshDevicesAsync()
        }
    }

    private func refreshDevicesAsync() async {
        let (mics, cams) = await Task.detached(priority: .userInitiated) {
            (AudioHardwareUtils.listInputDevices(), CameraCaptureEngine.listVideoDevices())
        }.value
        availableMicrophones = mics
        availableCameras = cams
    }

    public func toggleCameraPreview(_ enabled: Bool) async {
        if enabled && !permissions.hasCameraPermission {
            let granted = await permissions.requestCameraAccess()
            if !granted {
                settings.cameraPreviewEnabled = false
                return
            }
        }
        settings.cameraPreviewEnabled = enabled
        if enabled {
            startCameraPreviewIfPossible()
        } else {
            stopCameraPreview()
        }
    }

    public func updateCameraSelection() {
        guard settings.cameraPreviewEnabled, permissions.hasCameraPermission else { return }
        cameraEngine.reconfigure(deviceUID: settings.selectedCameraUID)
    }

    public func updateCameraOverlayPolicy() {
        cameraOverlayController?.updateSharingPolicy(includeInRecording: settings.includeCameraInRecording)
    }

    public func setFloatingCameraWindowEnabled(_ enabled: Bool) {
        settings.showFloatingCameraWindow = enabled
        guard settings.cameraPreviewEnabled, permissions.hasCameraPermission else {
            cameraOverlayController?.hide()
            return
        }
        if enabled {
            if cameraOverlayController == nil {
                cameraOverlayController = CameraOverlayWindowController(appState: self)
            }
            cameraOverlayController?.show(includeInRecording: settings.includeCameraInRecording)
        } else {
            cameraOverlayController?.hide()
        }
    }

    private func startCameraPreviewIfPossible() {
        guard settings.cameraPreviewEnabled, permissions.hasCameraPermission else { return }
        cameraEngine.start(deviceUID: settings.selectedCameraUID)
        if settings.showFloatingCameraWindow {
            if cameraOverlayController == nil {
                cameraOverlayController = CameraOverlayWindowController(appState: self)
            }
            cameraOverlayController?.show(includeInRecording: settings.includeCameraInRecording)
        } else {
            cameraOverlayController?.hide()
        }
    }

    private func stopCameraPreview() {
        cameraOverlayController?.hide()
        cameraEngine.stop()
    }

    public func toggleMicrophone(_ enabled: Bool) async {
        if enabled && !permissions.hasMicrophonePermission {
            let granted = await permissions.requestMicrophoneAccess()
            if !granted {
                settings.captureMicrophone = false
                return
            }
        }
        settings.captureMicrophone = enabled
        if enabled {
            startMicPreviewIfPossible()
        } else if !phase.isActive {
            micEngine.stop()
            micMeterLevel = 0
        }
        activeSession?.updateAudioSettings(
            systemVolume: settings.systemAudioVolume,
            micVolume: settings.microphoneVolume,
            micMuted: isMicMuted
        )
    }

    public func updateMicrophoneSelection() {
        guard settings.captureMicrophone, permissions.hasMicrophonePermission else { return }
        try? micEngine.reconfigure(
            deviceUID: settings.microphoneDeviceUID,
            voiceProcessing: settings.enableVoiceIsolation
        )
    }

    public func toggleMicMute() {
        isMicMuted.toggle()
        activeSession?.updateAudioSettings(
            systemVolume: settings.systemAudioVolume,
            micVolume: settings.microphoneVolume,
            micMuted: isMicMuted
        )
    }

    public func dismissFailure() {
        if case .failed = phase {
            phase = .idle
        }
    }

    public func toggleRecording() {
        if phase.isActive {
            Task { await stopRecording() }
        } else if phase == .idle || {
            if case .failed = phase { return true }
            return false
        }() {
            Task { await startRecording() }
        }
    }

    public func togglePause() {
        guard let session = activeSession else { return }
        switch phase {
        case .recording:
            session.pause()
            phase = .paused
        case .paused:
            session.resume()
            phase = .recording
        default:
            break
        }
    }

    public func startRecording() async {
        let hasScreen = await permissions.verifyScreenRecordingAccessAsync()
        guard hasScreen else {
            permissions.requestScreenRecordingAccess()
            permissions.openScreenRecordingSettings()
            return
        }

        if settings.captureMicrophone {
            if permissions.microphoneStatus == .notDetermined {
                let granted = await permissions.requestMicrophoneAccess()
                if granted {
                    startMicPreviewIfPossible()
                }
            } else if permissions.hasMicrophonePermission {
                startMicPreviewIfPossible()
            } else {
                audioWarningMessage = "Микрофон не записан: выдайте доступ в Системных настройках"
            }
        }

        // Stop idle system audio tap off the main actor so UI and camera preview stay smooth.
        let tapToStop = previewSystemTap
        await Task.detached(priority: .userInitiated) {
            tapToStop.stop()
        }.value

        phase = .preparing
        elapsedSeconds = 0
        currentFileSizeBytes = 0
        audioWarningMessage = nil
        isMicMuted = false

        let outURL = settingsStore.makeOutputFileURL()
        let session = RecordingSessionCoordinator(settings: settings, outputURL: outURL)

        session.onMetersUpdated = { [weak self] snapshot in
            guard let self else { return }
            self.systemMeterLevel = snapshot.systemLevel
            self.systemMeterClipping = snapshot.systemClipping
            if self.settings.captureMicrophone && !self.isMicMuted {
                self.micMeterLevel = snapshot.micLevel
                self.micMeterClipping = snapshot.micClipping
            } else {
                self.micMeterLevel = 0
                self.micMeterClipping = false
            }
        }

        session.onProgressUpdated = { [weak self] elapsed, size in
            guard let self else { return }
            self.elapsedSeconds = elapsed
            self.currentFileSizeBytes = size
        }

        session.onAudioWarningChanged = { [weak self] warning in
            self?.audioWarningMessage = warning
        }

        session.onUnexpectedFailure = { [weak self] message in
            guard let self else { return }
            Task {
                await self.abortFailedRecording(message: message)
            }
        }

        do {
            try await session.start(using: micEngine)
            self.activeSession = session
            self.phase = .recording

            if settings.showFloatingHUD {
                showFloatingHUD()
                // Close standalone recorder window once floating HUD is active so it doesn't clutter the screen
                for win in NSApp.windows where win.isVisible && (win.identifier?.rawValue == "recorder" || win.title.contains("MBS — Запись")) {
                    win.close()
                }
            }
        } catch {
            self.activeSession = nil
            self.phase = .failed(error.localizedDescription)
            if settings.captureSystemAudio {
                startSystemAudioPreviewIfPossible()
            }
        }
    }

    public func stopRecording() async {
        guard let session = activeSession else { return }
        phase = .finalizing
        hideFloatingHUD()

        do {
            let (url, duration, sizeBytes) = try await session.stop(using: micEngine)
            activeSession = nil
            phase = .idle
            systemMeterLevel = 0
            audioWarningMessage = nil

            let item = RecordingItem(
                id: UUID(),
                fileURL: url,
                createdAt: Date(),
                durationSeconds: duration,
                fileSizeBytes: sizeBytes,
                compressionStatus: .none
            )
            historyStore.add(item)
            compressionQueue.enqueueIfTriggered(item: item, settings: settings)
            if settings.captureSystemAudio {
                startSystemAudioPreviewIfPossible()
            }
        } catch {
            activeSession = nil
            phase = .failed(error.localizedDescription)
            if settings.captureSystemAudio {
                startSystemAudioPreviewIfPossible()
            }
        }
    }

    public func beginAreaSelection(startImmediatelyAfter: Bool = false) {
        guard !isSelectingArea else { return }
        isSelectingArea = true
        for win in NSApp.windows where win.isVisible && String(describing: type(of: win)).contains("MenuBarExtra") {
            win.orderOut(nil)
        }
        let controller = AreaSelectionWindowController { [weak self] result in
            guard let self else { return }
            self.isSelectingArea = false
            self.areaOverlayController = nil
            if let result {
                self.settings.captureSourceType = .area
                self.settings.selectedArea = CodableRect(result.rect)
                self.settings.areaDisplayID = result.displayID
                if startImmediatelyAfter {
                    Task { await self.startRecording() }
                }
            }
        }
        self.areaOverlayController = controller
        controller.show()
    }

    public func compressItem(_ item: RecordingItem, targetLimitMB: Int? = nil) {
        compressionQueue.enqueue(
            itemID: item.id,
            url: item.fileURL,
            preset: settings.compressionPreset,
            targetMB: targetLimitMB,
            trashOriginal: settings.trashOriginalAfterCompress
        )
    }

    public func compressExternalFile(url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let item = RecordingItem(
            id: UUID(),
            fileURL: url,
            createdAt: Date(),
            durationSeconds: 0,
            fileSizeBytes: size,
            compressionStatus: .none
        )
        historyStore.add(item)
        let targetMB = settings.autoCompressMode == .fitUnderLimit ? settings.autoCompressTargetMB : nil
        compressionQueue.enqueue(
            itemID: item.id,
            url: url,
            preset: settings.compressionPreset,
            targetMB: targetMB,
            trashOriginal: false
        )
    }

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func copyFileToPasteboard(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
    }

    public func trashItem(_ item: RecordingItem) {
        NSWorkspace.shared.recycle([item.fileURL]) { _, _ in }
        historyStore.remove(id: item.id)
    }

    public func openOutputFolder() {
        settingsStore.ensureOutputDirectoryExists()
        let url = URL(fileURLWithPath: settings.outputDirectoryPath, isDirectory: true)
        NSWorkspace.shared.open(url)
    }

    public func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Выбрать папку"
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputDirectoryPath = url.path
        }
    }

    public func showFloatingHUD() {
        if hudController == nil {
            hudController = FloatingHUDWindowController(appState: self)
        }
        hudController?.show()
    }

    public func hideFloatingHUD() {
        hudController?.hide()
    }

    // MARK: - Private

    private func setupCallbacks() {
        hotkeyManager.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggleRecord:
                self.toggleRecording()
            case .togglePause:
                self.togglePause()
            case .toggleMicMute:
                self.toggleMicMute()
            }
        }

        compressionQueue.onStatusUpdate = { [weak self] id, status, newURL, newSize in
            guard let self else { return }
            self.historyStore.update(id: id) { item in
                item.compressionStatus = status
                if let newURL { item.fileURL = newURL }
                if let newSize { item.fileSizeBytes = newSize }
            }
        }
    }

    public func retainPreviewClient() {
        activePreviewClients += 1
    }

    public func releasePreviewClient() {
        activePreviewClients = max(0, activePreviewClients - 1)
        if activePreviewClients == 0 {
            stopIdleAudioPreviews()
        }
    }

    public func stopIdleAudioPreviews() {
        guard !phase.isActive, phase != .preparing, phase != .finalizing else { return }
        let tapToStop = previewSystemTap
        let micToStop = micEngine
        Task.detached(priority: .utility) {
            tapToStop.stop()
            micToStop.stop()
        }
        systemMeterLevel = 0
        systemMeterClipping = false
        micMeterLevel = 0
        micMeterClipping = false
        // Grace period prevents camera cold-restart lag when switching between popover, window, or recording.
        if !settings.showFloatingCameraWindow {
            cameraEngine.stop(afterGracePeriod: 3.0)
        }
    }

    private func startSystemAudioPreviewIfPossible() {
        guard !phase.isActive, phase != .preparing, phase != .finalizing, settings.captureSystemAudio else { return }
        previewSystemTap.onAudioSamples = { [weak self] samples in
            let (level, clip) = AudioMeterMath.computeLevel(samples: samples)
            Task { @MainActor [weak self] in
                guard let self, !self.phase.isActive else { return }
                self.systemMeterLevel = self.settings.captureSystemAudio ? level : 0
                self.systemMeterClipping = self.settings.captureSystemAudio ? clip : false
            }
        }
        let tap = previewSystemTap
        let excludeSelf = settings.excludeMBSFromCapture
        Task.detached(priority: .userInitiated) {
            do {
                try tap.start(excludeCurrentProcess: excludeSelf)
            } catch {
                MBSLog.trace("audio", "Preview system audio tap start failed: \(error.localizedDescription)")
            }
        }
    }

    public func toggleSystemAudio(_ enabled: Bool) {
        settings.captureSystemAudio = enabled
        if enabled && !phase.isActive {
            startSystemAudioPreviewIfPossible()
        } else if !enabled && !phase.isActive {
            let tap = previewSystemTap
            Task.detached(priority: .utility) { tap.stop() }
            systemMeterLevel = 0
            systemMeterClipping = false
        }
    }

    private func startMicPreviewIfPossible() {
        micEngine.onLevelUpdate = { [weak self] level, clip in
            Task { @MainActor [weak self] in
                guard let self, !self.phase.isActive else { return }
                if self.settings.captureMicrophone && !self.isMicMuted {
                    self.micMeterLevel = level
                    self.micMeterClipping = clip
                } else {
                    self.micMeterLevel = 0
                    self.micMeterClipping = false
                }
            }
        }
        let mic = micEngine
        let uid = settings.microphoneDeviceUID
        let vp = settings.enableVoiceIsolation
        Task.detached(priority: .userInitiated) {
            do {
                try mic.start(deviceUID: uid, voiceProcessing: vp)
                await MainActor.run { [weak self] in
                    if self?.audioWarningMessage?.contains("Микрофон") == true {
                        self?.audioWarningMessage = nil
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.audioWarningMessage = "Микрофон: \(error.localizedDescription)"
                }
            }
        }
    }

    private func abortFailedRecording(message: String) async {
        hideFloatingHUD()
        if let session = activeSession {
            _ = try? await session.stop(using: micEngine)
        }
        activeSession = nil
        phase = .failed(message)
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
