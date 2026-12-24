import AppKit
import CoreGraphics
import Foundation

/// Generates crisp native vector icons for `ScrollAxis.app` and `ScrollAxis.prefPane` (depicting an ergonomic mouse
/// with both a main vertical wheel and a highlighted cyan thumb side-wheel) during `make build` via Command Line Tools.
let outputIconsetPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: outputIconsetPath)
try fm.createDirectory(atPath: outputIconsetPath, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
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
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }

    let pad = s * 0.08
    let bgRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let bgRadius = s * 0.22
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: bgRadius, cornerHeight: bgRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let cs = CGColorSpaceCreateDeviceRGB()
    let gradColors = [
        CGColor(red: 0.08, green: 0.14, blue: 0.26, alpha: 1.0),
        CGColor(red: 0.05, green: 0.32, blue: 0.54, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }
    ctx.restoreGState()

    // Mouse ergonomic body silhouette
    let bodyW = s * 0.38
    let bodyH = s * 0.56
    let bodyRect = CGRect(x: (s - bodyW) * 0.52, y: (s - bodyH) * 0.5, width: bodyW, height: bodyH)
    let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: bodyW * 0.48, cornerHeight: bodyW * 0.48, transform: nil)
    ctx.setFillColor(CGColor(red: 0.94, green: 0.97, blue: 1.0, alpha: 0.96))
    ctx.addPath(bodyPath)
    ctx.fillPath()

    // Main vertical scroll wheel (deep ocean blue pill)
    let vWheelW = s * 0.065
    let vWheelH = s * 0.14
    let vWheelRect = CGRect(
        x: bodyRect.midX - vWheelW * 0.5,
        y: bodyRect.maxY - vWheelH - s * 0.09,
        width: vWheelW,
        height: vWheelH
    )
    let vWheelPath = CGPath(roundedRect: vWheelRect, cornerWidth: vWheelW * 0.5, cornerHeight: vWheelW * 0.5, transform: nil)
    ctx.setFillColor(CGColor(red: 0.10, green: 0.44, blue: 0.88, alpha: 1.0))
    ctx.addPath(vWheelPath)
    ctx.fillPath()

    // Highlighted Thumb Side-Wheel on left ergonomic wing (electric cyan/mint accent)
    let hWheelW = s * 0.055
    let hWheelH = s * 0.16
    let hWheelRect = CGRect(
        x: bodyRect.minX - hWheelW * 0.62,
        y: bodyRect.midY - hWheelH * 0.35,
        width: hWheelW,
        height: hWheelH
    )
    let hWheelPath = CGPath(roundedRect: hWheelRect, cornerWidth: hWheelW * 0.5, cornerHeight: hWheelW * 0.5, transform: nil)
    ctx.setFillColor(CGColor(red: 0.06, green: 0.86, blue: 0.78, alpha: 1.0))
    ctx.addPath(hWheelPath)
    ctx.fillPath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    if let pngData = renderIcon(pixelSize: px) {
        let url = URL(fileURLWithPath: outputIconsetPath).appendingPathComponent(filename)
        try pngData.write(to: url)
    }
}
