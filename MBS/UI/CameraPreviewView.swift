import SwiftUI
import AppKit
@preconcurrency import AVFoundation

/// NSViewRepresentable wrapping `AVCaptureVideoPreviewLayer` for zero-CPU GPU-rendered webcam preview.
public struct CameraPreviewLayerView: NSViewRepresentable {
    public let session: AVCaptureSession
    public let isMirrored: Bool

    public init(session: AVCaptureSession, isMirrored: Bool) {
        self.session = session
        self.isMirrored = isMirrored
    }

    public func makeNSView(context: Context) -> CameraPreviewNSView {
        let view = CameraPreviewNSView(session: session)
        view.setMirrored(isMirrored)
        return view
    }

    public func updateNSView(_ nsView: CameraPreviewNSView, context: Context) {
        nsView.setSession(session)
        nsView.setMirrored(isMirrored)
    }
}

public final class CameraPreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer
    private var desiredMirrored: Bool = true

    public init(session: AVCaptureSession) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSessionStarted),
            name: AVCaptureSession.didStartRunningNotification,
            object: session
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleSessionStarted() {
        Task { @MainActor [weak self] in
            self?.applyMirroring()
        }
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
        applyMirroring()
    }

    public func setSession(_ session: AVCaptureSession) {
        if previewLayer.session !== session {
            NotificationCenter.default.removeObserver(self, name: AVCaptureSession.didStartRunningNotification, object: previewLayer.session)
            previewLayer.session = session
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleSessionStarted),
                name: AVCaptureSession.didStartRunningNotification,
                object: session
            )
            applyMirroring()
        }
    }

    public func setMirrored(_ mirrored: Bool) {
        desiredMirrored = mirrored
        applyMirroring()
    }

    private func applyMirroring() {
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            if connection.isVideoMirrorroredCompatible(desiredMirrored) {
                connection.isVideoMirrored = desiredMirrored
            }
        }
    }
}

private extension AVCaptureConnection {
    func isVideoMirrorroredCompatible(_ target: Bool) -> Bool {
        isVideoMirroringSupported && isVideoMirrored != target
    }
}

/// Floating draggable camera overlay window.
/// When `includeInRecording` is true (`sharingType = .readOnly`), it appears on top of recorded screen/display captures too.
public final class CameraOverlayWindowController {
    private static let originXKey = "com.mbs.camera.origin.x"
    private static let originYKey = "com.mbs.camera.origin.y"

    private var panel: NSPanel?
    private let appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    @MainActor
    public func show(includeInRecording: Bool) {
        if panel == nil {
            createPanel()
        }
        guard let panel else { return }
        panel.sharingType = includeInRecording ? .readOnly : .none
        restorePosition(for: panel)
        panel.orderFrontRegardless()
    }

    @MainActor
    public func updateSharingPolicy(includeInRecording: Bool) {
        panel?.sharingType = includeInRecording ? .readOnly : .none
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
        let hostingView = NSHostingView(rootView: FloatingCameraBubbleView(appState: appState))
        hostingView.setFrameSize(hostingView.fittingSize)

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: hostingView.fittingSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.title = "MBS Camera Preview"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.contentView = hostingView
        self.panel = panel
    }

    @MainActor
    private func savePosition(of panel: NSPanel) {
        UserDefaults.standard.set(panel.frame.origin.x, forKey: Self.originXKey)
        UserDefaults.standard.set(panel.frame.origin.y, forKey: Self.originYKey)
    }

    @MainActor
    private func restorePosition(for panel: NSPanel) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.originXKey) != nil {
            let x = defaults.double(forKey: Self.originXKey)
            let y = defaults.double(forKey: Self.originYKey)
            let savedOrigin = NSPoint(x: x, y: y)
            let testFrame = NSRect(origin: savedOrigin, size: panel.frame.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(testFrame) }) {
                panel.setFrameOrigin(savedOrigin)
                return
            }
        }
        // Default: bottom-right corner above Dock
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.maxX - panel.frame.width - 24
            let y = vf.minY + 24
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }
}

public struct FloatingCameraBubbleView: View {
    @Bindable var appState: AppState
    @State private var isHovering = false

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            CameraPreviewLayerView(
                session: appState.cameraSession,
                isMirrored: appState.settings.mirrorCameraPreview
            )
            .frame(width: 220, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
            )
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black)
            )

            if isHovering {
                HStack(spacing: 4) {
                    Button {
                        appState.settings.mirrorCameraPreview.toggle()
                    } label: {
                        Image(systemName: "arrow.left.and.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(.black.opacity(0.6), in: Circle())
                    }
                    .buttonStyle(.borderless)
                    .help("Отразить по горизонтали")
                    .accessibilityLabel("Отразить камеру по горизонтали")

                    Button {
                        appState.setFloatingCameraWindowEnabled(false)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(.black.opacity(0.6), in: Circle())
                    }
                    .buttonStyle(.borderless)
                    .help("Закрыть плавающее окно")
                    .accessibilityLabel("Закрыть плавающее окно камеры")
                }
                .padding(8)
            }
        }
        .padding(4)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }
}
