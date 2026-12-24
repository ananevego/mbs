import Foundation
@preconcurrency import AVFoundation
import AppKit

/// Manages webcam capture session for live preview (in popover / floating camera overlay).
public final class CameraCaptureEngine: NSObject, @unchecked Sendable {
    public let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.mbs.camera.session", qos: .userInitiated)
    private var currentInput: AVCaptureDeviceInput?
    private var currentDeviceUID: String?
    private var isRunning = false
    private var pendingStopWorkItem: DispatchWorkItem?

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
            guard let self else { return }
            self.pendingStopWorkItem?.cancel()
            self.pendingStopWorkItem = nil
            self.startOnQueue(deviceUID: deviceUID)
        }
    }

    public func reconfigure(deviceUID: String?) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.pendingStopWorkItem?.cancel()
            self.pendingStopWorkItem = nil
            guard self.isRunning else {
                self.currentDeviceUID = deviceUID
                return
            }
            self.configureInputOnQueue(deviceUID: deviceUID)
        }
    }

    public func stop(afterGracePeriod delay: TimeInterval = 0) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.pendingStopWorkItem?.cancel()
            self.pendingStopWorkItem = nil

            if delay <= 0 {
                self.stopOnQueue()
                return
            }

            let work = DispatchWorkItem { [weak self] in
                self?.pendingStopWorkItem = nil
                self?.stopOnQueue()
            }
            self.pendingStopWorkItem = work
            self.sessionQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func startOnQueue(deviceUID: String?) {
        if isRunning && session.isRunning && (deviceUID == nil || currentDeviceUID == deviceUID) {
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

        // Reuse existing input for the same device to avoid cold-restarting the camera ISP.
        if currentInput != nil && currentDeviceUID == device.uniqueID {
            return
        }

        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) && session.sessionPreset != .hd1280x720 {
            session.sessionPreset = .hd1280x720
        }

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
        isRunning = false
        MBSLog.trace("capture", "CameraCaptureEngine stopped")
    }
}
