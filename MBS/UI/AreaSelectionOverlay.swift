import SwiftUI
import AppKit

/// Fullscreen transparent overlay allowing drag-to-select rectangular region with Esc exit, fine adjustment, and clickable confirm/cancel controls.
public final class AreaSelectionWindowController {
    public struct SelectionResult: Sendable {
        public let rect: CGRect
        public let displayID: UInt32
    }

    private var windows: [AreaOverlayWindow] = []
    private let completion: (SelectionResult?) -> Void
    private var finished = false

    public init(completion: @escaping (SelectionResult?) -> Void) {
        self.completion = completion
    }

    @MainActor
    public func show() {
        for screen in NSScreen.screens {
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let overlayView = AreaSelectionView(screenFrame: screen.frame) { [weak self] selectedRect in
                guard let self, !self.finished else { return }
                self.finished = true
                self.closeAll()
                if let rect = selectedRect {
                    let flippedY = screen.frame.height - rect.origin.y - rect.height
                    let scRect = CGRect(x: rect.origin.x, y: flippedY, width: rect.width, height: rect.height)
                    self.completion(SelectionResult(rect: scRect, displayID: displayID))
                } else {
                    self.completion(nil)
                }
            }

            let window = AreaOverlayWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.sharingType = .none
            window.contentView = overlayView
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(overlayView)
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor
    private func closeAll() {
        for win in windows {
            win.orderOut(nil)
        }
        windows.removeAll()
    }
}

private final class AreaOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class AreaSelectionView: NSView {
    private let screenFrame: NSRect
    private let onComplete: (CGRect?) -> Void

    private var dragStart: NSPoint?
    private var selectionRect: NSRect?
    private var hasCompletedDrag = false

    private let confirmButton = NSButton(title: "Готово", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Отмена", target: nil, action: nil)

    init(screenFrame: NSRect, onComplete: @escaping (CGRect?) -> Void) {
        self.screenFrame = screenFrame
        self.onComplete = onComplete
        super.init(frame: NSRect(origin: .zero, size: screenFrame.size))
        wantsLayer = true
        setupButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    private func setupButtons() {
        confirmButton.bezelStyle = .rounded
        confirmButton.keyEquivalent = "\r"
        confirmButton.target = self
        confirmButton.action = #selector(confirmTapped)
        confirmButton.isHidden = true
        addSubview(confirmButton)

        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.isHidden = true
        addSubview(cancelButton)
    }

    @objc private func confirmTapped() {
        guard let rect = selectionRect, rect.width >= 32, rect.height >= 32 else { return }
        onComplete(rect)
    }

    @objc private func cancelTapped() {
        onComplete(nil)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if hasCompletedDrag, let rect = selectionRect, rect.contains(pt), event.clickCount == 2 {
            onComplete(rect)
            return
        }
        dragStart = pt
        hasCompletedDrag = false
        confirmButton.isHidden = true
        cancelButton.isHidden = true
        selectionRect = NSRect(origin: pt, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        let x = min(start.x, current.x)
        let y = min(start.y, current.y)
        let w = abs(current.x - start.x)
        let h = abs(current.y - start.y)
        selectionRect = NSRect(x: x, y: y, width: w, height: h).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let rect = selectionRect, rect.width >= 32, rect.height >= 32 else {
            selectionRect = nil
            dragStart = nil
            hasCompletedDrag = false
            confirmButton.isHidden = true
            cancelButton.isHidden = true
            needsDisplay = true
            return
        }
        hasCompletedDrag = true
        positionActionButtons(near: rect)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onComplete(nil)
            return
        }
        if event.keyCode == 36, let rect = selectionRect, rect.width >= 32, rect.height >= 32 { // Return
            onComplete(rect)
            return
        }
        if var rect = selectionRect {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            switch event.keyCode {
            case 123: rect.origin.x = max(0, rect.origin.x - step)
            case 124: rect.origin.x = min(bounds.width - rect.width, rect.origin.x + step)
            case 125: rect.origin.y = max(0, rect.origin.y - step)
            case 126: rect.origin.y = min(bounds.height - rect.height, rect.origin.y + step)
            default:
                super.keyDown(with: event)
                return
            }
            selectionRect = rect
            if hasCompletedDrag {
                positionActionButtons(near: rect)
            }
            needsDisplay = true
            return
        }
        super.keyDown(with: event)
    }

    private func positionActionButtons(near rect: NSRect) {
        let btnW: CGFloat = 88
        let btnH: CGFloat = 28
        let gap: CGFloat = 8
        let totalW = btnW * 2 + gap
        let x = min(max(12, rect.midX - totalW / 2), bounds.maxX - totalW - 12)
        let y: CGFloat = (rect.minY >= btnH + 20)
            ? (rect.minY - btnH - 10)
            : min(bounds.maxY - btnH - 12, rect.maxY + 10)

        cancelButton.frame = NSRect(x: x, y: y, width: btnW, height: btnH)
        confirmButton.frame = NSRect(x: x + btnW + gap, y: y, width: btnW, height: btnH)
        cancelButton.isHidden = false
        confirmButton.isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        let path = NSBezierPath(rect: bounds)
        if let rect = selectionRect, rect.width > 1, rect.height > 1 {
            path.append(NSBezierPath(rect: rect))
            path.windingRule = .evenOdd
        }
        path.fill()

        if let rect = selectionRect, rect.width > 1, rect.height > 1 {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: rect)
            border.lineWidth = 1.5
            border.stroke()

            let label = hasCompletedDrag
                ? "\(Int(rect.width)) × \(Int(rect.height)) · Enter или двойной клик"
                : "\(Int(rect.width)) × \(Int(rect.height))"
            drawBadge(text: label, near: NSPoint(x: rect.minX, y: rect.maxY + 8))
        } else {
            let hint = "Перетащите область мышью · Esc — отмена"
            drawBadge(text: hint, centeredIn: bounds)
        }
    }

    private func drawBadge(text: String, near point: NSPoint? = nil, centeredIn rect: NSRect? = nil) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let textSize = str.size()
        let pillSize = NSSize(width: textSize.width + 20, height: textSize.height + 10)

        let origin: NSPoint
        if let pt = point {
            let clampedX = min(max(8, pt.x), bounds.maxX - pillSize.width - 8)
            let clampedY = min(max(8, pt.y), bounds.maxY - pillSize.height - 8)
            origin = NSPoint(x: clampedX, y: clampedY)
        } else if let r = rect {
            origin = NSPoint(x: r.midX - pillSize.width / 2, y: r.midY - pillSize.height / 2)
        } else {
            origin = .zero
        }

        let pillRect = NSRect(origin: origin, size: pillSize)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: pillSize.height / 2, yRadius: pillSize.height / 2).fill()
        str.draw(at: NSPoint(x: pillRect.minX + 10, y: pillRect.minY + 5))
    }
}
