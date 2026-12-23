import SwiftUI
import AppKit
import ServiceManagement

/// Native macOS Settings window (`⌘,`) with four toolbar tabs.
public struct SettingsView: View {
    @Bindable var settingsStore: SettingsStore
    var onMicrophoneConfigChanged: () -> Void
    var onChooseOutputFolder: () -> Void
    var onFloatingCameraWindowToggled: (Bool) -> Void

    public init(
        settingsStore: SettingsStore,
        onMicrophoneConfigChanged: @escaping () -> Void,
        onChooseOutputFolder: @escaping () -> Void,
        onFloatingCameraWindowToggled: @escaping (Bool) -> Void = { _ in }
    ) {
        self.settingsStore = settingsStore
        self.onMicrophoneConfigChanged = onMicrophoneConfigChanged
        self.onChooseOutputFolder = onChooseOutputFolder
        self.onFloatingCameraWindowToggled = onFloatingCameraWindowToggled
    }

    public var body: some View {
        TabView {
            GeneralSettingsTab(
                settingsStore: settingsStore,
                onChooseOutputFolder: onChooseOutputFolder,
                onFloatingCameraWindowToggled: onFloatingCameraWindowToggled
            )
            .tabItem {
                Label("Основные", systemImage: "gearshape")
            }

            AudioSettingsTab(
                settingsStore: settingsStore,
                onMicrophoneConfigChanged: onMicrophoneConfigChanged
            )
            .tabItem {
                Label("Звук", systemImage: "speaker.wave.2")
            }

            CompressionSettingsTab(settingsStore: settingsStore)
                .tabItem {
                    Label("Автосжатие", systemImage: "bolt.circle")
                }

            ShortcutsSettingsTab()
                .tabItem {
                    Label("Клавиши", systemImage: "command")
                }
        }
        .frame(width: 480, height: 360)
        .onDisappear {
            WindowPolicyCoordinator.restoreAccessoryIfNoVisibleWindows()
        }
    }
}

private struct GeneralSettingsTab: View {
    @Bindable var settingsStore: SettingsStore
    var onChooseOutputFolder: () -> Void
    var onFloatingCameraWindowToggled: (Bool) -> Void

    var body: some View {
        Form {
            Section("Видео") {
                Picker("Кодек", selection: $settingsStore.settings.videoCodec) {
                    ForEach(VideoCodecOption.allCases) { codec in
                        Text(codec.title).tag(codec)
                    }
                }

                Picker("Частота кадров", selection: $settingsStore.settings.customFrameRate) {
                    Text("24 fps").tag(24)
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }

                Picker("Максимальное разрешение", selection: $settingsStore.settings.resolutionCap) {
                    ForEach(ResolutionCap.allCases) { cap in
                        Text(cap.title).tag(cap)
                    }
                }

                Toggle("Показывать курсор мыши", isOn: $settingsStore.settings.showCursor)
                Toggle("Исключать окна и звуки MBS из записи", isOn: $settingsStore.settings.excludeMBSFromCapture)
                Toggle("Отражать веб-камеру зеркально", isOn: $settingsStore.settings.mirrorCameraPreview)
                Toggle("Плавающее окно веб-камеры поверх экрана", isOn: Binding(
                    get: { settingsStore.settings.showFloatingCameraWindow },
                    set: { newVal in
                        onFloatingCameraWindowToggled(newVal)
                    }
                ))
            }

            Section("Сохранение") {
                HStack {
                    Text("Папка")
                    Spacer()
                    Text(settingsStore.settings.outputDirectoryPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Button("Выбрать…") {
                        onChooseOutputFolder()
                    }
                }

                Picker("Контейнер", selection: $settingsStore.settings.containerFormat) {
                    ForEach(ContainerFormat.allCases) { fmt in
                        Text(fmt.title).tag(fmt)
                    }
                }

                Toggle("Показывать плавающую панель управления", isOn: $settingsStore.settings.showFloatingHUD)

                Toggle("Запускать MBS при входе в Mac", isOn: Binding(
                    get: { SMAppService.mainApp.status == .enabled },
                    set: { enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            // Ignore registration error when running from unbundled debug build
                        }
                    }
                ))
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }
}

private struct AudioSettingsTab: View {
    @Bindable var settingsStore: SettingsStore
    var onMicrophoneConfigChanged: () -> Void

    var body: some View {
        Form {
            Section("Дорожки и микс") {
                Picker("Сохранение дорожек", selection: $settingsStore.settings.audioTrackLayout) {
                    ForEach(AudioTrackLayout.allCases) { layout in
                        Text(layout.title).tag(layout)
                    }
                }

                Text("В режиме 2 дорожек системный звук и микрофон записываются раздельно в одном файле — удобно для последующего монтажа.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Уровни и обработка") {
                HStack {
                    Text("Системный звук")
                    Slider(value: $settingsStore.settings.systemAudioVolume, in: 0...2.0)
                    Text("\(Int(settingsStore.settings.systemAudioVolume * 100))%")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }

                HStack {
                    Text("Микрофон")
                    Slider(value: $settingsStore.settings.microphoneVolume, in: 0...2.0)
                    Text("\(Int(settingsStore.settings.microphoneVolume * 100))%")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }

                Toggle("Шумо- и эхоподавление (Voice Processing)", isOn: Binding(
                    get: { settingsStore.settings.enableVoiceIsolation },
                    set: { val in
                        settingsStore.settings.enableVoiceIsolation = val
                        onMicrophoneConfigChanged()
                    }
                ))
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }
}

private struct CompressionSettingsTab: View {
    @Bindable var settingsStore: SettingsStore

    var body: some View {
        Form {
            Section("Автоматическое сжатие после записи") {
                Picker("Правило", selection: $settingsStore.settings.autoCompressMode) {
                    ForEach(AutoCompressMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                if settingsStore.settings.autoCompressMode == .ifExceedsSize {
                    Stepper(
                        "Порог размера: \(settingsStore.settings.autoCompressThresholdMB) МБ",
                        value: $settingsStore.settings.autoCompressThresholdMB,
                        in: 20...2000,
                        step: 25
                    )
                }

                if settingsStore.settings.autoCompressMode == .fitUnderLimit {
                    Stepper(
                        "Целевой размер: до \(settingsStore.settings.autoCompressTargetMB) МБ",
                        value: $settingsStore.settings.autoCompressTargetMB,
                        in: 10...1900,
                        step: 10
                    )
                }

                Picker("Профиль сжатия", selection: $settingsStore.settings.compressionPreset) {
                    ForEach(CompressionPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }

                Toggle("Перемещать оригинал в Корзину после проверки", isOn: $settingsStore.settings.trashOriginalAfterCompress)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }
}

private struct ShortcutsSettingsTab: View {
    var body: some View {
        Form {
            Section("Глобальные горячие клавиши") {
                LabeledContent("Начать / Остановить запись", value: "⌘⇧9")
                LabeledContent("Пауза / Продолжить", value: "⌘⇧8")
                LabeledContent("Выключить / Включить микрофон", value: "⌘⇧M")
            }

            Section {
                Text("Глобальные сочетания клавиш регистрируются через системный Carbon EventHotKey и не требуют выдачи прав Универсального доступа (Accessibility).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }
}

@MainActor
public enum WindowPolicyCoordinator {
    public static func restoreAccessoryIfNoVisibleWindows() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let hasVisibleStandardWindow = NSApp.windows.contains { win in
                win.isVisible &&
                win.level == .normal &&
                !(win is NSPanel) &&
                String(describing: type(of: win)) != "NSStatusBarWindow"
            }
            if !hasVisibleStandardWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
