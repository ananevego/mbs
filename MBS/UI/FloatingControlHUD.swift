import SwiftUI
import AppKit

/// Compact non-activating floating control pill excluded from screen capture (`sharingType = .none`).
public final class FloatingHUDWindowController {
    private static let frameOriginXKey = "com.mbs.hud.origin.x"
    private static let frameOriginYKey = "com.mbs.hud.origin.y"

    private var panel: NSPanel?
    private let appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    @MainActor
    public func show() {
        if panel == nil {
            createPanel()
        }
        guard let panel else { return }
        restorePosition(for: panel)
        panel.orderFrontRegardless()
    }

    @MainActor
    public func hide() {
        if let panel {
            savePosition(of: panel)
            panel.orderOut(nil)
        }
    }

    @MainActor
    private func createPanel() {
        let hostingView = NSHostingView(rootView: FloatingHUDView(appState: appState))
        hostingView.setFrameSize(hostingView.fittingSize)

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: hostingView.fittingSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.contentView = hostingView
        self.panel = panel
    }

    @MainActor
    private func savePosition(of panel: NSPanel) {
        UserDefaults.standard.set(panel.frame.origin.x, forKey: Self.frameOriginXKey)
        UserDefaults.standard.set(panel.frame.origin.y, forKey: Self.frameOriginYKey)
    }

    @MainActor
    private func restorePosition(for panel: NSPanel) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.frameOriginXKey) != nil {
            let x = defaults.double(forKey: Self.frameOriginXKey)
            let y = defaults.double(forKey: Self.frameOriginYKey)
            let savedOrigin = NSPoint(x: x, y: y)
            let testFrame = NSRect(origin: savedOrigin, size: panel.frame.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(testFrame) }) {
                panel.setFrameOrigin(savedOrigin)
                return
            }
        }
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.midX - panel.frame.width / 2
            let y = vf.maxY - panel.frame.height - 20
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }
}

public struct FloatingHUDView: View {
    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let opaqueMode = reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

        let content = HStack(spacing: 10) {
            HStack(spacing: 6) {
                if appState.phase == .paused {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse, options: reduceMotion ? .nonRepeating : .repeating, isActive: !reduceMotion)
                }

                Text(appState.formattedElapsed)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            Divider()
                .frame(height: 16)

            HStack(spacing: 6) {
                Image(systemName: appState.settings.captureSystemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.caption)
                    .foregroundStyle(appState.audioWarningMessage != nil ? .orange : .secondary)
                MiniMeterDots(level: appState.systemMeterLevel, active: appState.settings.captureSystemAudio)

                Image(systemName: (appState.settings.captureMicrophone && !appState.isMicMuted) ? "mic.fill" : "mic.slash")
                    .font(.caption)
                    .foregroundStyle(appState.isMicMuted ? .orange : .secondary)
                MiniMeterDots(level: appState.micMeterLevel, active: appState.settings.captureMicrophone && !appState.isMicMuted)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Уровень звука: система и микрофон")

            Text(AppState.formatBytes(appState.currentFileSizeBytes))
                .font(.system(size: 12, weight: .regular).monospacedDigit())
                .foregroundStyle(.secondary)

            Divider()
                .frame(height: 16)

            HStack(spacing: 4) {
                Button {
                    appState.toggleMicMute()
                } label: {
                    Image(systemName: appState.isMicMuted ? "mic.slash.fill" : "mic.fill")
                        .foregroundStyle(appState.isMicMuted ? .orange : .primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help("Выключить/включить микрофон (⌘⇧M)")
                .accessibilityLabel(appState.isMicMuted ? "Включить микрофон" : "Выключить микрофон")

                Button {
                    appState.togglePause()
                } label: {
                    Image(systemName: appState.phase == .paused ? "play.fill" : "pause.fill")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help(appState.phase == .paused ? "Продолжить (⌘⇧8)" : "Пауза (⌘⇧8)")
                .accessibilityLabel(appState.phase == .paused ? "Продолжить запись" : "Приостановить запись")

                Button {
                    appState.toggleRecording()
                } label: {
                    Image(systemName: "stop.fill")
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Color.red, in: Circle())
                }
                .buttonStyle(.borderless)
                .help("Остановить запись (⌘⇧9)")
                .accessibilityLabel("Остановить запись")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)

        if opaqueMode {
            content
                .background {
                    Capsule(style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: highContrast ? 1.5 : 1)
                        )
                }
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
                .overlay {
                    if highContrast {
                        Capsule(style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1.5)
                    }
                }
        } else {
            content
                .background {
                    Capsule(style: .continuous)
                        .fill(.ultraThickMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    highContrast ? Color(nsColor: .separatorColor) : Color.primary.opacity(0.14),
                                    lineWidth: highContrast ? 1.5 : 0.5
                                )
                        )
                }
        }
    }
}

private struct MiniMeterDots: View {
    let level: Float
    let active: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { idx in
                let threshold = Float(idx + 1) / 4.0 * 0.8
                RoundedRectangle(cornerRadius: 1)
                    .fill(active && level >= threshold ? Color.green : Color.primary.opacity(0.18))
                    .frame(width: 3, height: CGFloat(6 + idx * 2))
            }
        }
    }
}
