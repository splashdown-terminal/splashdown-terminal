// Makes the Splashdown app icon (a capsule under its parachute, splashing down) from the artwork in
// Resources/icon-source.jpg, and writes Resources/Splashdown.icns, Resources/icon-1024.png and site/assets/icon.png.
// Usage: swift scripts/make-icon.swift [dev]
// With "dev" it writes only Resources/SplashdownDev.icns: the same icon with a wrench in the corner, for Splashdown Dev.
import AppKit

let dev = CommandLine.arguments.dropFirst().first == "dev"
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
guard let source = NSImage(contentsOf: root.appendingPathComponent("Resources/icon-source.jpg")),
      let art = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Resources/icon-source.jpg is missing or unreadable")
}

// The artwork sits on a dark, nearly flat background. Find the bright drawing in it, so the icon can be
// cropped to the drawing however the source image was framed.
func drawingBounds(_ image: CGImage) -> (box: CGRect, background: NSColor) {
    let w = image.width, h = image.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var minX = w, minY = h, maxX = 0, maxY = 0
    for y in 0..<h { for x in 0..<w {
        let i = (y * w + x) * 4
        if Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2]) > 200 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    } }
    // Background colour from a corner, which the drawing never reaches.
    let bg = NSColor(srgbRed: CGFloat(pixels[0]) / 255, green: CGFloat(pixels[1]) / 255, blue: CGFloat(pixels[2]) / 255, alpha: 1)
    // Row 0 of the bitmap context is the bottom of the image.
    return (CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1), bg)
}

let (box, background) = drawingBounds(art)

/// A wrench on an amber disc in the lower right corner, large enough to be told apart in the Dock.
func drawWrench(_ ctx: CGContext, _ s: CGFloat) {
    let centre = CGPoint(x: 760 * s, y: 264 * s), radius = 200 * s
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * s), blur: 22 * s, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.setFillColor(NSColor(srgbRed: 1, green: 0.70, blue: 0.16, alpha: 1).cgColor)
    ctx.fillEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
    ctx.restoreGState()

    // Upright round the origin, then turned: a handle, a round head and the opening cut out of it.
    ctx.saveGState()
    ctx.translateBy(x: centre.x, y: centre.y)
    ctx.rotate(by: -.pi / 4)
    ctx.scaleBy(x: s, y: s)
    let handle = CGPath(roundedRect: CGRect(x: -31, y: -146, width: 62, height: 230), cornerWidth: 31, cornerHeight: 31, transform: nil)
    let head = CGPath(ellipseIn: CGRect(x: -78, y: 0, width: 156, height: 156), transform: nil)
    let opening = CGPath(roundedRect: CGRect(x: -29, y: 76, width: 58, height: 120), cornerWidth: 14, cornerHeight: 14, transform: nil)
    ctx.addPath(handle.union(head).subtracting(opening))
    ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.11, blue: 0.16, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
}

func draw(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.interpolationQuality = .high
    let s = size / 1024
    // macOS icon grid: rounded square inset from the canvas.
    let rect = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let path = CGPath(roundedRect: rect, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(path)
    ctx.setFillColor(background.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // The drawing fills about four fifths of the square, centred.
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let target = 824 * 0.80 * s
    let scale = target / max(box.width, box.height)
    let artSize = CGSize(width: CGFloat(art.width) * scale, height: CGFloat(art.height) * scale)
    let origin = CGPoint(x: 512 * s - box.midX * scale, y: 512 * s - box.midY * scale)
    ctx.draw(art, in: CGRect(origin: origin, size: artSize))
    ctx.restoreGState()

    // Hairline edge.
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.setLineWidth(3 * s)
    ctx.strokePath()
    if dev { drawWrench(ctx, s) }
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

let iconset = root.appendingPathComponent("Resources/Splashdown.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (name, pixels) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                       ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try png(draw(size: CGFloat(pixels)), pixels: pixels).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
if !dev {
    try png(draw(size: 1024), pixels: 1024).write(to: root.appendingPathComponent("Resources/icon-1024.png"))
    try png(draw(size: 512), pixels: 512).write(to: root.appendingPathComponent("site/assets/icon.png"))
}
let icns = dev ? "Resources/SplashdownDev.icns" : "Resources/Splashdown.icns"
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent(icns).path]
try tool.run()
tool.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(icns)
