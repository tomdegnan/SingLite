#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

func renderIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let ctx = NSGraphicsContext.current?.cgContext else { return image }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let rect = CGRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let iconRect = rect.insetBy(dx: inset, dy: inset)
    let cornerRadius = iconRect.width * 0.225

    // 1. macOS squircle background with subtle shadow
    let bgPath = CGPath(roundedRect: iconRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(red: 0.11, green: 0.12, blue: 0.18, alpha: 1.0),
        CGColor(red: 0.06, green: 0.07, blue: 0.11, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
            end: CGPoint(x: iconRect.midX, y: iconRect.minY),
            options: []
        )
    }

    // Warm studio glow behind microphone
    let glowColors = [
        CGColor(red: 1.0, green: 0.48, blue: 0.18, alpha: 0.48),
        CGColor(red: 0.92, green: 0.26, blue: 0.42, alpha: 0.20),
        CGColor(red: 0.10, green: 0.10, blue: 0.16, alpha: 0.0)
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.48, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: iconRect.midX, y: iconRect.midY + iconRect.height * 0.04),
            startRadius: 0,
            endCenter: CGPoint(x: iconRect.midX, y: iconRect.midY + iconRect.height * 0.04),
            endRadius: iconRect.width * 0.56,
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle glass rim highlight
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(size * 0.012, 1.0))
    ctx.strokePath()
    ctx.restoreGState()

    let cx = iconRect.midX
    let cy = iconRect.midY

    // 2. Subtle soundwave arcs flanking the mic
    ctx.saveGState()
    ctx.setLineCap(.round)
    let waveLineW = max(size * 0.028, 1.0)
    for (radiusFactor, alpha): (CGFloat, CGFloat) in [(0.25, 0.55), (0.35, 0.28)] {
        let r = iconRect.width * radiusFactor
        let waveCenter = CGPoint(x: cx, y: cy + iconRect.height * 0.08)
        ctx.setStrokeColor(CGColor(red: 1.0, green: 0.72, blue: 0.45, alpha: alpha))
        ctx.setLineWidth(waveLineW)

        ctx.addArc(center: waveCenter, radius: r, startAngle: -.pi * 0.18, endAngle: .pi * 0.18, clockwise: false)
        ctx.strokePath()

        ctx.addArc(center: waveCenter, radius: r, startAngle: .pi * 0.82, endAngle: .pi * 1.18, clockwise: false)
        ctx.strokePath()
    }
    ctx.restoreGState()

    // 3. Studio condenser microphone capsule
    let micW = iconRect.width * 0.24
    let micH = iconRect.height * 0.39
    let micRect = CGRect(
        x: cx - micW / 2,
        y: cy - iconRect.height * 0.08,
        width: micW,
        height: micH
    )
    let micPath = CGPath(roundedRect: micRect, cornerWidth: micW / 2, cornerHeight: micW / 2, transform: nil)
    ctx.saveGState()
    ctx.addPath(micPath)
    ctx.clip()
    let micColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        CGColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 0.95)
    ] as CFArray
    if let micGrad = CGGradient(colorsSpace: colorSpace, colors: micColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            micGrad,
            start: CGPoint(x: cx, y: micRect.maxY),
            end: CGPoint(x: cx, y: micRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // 4. U-shaped cradle + stand stem + base
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.95))
    ctx.setLineCap(.round)
    let strokeW = max(size * 0.044, 1.2)
    ctx.setLineWidth(strokeW)

    let cradleRadius = micW * 0.78
    let cradleCenter = CGPoint(x: cx, y: micRect.minY + micW * 0.42)
    ctx.addArc(center: cradleCenter, radius: cradleRadius, startAngle: .pi, endAngle: 0, clockwise: false)
    ctx.strokePath()

    // Stem
    let stemTop = cradleCenter.y - cradleRadius
    let stemBottom = iconRect.minY + iconRect.height * 0.16
    ctx.move(to: CGPoint(x: cx, y: stemTop))
    ctx.addLine(to: CGPoint(x: cx, y: stemBottom))
    ctx.strokePath()

    // Base bar
    let baseHalfW = micW * 0.62
    ctx.move(to: CGPoint(x: cx - baseHalfW, y: stemBottom))
    ctx.addLine(to: CGPoint(x: cx + baseHalfW, y: stemBottom))
    ctx.strokePath()
    ctx.restoreGState()

    return image
}

func savePNG(_ image: NSImage, to url: URL) throws {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: -1)
    }
    try png.write(to: url)
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let specs: [(String, CGFloat)] = [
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
    let img = renderIcon(size: px)
    try savePNG(img, to: iconsetURL.appendingPathComponent(filename))
}
print("Generated iconset at \(iconsetURL.path)")
