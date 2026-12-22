import Foundation
@preconcurrency import ScreenCaptureKit
import AppKit

/// Discovers shareable displays and windows via ScreenCaptureKit.
public enum CaptureSourceCatalog {
    public struct DisplayInfo: Identifiable, Hashable, Sendable {
        public let id: UInt32
        public let name: String
        public let width: Int
        public let height: Int
        public let isPrimary: Bool

        public init(id: UInt32, name: String, width: Int, height: Int, isPrimary: Bool = false) {
            self.id = id
            self.name = name
            self.width = width
            self.height = height
            self.isPrimary = isPrimary
        }
    }

    public struct WindowInfo: Identifiable, Hashable, Sendable {
        public let id: UInt32
        public let title: String
        public let appName: String
        public let owningPID: pid_t?
        public let frame: CGRect

        public init(
            id: UInt32,
            title: String,
            appName: String,
            owningPID: pid_t? = nil,
            frame: CGRect = .zero
        ) {
            self.id = id
            self.title = title
            self.appName = appName
            self.owningPID = owningPID
            self.frame = frame
        }
    }

    public static func fetchDisplaysAndWindows() async throws -> (displays: [DisplayInfo], windows: [WindowInfo]) {
        try await SourceCatalogService.shared.fetchCatalog(excludeCurrentPID: true)
    }
}

public protocol SourceCatalogProviding: Sendable {
    func fetchShareableContent() async throws -> SCShareableContent
    func fetchDisplays() async throws -> [CaptureSourceCatalog.DisplayInfo]
    func fetchWindows(excludeCurrentPID: Bool) async throws -> [CaptureSourceCatalog.WindowInfo]
    func fetchCatalog(excludeCurrentPID: Bool) async throws -> (displays: [CaptureSourceCatalog.DisplayInfo], windows: [CaptureSourceCatalog.WindowInfo])
}

/// Discovers available displays and windows via ScreenCaptureKit with localized names and scale factors.
public final class SourceCatalogService: SourceCatalogProviding, @unchecked Sendable {
    public static let shared = SourceCatalogService()

    public init() {}

    public func fetchShareableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    public func fetchDisplays() async throws -> [CaptureSourceCatalog.DisplayInfo] {
        let content = try await fetchShareableContent()
        return Self.parseDisplays(from: content)
    }

    public func fetchWindows(excludeCurrentPID: Bool = true) async throws -> [CaptureSourceCatalog.WindowInfo] {
        let content = try await fetchShareableContent()
        let currentPID = excludeCurrentPID ? ProcessInfo.processInfo.processIdentifier : nil
        return Self.parseWindows(from: content, excludingPID: currentPID)
    }

    public func fetchCatalog(excludeCurrentPID: Bool = true) async throws -> (displays: [CaptureSourceCatalog.DisplayInfo], windows: [CaptureSourceCatalog.WindowInfo]) {
        let content = try await fetchShareableContent()
        let currentPID = excludeCurrentPID ? ProcessInfo.processInfo.processIdentifier : nil
        return (
            displays: Self.parseDisplays(from: content),
            windows: Self.parseWindows(from: content, excludingPID: currentPID)
        )
    }

    public static func parseDisplays(from content: SCShareableContent) -> [CaptureSourceCatalog.DisplayInfo] {
        content.displays.enumerated().map { idx, d in
            let screenName = displayName(for: d.displayID) ?? "Дисплей \(idx + 1)"
            let isMain = CGMainDisplayID() == d.displayID
            return CaptureSourceCatalog.DisplayInfo(id: d.displayID, name: screenName, width: d.width, height: d.height, isPrimary: isMain)
        }
    }

    public static func parseWindows(from content: SCShareableContent, excludingPID: pid_t? = nil) -> [CaptureSourceCatalog.WindowInfo] {
        content.windows.compactMap { w in
            guard w.isOnScreen,
                  w.frame.width > 120,
                  w.frame.height > 120 else { return nil }
            if let excludingPID, w.owningApplication?.processID == excludingPID {
                return nil
            }
            let appName = w.owningApplication?.applicationName ?? "Окно"
            let title = (w.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? appName
            return CaptureSourceCatalog.WindowInfo(
                id: w.windowID,
                title: title,
                appName: appName,
                owningPID: w.owningApplication?.processID,
                frame: w.frame
            )
        }
    }

    public static func displayName(for displayID: CGDirectDisplayID) -> String? {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return screen.localizedName
            }
        }
        return nil
    }

    public static func backingScale(for displayID: CGDirectDisplayID) -> CGFloat {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return screen.backingScaleFactor
            }
        }
        return NSScreen.main?.backingScaleFactor ?? 2.0
    }

    public static func backingScaleForWindow(_ frame: CGRect) -> CGFloat {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        for screen in NSScreen.screens where screen.frame.contains(center) {
            return screen.backingScaleFactor
        }
        return NSScreen.main?.backingScaleFactor ?? 2.0
    }
}
