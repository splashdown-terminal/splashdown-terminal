// Draws the Splashdown app icon (a rainbow bridge over a terminal prompt) and writes Resources/Splashdown.icns.
// Usage: swift scripts/make-icon.swift
import AppKit

func draw(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024
    // macOS icon grid: rounded square inset from the canvas.
    let rect = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let path = CGPath(roundedRect: rect, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(path)
    ctx.setFillColor(NSColor(srgbRed: 0.04, green: 0.05, blue: 0.08, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    let background = CGGradient(colorsSpace: space, colors: [
        NSColor(srgbRed: 0.09, green: 0.11, blue: 0.19, alpha: 1).cgColor,
        NSColor(srgbRed: 0.03, green: 0.04, blue: 0.07, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 512 * s, y: 924 * s), end: CGPoint(x: 512 * s, y: 100 * s), options: [])

    // The bridge: concentric arcs in the aurora colours.
    let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.37, 0.88, 0.78), (0.44, 0.69, 1.0), (0.70, 0.55, 1.0), (1.0, 0.56, 0.72)]
    let center = CGPoint(x: 512 * s, y: 372 * s)
    for (index, c) in colors.enumerated() {
        let radius = (330 - CGFloat(index) * 62) * s
        ctx.setStrokeColor(NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1).cgColor)
        ctx.setLineWidth(40 * s)
        ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: .pi, endAngle: 0, clockwise: true)
        ctx.strokePath()
    }
    // A soft glow under the arcs.
    let glow = CGGradient(colorsSpace: space, colors: [
        NSColor(srgbRed: 0.44, green: 0.69, blue: 1.0, alpha: 0.28).cgColor,
        NSColor(srgbRed: 0.44, green: 0.69, blue: 1.0, alpha: 0).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 420 * s, options: [])

    // Prompt chevron and cursor: this is a terminal.
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    ctx.setLineWidth(38 * s)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: 372 * s, y: 300 * s))
    ctx.addLine(to: CGPoint(x: 452 * s, y: 236 * s))
    ctx.addLine(to: CGPoint(x: 372 * s, y: 172 * s))
    ctx.strokePath()
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    ctx.fill(CGRect(x: 508 * s, y: 160 * s, width: 150 * s, height: 34 * s))
    ctx.restoreGState()

    // Hairline edge.
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.setLineWidth(3 * s)
    ctx.strokePath()
    image.unlockFocus()
    return image
}

func png(_ image: NSImage, pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("Resources/Splashdown.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (name, pixels) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                       ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try png(draw(size: CGFloat(pixels)), pixels: pixels).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
try png(draw(size: 1024), pixels: 1024).write(to: root.appendingPathComponent("Resources/icon-1024.png"))
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/Splashdown.icns").path]
try tool.run()
tool.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print("Resources/Splashdown.icns")
