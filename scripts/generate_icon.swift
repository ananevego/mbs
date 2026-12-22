import Foundation
import AppKit

guard CommandLine.arguments.count > 1 else {
    fatalError("Usage: generate_icon.swift <AppIcon.appiconset dir>")
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func renderIcon(pixelSize: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(pixelSize)
    let inset = s * 0.08
    let bgRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = bgRect.width * 0.225

    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: cornerRadius, yRadius: cornerRadius)
    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
    )
    gradient?.draw(in: bgPath, angle: -90)

    NSColor.white.withAlphaComponent(0.14).setStroke()
    bgPath.lineWidth = max(1, s * 0.015)
    bgPath.stroke()

    // Outer subtle recording ring
    let ringDiameter = s * 0.56
    let ringRect = NSRect(
        x: (s - ringDiameter) / 2,
        y: (s - ringDiameter) / 2,
        width: ringDiameter,
        height: ringDiameter
    )
    let ringPath = NSBezierPath(ovalIn: ringRect)
    NSColor.white.withAlphaComponent(0.18).setStroke()
    ringPath.lineWidth = max(1.5, s * 0.045)
    ringPath.stroke()

    // Vivid Apple System Red record dot
    let dotDiameter = s * 0.34
    let dotRect = NSRect(
        x: (s - dotDiameter) / 2,
        y: (s - dotDiameter) / 2,
        width: dotDiameter,
        height: dotDiameter
    )
    let dotGradient = NSGradient(
        starting: NSColor(calibratedRed: 1.0, green: 0.29, blue: 0.25, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.86, green: 0.13, blue: 0.13, alpha: 1.0)
    )
    let dotPath = NSBezierPath(ovalIn: dotRect)
    dotGradient?.draw(in: dotPath, angle: -90)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(size: Int, scale: Int, filename: String)] = [
    (16, 1, "icon_16x16.png"),
    (16, 2, "icon_16x16@2x.png"),
    (32, 1, "icon_32x32.png"),
    (32, 2, "icon_32x32@2x.png"),
    (128, 1, "icon_128x128.png"),
    (128, 2, "icon_128x128@2x.png"),
    (256, 1, "icon_256x256.png"),
    (256, 2, "icon_256x256@2x.png"),
    (512, 1, "icon_512x512.png"),
    (512, 2, "icon_512x512@2x.png")
]

var imagesJSON: [[String: Any]] = []
for spec in specs {
    let px = spec.size * spec.scale
    if let data = renderIcon(pixelSize: px) {
        try data.write(to: outDir.appendingPathComponent(spec.filename))
    }
    imagesJSON.append([
        "idiom": "mac",
        "size": "\(spec.size)x\(spec.size)",
        "scale": "\(spec.scale)x",
        "filename": spec.filename
    ])
}

let contents: [String: Any] = [
    "images": imagesJSON,
    "info": ["author": "xcode", "version": 1]
]
let jsonData = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try jsonData.write(to: outDir.appendingPathComponent("Contents.json"))
print("Generated AppIcon PNGs at \(outDir.path)")
