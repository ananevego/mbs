import SwiftUI
import AppKit

/// Segmented VU meter bar with explicit clipping indication and VoiceOver value support.
struct LevelMeterBar: View {
    let level: Float
    let isClipping: Bool
    let isEnabled: Bool
    let accessibilityTitle: String

    private let segmentCount = 12

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segmentCount, id: \.self) { index in
                let threshold = Float(index + 1) / Float(segmentCount)
                let active = isEnabled && level >= threshold * 0.85
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(segmentColor(for: index, active: active))
                    .frame(width: 4, height: 12)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(isEnabled ? "\(Int(level * 100))%" : "Выключено")
    }

    private func segmentColor(for index: Int, active: Bool) -> Color {
        guard active else {
            return Color.primary.opacity(0.14)
        }
        if index >= segmentCount - 2 {
            return isClipping ? .red : .orange
        }
        if index >= segmentCount - 4 {
            return .yellow
        }
        return .green
    }
}

/// Focused Menu Bar Popover following Apple HIG discipline: Target -> Sound Verification -> Record.
public struct MenuBarPopoverView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showAudioVolumes = false

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            if !appState.permissions.hasScreenRecordingPermission {
                screenPermissionBanner
            }

            if appState.settings.captureMicrophone && !appState.permissions.hasMicrophonePermission {
                microphonePermissionBanner
            }

            if case .failed(let errorMessage) = appState.phase {
                errorBanner(errorMessage)
            }

            sourceSection

            Divider()

            cameraSection

            Divider()

            audioSection

            Divider()

            qualityAndCompressionSection

            primaryRecordButton

            if let latest = appState.historyStore.latestItem, !appState.phase.isActive {
                Divider()
                latestRecordingRow(latest)
            }
        }
        .padding(14)
        .frame(width: 316)
        .onAppear {
            appState.retainPreviewClient()
        }
        .task {
            appState.openRecorderWindowHandler = { [openWindow] in
                openWindow(id: "recorder")
            }
            await appState.refreshAllSources()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await appState.refreshAllSources()
            }
        }
        .onDisappear {
            appState.releasePreviewClient()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            statusIndicator

            Spacer()

            Button {
                openHistoryWindow()
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help("История записей")
            .accessibilityLabel("История записей")

            Button {
                openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help("Настройки (⌘,)")
            .accessibilityLabel("Настройки")

            Menu {
                Button("Открыть главное окно") {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "recorder")
                }
                Button("Открыть папку записей") {
                    appState.openOutputFolder()
                }
                Button("Сжать стороннее видео…") {
                    pickFileForCompression()
                }
                Divider()
                Button("Завершить MBS") {
                    NSApplication.shared.terminate(nil)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Дополнительно")
            .accessibilityLabel("Меню действий")
        }
    }

    private var statusIndicator: some View {
        HStack(spacing: 6) {
            if appState.phase == .recording {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: reduceMotion ? .nonRepeating : .repeating, isActive: !reduceMotion)
                Text("Идёт запись · \(appState.formattedElapsed)")
                    .font(.headline)
                    .monospacedDigit()
            } else if appState.phase == .paused {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.orange)
                Text("Пауза · \(appState.formattedElapsed)")
                    .font(.headline)
                    .monospacedDigit()
            } else if appState.compressionQueue.isCompressing {
                Image(systemName: "bolt.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("Сжатие \(Int(appState.compressionQueue.activeProgress * 100))%")
                    .font(.headline)
                    .monospacedDigit()
            } else {
                Image(systemName: "record.circle")
                    .foregroundStyle(.secondary)
                Text(appState.phase.statusText)
                    .font(.headline)
                    .lineLimit(1)
            }
        }
    }

    private var screenPermissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Нужен доступ к записи экрана и системного звука", systemImage: "exclamationmark.shield")
                .font(.callout.weight(.medium))
            Text("Если MBS.app уже включён в списке — удалите его («−») и добавьте заново после сборки.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Открыть настройки") {
                    appState.permissions.requestScreenRecordingAccess()
                    appState.permissions.openScreenRecordingSettings()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Button("Перезапустить") {
                    appState.permissions.relaunchApp()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var microphonePermissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Нет доступа к микрофону", systemImage: "mic.slash.circle")
                .font(.callout.weight(.medium))
            HStack(spacing: 8) {
                if appState.permissions.microphoneStatus == .notDetermined {
                    Button("Разрешить микрофон") {
                        Task {
                            let granted = await appState.permissions.requestMicrophoneAccess()
                            if granted {
                                await appState.toggleMicrophone(true)
                            }
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Открыть настройки микрофона") {
                        appState.permissions.openMicrophoneSettings()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                appState.dismissFailure()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Скрыть ошибку")
        }
        .padding(10)
        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Источник", selection: $appState.settings.captureSourceType) {
                ForEach(CaptureSourceType.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(appState.phase.isActive)

            switch appState.settings.captureSourceType {
            case .display:
                if appState.availableDisplays.count > 1 {
                    Picker("Дисплей", selection: Binding(
                        get: { appState.settings.selectedDisplayID ?? appState.availableDisplays.first?.id ?? 0 },
                        set: { appState.settings.selectedDisplayID = $0 }
                    )) {
                        ForEach(appState.availableDisplays) { display in
                            Text("\(display.name) (\(display.width)×\(display.height))").tag(display.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(appState.phase.isActive)
                } else if let first = appState.availableDisplays.first {
                    Text("Дисплей: \(first.name) (\(first.width)×\(first.height))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

            case .window:
                Picker("Окно", selection: Binding(
                    get: { appState.settings.selectedWindowID ?? appState.availableWindows.first?.id ?? 0 },
                    set: { newID in
                        appState.settings.selectedWindowID = newID
                        if let win = appState.availableWindows.first(where: { $0.id == newID }) {
                            appState.settings.selectedWindowTitle = "\(win.appName) — \(win.title)"
                        }
                    }
                )) {
                    if appState.availableWindows.isEmpty {
                        Text("Нет доступных окон").tag(UInt32(0))
                    } else {
                        ForEach(appState.availableWindows) { win in
                            Text("\(win.appName) — \(win.title)").tag(win.id)
                        }
                    }
                }
                .labelsHidden()
                .disabled(appState.phase.isActive)

            case .area:
                HStack {
                    if let area = appState.settings.selectedArea {
                        Text("Область: \(Int(area.width))×\(Int(area.height))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Область не выбрана")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Выбрать область…") {
                        appState.beginAreaSelection()
                    }
                    .controlSize(.small)
                    .disabled(appState.phase.isActive)
                }
            }
        }
    }

    private var cameraSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: appState.settings.cameraPreviewEnabled ? "video.fill" : "video.slash")
                    .frame(width: 18)
                    .foregroundStyle(appState.settings.cameraPreviewEnabled ? .primary : .secondary)

                Picker("", selection: Binding(
                    get: { appState.settings.selectedCameraUID ?? "" },
                    set: { newUID in
                        appState.settings.selectedCameraUID = newUID.isEmpty ? nil : newUID
                        appState.updateCameraSelection()
                    }
                )) {
                    Text("Веб-камера (авто)").tag("")
                    ForEach(appState.availableCameras) { cam in
                        Text(cam.name).tag(cam.uid)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 180, alignment: .leading)

                Spacer()

                Toggle("", isOn: Binding(
                    get: { appState.settings.cameraPreviewEnabled },
                    set: { newVal in
                        Task { await appState.toggleCameraPreview(newVal) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if appState.settings.cameraPreviewEnabled {
                if appState.permissions.hasCameraPermission {
                    ZStack(alignment: .bottomTrailing) {
                        CameraPreviewLayerView(
                            session: appState.cameraSession,
                            isMirrored: appState.settings.mirrorCameraPreview
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 156)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        )

                        HStack(spacing: 6) {
                            Button {
                                appState.settings.mirrorCameraPreview.toggle()
                            } label: {
                                Image(systemName: "arrow.left.and.right")
                                    .font(.caption)
                                    .foregroundStyle(.white)
                                    .frame(width: 24, height: 24)
                                    .background(.black.opacity(0.6), in: Circle())
                            }
                            .buttonStyle(.borderless)
                            .help("Отразить по горизонтали")
                            .accessibilityLabel("Отразить камеру по горизонтали")
                        }
                        .padding(6)
                    }

                    Toggle("Плавающее окно камеры на экране", isOn: Binding(
                        get: { appState.settings.showFloatingCameraWindow },
                        set: { newVal in
                            appState.setFloatingCameraWindowEnabled(newVal)
                        }
                    ))
                    .font(.callout)
                    .toggleStyle(.checkbox)

                    if appState.settings.showFloatingCameraWindow {
                        Toggle("Показывать в записи экрана", isOn: Binding(
                            get: { appState.settings.includeCameraInRecording },
                            set: { newVal in
                                appState.settings.includeCameraInRecording = newVal
                                appState.updateCameraOverlayPolicy()
                            }
                        ))
                        .font(.callout)
                        .toggleStyle(.checkbox)
                        .padding(.leading, 18)
                    }
                } else {
                    HStack {
                        Text("Нужен доступ к камере")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Разрешить") {
                            Task {
                                let granted = await appState.permissions.requestCameraAccess()
                                if granted {
                                    await appState.toggleCameraPreview(true)
                                }
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Звук")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showAudioVolumes.toggle()
                    }
                } label: {
                    Image(systemName: showAudioVolumes ? "slider.horizontal.2.gobackward" : "slider.horizontal.3")
                        .font(.callout)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Громкость каналов")
                .accessibilityLabel("Показать ползунки громкости")
            }

            HStack(spacing: 8) {
                Image(systemName: appState.settings.captureSystemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                    .frame(width: 18)
                    .foregroundStyle(appState.settings.captureSystemAudio ? .primary : .secondary)

                Text("Системный звук")
                    .font(.body)

                Spacer()

                LevelMeterBar(
                    level: appState.systemMeterLevel,
                    isClipping: appState.systemMeterClipping,
                    isEnabled: appState.settings.captureSystemAudio,
                    accessibilityTitle: "Уровень системного звука"
                )

                Toggle("", isOn: Binding(
                    get: { appState.settings.captureSystemAudio },
                    set: { newVal in
                        appState.toggleSystemAudio(newVal)
                    }
                ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(appState.phase.isActive)
            }

            if showAudioVolumes && appState.settings.captureSystemAudio {
                HStack(spacing: 8) {
                    Text("Усиление")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Slider(value: $appState.settings.systemAudioVolume, in: 0...2.0)
                    Text("\(Int(appState.settings.systemAudioVolume * 100))%")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.leading, 26)
            }

            HStack(spacing: 8) {
                Image(systemName: (appState.settings.captureMicrophone && !appState.isMicMuted) ? "mic.fill" : "mic.slash")
                    .frame(width: 18)
                    .foregroundStyle(appState.settings.captureMicrophone ? .primary : .secondary)

                Picker("", selection: Binding(
                    get: { appState.settings.microphoneDeviceUID ?? "" },
                    set: { newUID in
                        appState.settings.microphoneDeviceUID = newUID.isEmpty ? nil : newUID
                        appState.updateMicrophoneSelection()
                    }
                )) {
                    Text("Микрофон (авто)").tag("")
                    ForEach(appState.availableMicrophones) { dev in
                        Text(dev.name).tag(dev.uid)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 135, alignment: .leading)

                Spacer()

                LevelMeterBar(
                    level: appState.micMeterLevel,
                    isClipping: appState.micMeterClipping,
                    isEnabled: appState.settings.captureMicrophone && !appState.isMicMuted,
                    accessibilityTitle: "Уровень микрофона"
                )

                Toggle("", isOn: Binding(
                    get: { appState.settings.captureMicrophone },
                    set: { newVal in
                        Task { await appState.toggleMicrophone(newVal) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if showAudioVolumes && appState.settings.captureMicrophone {
                HStack(spacing: 8) {
                    Text("Усиление")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Slider(value: $appState.settings.microphoneVolume, in: 0...2.0)
                    Text("\(Int(appState.settings.microphoneVolume * 100))%")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.leading, 26)
            }

            if let warning = appState.audioWarningMessage {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var qualityAndCompressionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Качество")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Качество", selection: Binding(
                    get: { appState.settings.qualityPreset },
                    set: { appState.settingsStore.applyPreset($0) }
                )) {
                    ForEach(RecordingQualityPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(appState.phase.isActive)
            }

            HStack {
                Text(appState.settings.autoCompressSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Изменить") {
                    openSettingsWindow()
                }
                .buttonStyle(.link)
                .font(.callout)
            }
        }
    }

    private var primaryRecordButton: some View {
        HStack(spacing: 8) {
            if appState.phase.isActive {
                Button {
                    appState.togglePause()
                } label: {
                    Label(appState.phase == .paused ? "Продолжить" : "Пауза",
                          systemImage: appState.phase == .paused ? "play.fill" : "pause.fill")
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    appState.toggleRecording()
                } label: {
                    Label("Остановить", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
            } else {
                Button {
                    appState.toggleRecording()
                } label: {
                    HStack {
                        Image(systemName: "record.circle.fill")
                        Text("Начать запись")
                            .fontWeight(.semibold)
                        Spacer()
                        Text("⌘⇧9")
                            .font(.callout)
                            .opacity(0.85)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(appState.phase == .preparing || appState.phase == .finalizing)
            }
        }
    }

    private func latestRecordingRow(_ item: RecordingItem) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(latestSubtitle(item))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            Button("Открыть") {
                appState.revealInFinder(item.fileURL)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
    }

    private func latestSubtitle(_ item: RecordingItem) -> String {
        let dur = AppState.formatDuration(item.durationSeconds)
        switch item.compressionStatus {
        case .compressed(let orig, let comp):
            return "\(dur) · \(AppState.formatBytes(orig)) → \(AppState.formatBytes(comp))"
        case .compressing(let pct):
            return "\(dur) · сжатие \(Int(pct * 100))%"
        case .queued:
            return "\(dur) · в очереди сжатия"
        default:
            return "\(dur) · \(AppState.formatBytes(item.fileSizeBytes))"
        }
    }

    private func openSettingsWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }

    private func openHistoryWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "history")
    }

    private func pickFileForCompression() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.prompt = "Сжать"
        if panel.runModal() == .OK, let url = panel.url {
            appState.compressExternalFile(url: url)
        }
    }
}
