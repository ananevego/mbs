import Foundation
import AVFoundation
import CoreGraphics
import AppKit
import Observation
@preconcurrency import ScreenCaptureKit

@MainActor
@Observable
public final class PermissionsManager {
    public private(set) var hasScreenRecordingPermission: Bool = false
    public private(set) var microphoneStatus: AVAuthorizationStatus = .notDetermined
    public private(set) var cameraStatus: AVAuthorizationStatus = .notDetermined

    public var hasMicrophonePermission: Bool {
        microphoneStatus == .authorized
    }

    public var hasCameraPermission: Bool {
        cameraStatus == .authorized
    }

    public init() {
        refresh()
    }

    public func refresh() {
        hasScreenRecordingPermission = CGPreflightScreenCaptureAccess()
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
        MBSLog.permissions.info("Permissions refreshed: screen=\(self.hasScreenRecordingPermission), micRaw=\(self.microphoneStatus.rawValue), camRaw=\(self.cameraStatus.rawValue)")
    }

    /// Probes ScreenCaptureKit directly when `CGPreflightScreenCaptureAccess()` returns false
    /// (for example right after toggling permission without relaunching).
    public func verifyScreenRecordingAccessAsync() async -> Bool {
        if CGPreflightScreenCaptureAccess() {
            hasScreenRecordingPermission = true
            return true
        }
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            hasScreenRecordingPermission = true
            MBSLog.trace("permissions", "SCShareableContent probe succeeded despite CGPreflight=false")
            return true
        } catch {
            hasScreenRecordingPermission = false
            MBSLog.trace("permissions", "Screen recording denied/unavailable: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    public func requestScreenRecordingAccess() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let granted = CGRequestScreenCaptureAccess()
        hasScreenRecordingPermission = granted
        MBSLog.permissions.info("Requested ScreenCapture access: granted=\(granted)")
        return granted
    }

    /// Requests microphone permission safely even when app runs as `.accessory` (Menu Bar agent),
    /// ensuring the TCC dialog can actually appear in front of other apps.
    public func requestMicrophoneAccess() async -> Bool {
        let current = AVCaptureDevice.authorizationStatus(for: .audio)
        microphoneStatus = current
        if current == .authorized {
            return true
        }
        if current == .denied || current == .restricted {
            MBSLog.permissions.warning("Microphone denied/restricted (status=\(current.rawValue)), opening settings")
            openMicrophoneSettings()
            return false
        }

        NSApp.activate(ignoringOtherApps: true)
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        MBSLog.permissions.info("Requested Microphone access: granted=\(granted), newStatus=\(self.microphoneStatus.rawValue)")
        return granted
    }

    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    public func requestCameraAccess() async -> Bool {
        let current = AVCaptureDevice.authorizationStatus(for: .video)
        cameraStatus = current
        if current == .authorized {
            return true
        }
        if current == .denied || current == .restricted {
            MBSLog.permissions.warning("Camera denied/restricted (status=\(current.rawValue)), opening settings")
            openCameraSettings()
            return false
        }

        NSApp.activate(ignoringOtherApps: true)
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
        MBSLog.permissions.info("Requested Camera access: granted=\(granted), newStatus=\(self.cameraStatus.rawValue)")
        return granted
    }

    public func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    public func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
