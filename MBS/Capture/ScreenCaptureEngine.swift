import Foundation
@preconcurrency import ScreenCaptureKit
import CoreMedia
import AppKit

/// Captures display, window, or area video + system audio via ScreenCaptureKit.
public final class ScreenCaptureEngine: NSObject, @unchecked Sendable {
    public struct CaptureTargetInfo: Sendable {
        public let filter: SCContentFilter
        public let geometry: VideoOutputGeometry
        public let sourceRect: CGRect?

        public var pixelWidth: Int { geometry.width }
        public var pixelHeight: Int { geometry.height }
    }

    public var onVideoFrame: (@Sendable (VideoFramePacket) -> Void)?
    public var onSystemAudioSample: (@Sendable (CMSampleBuffer) -> Void)?
    public var onStreamStoppedWithError: (@Sendable (Error) -> Void)?

    private var stream: SCStream?
    private let videoQueue = DispatchQueue(label: "com.mbs.sck.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.mbs.sck.audio", qos: .userInteractive)

    public override init() {
        super.init()
    }

    public static func fetchShareableContent() async throws -> SCShareableContent {
        try await SourceCatalogService.shared.fetchShareableContent()
    }

    public func resolveTarget(settings: RecordingSettings) async throws -> CaptureTargetInfo {
        let content = try await Self.fetchShareableContent()

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps: [SCRunningApplication] = settings.excludeMBSFromCapture
            ? content.applications.filter { $0.processID == currentPID }
            : []

        // When the user wants the floating camera overlay recorded on screen, explicitly except its SCWindow
        // so `excludeMBSFromCapture` still hides the popover/HUD/Settings while keeping the camera bubble visible.
        let exceptedWindows: [SCWindow]
        if settings.excludeMBSFromCapture &&
            settings.cameraPreviewEnabled &&
            settings.showFloatingCameraWindow &&
            settings.includeCameraInRecording {
            exceptedWindows = content.windows.filter {
                $0.owningApplication?.processID == currentPID &&
                ($0.title ?? "").contains("MBS Camera Preview")
            }
        } else {
            exceptedWindows = []
        }

        switch settings.captureSourceType {
        case .display:
            let display = content.displays.first(where: { $0.displayID == settings.selectedDisplayID })
                ?? content.displays.first
            guard let display else {
                throw NSError(domain: "com.mbs.capture", code: -1, userInfo: [NSLocalizedDescriptionKey: "Не найден ни один дисплей."])
            }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: exceptedWindows)
            let scale = SourceCatalogService.backingScale(for: display.displayID)
            let rawWidth = Int(CGFloat(display.width) * scale)
            let rawHeight = Int(CGFloat(display.height) * scale)
            let (w, h) = MediaGeometryUtils.cappedSize(width: rawWidth, height: rawHeight, maxHeight: settings.resolutionCap.maxHeight)
            let geometry = VideoOutputGeometry(width: w, height: h, frameRate: settings.customFrameRate)
            return CaptureTargetInfo(filter: filter, geometry: geometry, sourceRect: nil)

        case .window:
            let window = content.windows.first(where: { $0.windowID == settings.selectedWindowID })
                ?? content.windows.first(where: {
                    $0.isOnScreen && $0.frame.width > 120 && $0.frame.height > 120 &&
                    $0.owningApplication?.processID != currentPID
                })
            guard let window else {
                throw NSError(domain: "com.mbs.capture", code: -2, userInfo: [NSLocalizedDescriptionKey: "Не найдено окно для записи."])
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = SourceCatalogService.backingScaleForWindow(window.frame)
            let rawWidth = Int(window.frame.width * scale)
            let rawHeight = Int(window.frame.height * scale)
            let (w, h) = MediaGeometryUtils.cappedSize(width: rawWidth, height: rawHeight, maxHeight: settings.resolutionCap.maxHeight)
            let geometry = VideoOutputGeometry(width: w, height: h, frameRate: settings.customFrameRate)
            return CaptureTargetInfo(filter: filter, geometry: geometry, sourceRect: nil)

        case .area:
            let display = content.displays.first(where: { $0.displayID == (settings.areaDisplayID ?? settings.selectedDisplayID) })
                ?? content.displays.first
            guard let display else {
                throw NSError(domain: "com.mbs.capture", code: -3, userInfo: [NSLocalizedDescriptionKey: "Не найден дисплей для выбранной области."])
            }
            let areaRect = settings.selectedArea?.cgRect ?? CGRect(x: 100, y: 100, width: 1280, height: 720)
            let clamped = areaRect.intersection(CGRect(x: 0, y: 0, width: CGFloat(display.width), height: CGFloat(display.height)))
            let validRect = (clamped.width >= 64 && clamped.height >= 64)
                ? clamped
                : CGRect(x: 0, y: 0, width: CGFloat(display.width), height: CGFloat(display.height))

            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: exceptedWindows)
            let scale = SourceCatalogService.backingScale(for: display.displayID)
            let rawWidth = Int(validRect.width * scale)
            let rawHeight = Int(validRect.height * scale)
            let (w, h) = MediaGeometryUtils.cappedSize(width: rawWidth, height: rawHeight, maxHeight: settings.resolutionCap.maxHeight)
            let geometry = VideoOutputGeometry(width: w, height: h, frameRate: settings.customFrameRate)
            return CaptureTargetInfo(filter: filter, geometry: geometry, sourceRect: validRect)
        }
    }

    public func start(target: CaptureTargetInfo, settings: RecordingSettings, captureSystemAudioViaSCK: Bool = true) async throws {
        let config = makeStreamConfiguration(target: target, settings: settings, captureAudio: captureSystemAudioViaSCK)
        let scStream = SCStream(filter: target.filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if settings.captureSystemAudio && captureSystemAudioViaSCK {
            try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        MBSLog.capture.info("Starting SCStream (w=\(target.pixelWidth), h=\(target.pixelHeight), sckAudio=\(settings.captureSystemAudio && captureSystemAudioViaSCK))")
        MBSLog.trace("capture", "Starting SCStream source=\(settings.captureSourceType.rawValue) w=\(target.pixelWidth) h=\(target.pixelHeight) sckAudio=\(settings.captureSystemAudio && captureSystemAudioViaSCK)")
        try await scStream.startCapture()
        self.stream = scStream
    }

    /// Hot-reconfigures the live stream (e.g., to recover system audio after AirPods/output device switches).
    public func updateConfiguration(target: CaptureTargetInfo, settings: RecordingSettings, captureSystemAudioViaSCK: Bool = true) async throws {
        guard let stream else { return }
        let config = makeStreamConfiguration(target: target, settings: settings, captureAudio: captureSystemAudioViaSCK)
        try await stream.updateConfiguration(config)
    }

    public func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    private func makeStreamConfiguration(target: CaptureTargetInfo, settings: RecordingSettings, captureAudio: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = target.pixelWidth
        config.height = target.pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(max(15, settings.customFrameRate)))
        config.pixelFormat = target.geometry.pixelFormat
        config.queueDepth = 6
        config.showsCursor = settings.showCursor

        if let rect = target.sourceRect {
            config.sourceRect = rect
        }

        config.capturesAudio = settings.captureSystemAudio && captureAudio
        config.excludesCurrentProcessAudio = settings.excludeMBSFromCapture
        config.sampleRate = Int(MBSStandardAudioFormat.sampleRate)
        config.channelCount = Int(MBSStandardAudioFormat.channelCount)
        if #available(macOS 15.0, *) {
            config.captureMicrophone = false
        }
        return config
    }
}

extension ScreenCaptureEngine: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }

        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else {
                return
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let duration = CMSampleBufferGetDuration(sampleBuffer)
            let packet = VideoFramePacket(sampleBuffer: sampleBuffer, presentationTimeStamp: pts, duration: duration)
            onVideoFrame?(packet)

        case .audio:
            onSystemAudioSample?(sampleBuffer)

        case .microphone:
            break

        @unknown default:
            break
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        MBSLog.capture.error("SCStream stopped with error: \(error.localizedDescription, privacy: .public)")
        MBSLog.trace("capture", "SCStream stopped with error: \(error.localizedDescription)")
        onStreamStoppedWithError?(error)
    }
}
