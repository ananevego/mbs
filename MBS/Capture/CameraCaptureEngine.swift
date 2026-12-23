import Foundation
@preconcurrency import AVFoundation
import AppKit

/// Manages webcam capture session for live preview (in popover / floating camera overlay).
public final class CameraCaptureEngine: NSObject, @unchecked Sendable {
    public let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.mbs.camera.session")
    private var currentInput: AVCaptureDeviceInput?
    private var currentDeviceUID: String?
    private var isRunning = false

    public override init() {
        super.init()
    }

    public static func listVideoDevices() -> [VideoInputDeviceInfo] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.map {
            VideoInputDeviceInfo(uid: $0.uniqueID, name: $0.localizedName)
        }
    }

    public func start(deviceUID: String?) {
        sessionQueue.async { [weak self] in
            self?.startOnQueue(deviceUID: deviceUID)
        }
    }

    public func reconfigure(deviceUID: String?) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.isRunning else {
                self.currentDeviceUID = deviceUID
                return
            }
            self.configureInputOnQueue(deviceUID: deviceUID)
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    private func startOnQueue(deviceUID: String?) {
        if isRunning && currentDeviceUID == deviceUID {
            return
        }
        configureInputOnQueue(deviceUID: deviceUID)
        if !session.isRunning {
            session.startRunning()
        }
        isRunning = session.isRunning
        MBSLog.capture.info("CameraCaptureEngine started (running=\(self.isRunning))")
        MBSLog.trace("capture", "CameraCaptureEngine started (running=\(self.isRunning), uid=\(deviceUID ?? "auto"))")
    }

    private func configureInputOnQueue(deviceUID: String?) {
        let targetDevice: AVCaptureDevice?
        if let uid = deviceUID {
            targetDevice = AVCaptureDevice(uniqueID: uid) ?? AVCaptureDevice.default(for: .video)
        } else {
            targetDevice = AVCaptureDevice.default(for: .video)
        }

        guard let device = targetDevice else {
            MBSLog.trace("capture", "No camera device found")
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .hd1280x720

        if let existing = currentInput {
            session.removeInput(existing)
            currentInput = nil
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) {
                session.addInput(input)
                currentInput = input
                currentDeviceUID = device.uniqueID
            }
        } catch {
            MBSLog.trace("capture", "Failed to add camera input: \(error.localizedDescription)")
        }

        session.commitConfiguration()
    }

    private func stopOnQueue() {
        guard isRunning || session.isRunning else { return }
        session.stopRunning()
        if let existing = currentInput {
            session.beginConfiguration()
            session.removeInput(existing)
            session.commitConfiguration()
            currentInput = nil
        }
        isRunning = false
        MBSLog.trace("capture", "CameraCaptureEngine stopped")
    }
}
