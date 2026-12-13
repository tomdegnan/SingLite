#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

func renderSquircleIcon(sourceImage: CGImage, size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let ctx = NSGraphicsContext.current?.cgContext else { return image }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Standard macOS Big Sur / Sonoma / Tahoe HIG icon grid (~9.7% padding so it aligns natively in the Dock)
    let inset = size * 0.097
    let iconRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = iconRect.width * 0.225
    let squirclePath = CGPath(
        roundedRect: iconRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    // Subtle macOS icon drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.018),
        blur: size * 0.032,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.34)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clipped artwork
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()
    ctx.draw(sourceImage, in: iconRect)
    ctx.restoreGState()

    // Delicate inner glass specular rim (matches macOS 26/27 icons)
    ctx.saveGState()
    let rimRect = iconRect.insetBy(dx: max(size * 0.004, 0.5), dy: max(size * 0.004, 0.5))
    let rimPath = CGPath(
        roundedRect: rimRect,
        cornerWidth: max(cornerRadius - size * 0.004, 1),
        cornerHeight: max(cornerRadius - size * 0.004, 1),
        transform: nil
    )
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(size * 0.008, 1.0))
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
guard args.count >= 3 else {
    fputs("Usage: generate_icon.swift <source_image_path> <output_iconset_dir>\n", stderr)
    exit(1)
}

let sourceURL = URL(fileURLWithPath: args[1])
guard let nsImg = NSImage(contentsOf: sourceURL),
      let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source image at \(sourceURL.path)\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: args[2], isDirectory: true)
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
    let img = renderSquircleIcon(sourceImage: cgImg, size: px)
    try savePNG(img, to: iconsetURL.appendingPathComponent(filename))
}
print("Generated macOS squircle iconset from \(sourceURL.lastPathComponent)")
