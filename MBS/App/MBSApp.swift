import SwiftUI
import AppKit

@main
struct MBSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        Window("MBS — Запись экрана", id: "recorder") {
            MenuBarPopoverView(appState: appState)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onDisappear {
                    WindowPolicyCoordinator.restoreAccessoryIfNoVisibleWindows()
                }
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarPopoverView(appState: appState)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.menuBarIconName)
                    .symbolRenderingMode(.hierarchical)
                if !appState.menuBarTitle.isEmpty {
                    Text(appState.menuBarTitle)
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("История записей MBS", id: "history") {
            HistoryView(appState: appState)
        }
        .defaultSize(width: 560, height: 420)

        Settings {
            SettingsView(
                settingsStore: appState.settingsStore,
                onMicrophoneConfigChanged: { appState.updateMicrophoneSelection() },
                onChooseOutputFolder: { appState.chooseOutputFolder() },
                onFloatingCameraWindowToggled: { appState.setFloatingCameraWindowEnabled($0) }
            )
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Show main recorder window on initial launch so the app is immediately discoverable;
        // closing it drops cleanly back to Menu Bar (.accessory) mode.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if !flag {
            if let openHandler = AppState.activeInstance?.openRecorderWindowHandler {
                openHandler()
            } else if let recorderWindow = NSApp.windows.first(where: { $0.identifier?.rawValue == "recorder" || $0.title.contains("MBS — Запись") }) {
                recorderWindow.isReleasedWhenClosed = false
                recorderWindow.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState = AppState.activeInstance, appState.phase.isActive else {
            return .terminateNow
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Идёт запись экрана"
        alert.informativeText = "Остановить запись и сохранить файл перед выходом из MBS?"
        alert.addButton(withTitle: "Остановить и выйти")
        alert.addButton(withTitle: "Продолжить запись")
        alert.alertStyle = .warning

        if alert.runModal() == .alertFirstButtonReturn {
            Task { @MainActor in
                await appState.stopRecording()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateCancel
    }
}
