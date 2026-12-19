// Renders the app icon: a glassy squircle (same family as Panes and WhatsApp MCP) holding a chat
// cloud with a spark for the AI link. Drawn shapes in its own colours: it must never look like Telegram's own icon.
// Usage: swift Scripts/make-icon.swift <output folder>   (writes AppIcon.icns)
import AppKit

let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources"
let output = URL(fileURLWithPath: folder).appending(path: "AppIcon.icns")
let iconset = FileManager.default.temporaryDirectory.appending(path: "TelegramMCP-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

// Sky to deep blue: its own family colour, not Telegram's brand blue.
let indigo = NSColor(srgbRed: 0.16, green: 0.30, blue: 0.78, alpha: 1)
let violet = NSColor(srgbRed: 0.33, green: 0.72, blue: 0.96, alpha: 1)

/// A cloud with a speech tail at the bottom left: chats kept in the cloud, read by Claude.
func cloud(in frame: NSRect) -> NSBezierPath {
    let w = frame.width, h = frame.height
    let path = NSBezierPath(roundedRect: NSRect(x: frame.minX, y: frame.minY, width: w, height: h * 0.56), xRadius: h * 0.28, yRadius: h * 0.28)
    path.append(NSBezierPath(ovalIn: NSRect(x: frame.minX + w * 0.12, y: frame.minY + h * 0.18, width: w * 0.40, height: w * 0.40)))
    path.append(NSBezierPath(ovalIn: NSRect(x: frame.minX + w * 0.36, y: frame.minY + h * 0.22, width: w * 0.52, height: w * 0.52)))
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: frame.minX + w * 0.14, y: frame.minY + h * 0.04))
    tail.line(to: NSPoint(x: frame.minX + w * 0.06, y: frame.minY - h * 0.16))
    tail.line(to: NSPoint(x: frame.minX + w * 0.34, y: frame.minY + h * 0.02))
    tail.close()
    path.append(tail)
    path.windingRule = .nonZero
    return path
}

/// A four-point star centred on `center`.
func spark(center: NSPoint, radius: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    let inner = radius * 0.28
    for index in 0..<8 {
        let angle = CGFloat(index) * .pi / 4 + .pi / 2
        let r = index.isMultiple(of: 2) ? radius : inner
        let point = NSPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
        if index == 0 { path.move(to: point) } else { path.line(to: point) }
    }
    path.close()
    return path
}

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(pixels)
    // macOS icon grid: the shape sits inside a 824/1024 square.
    let body = NSRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let shape = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
    NSGradient(colors: [indigo, violet])!.draw(in: shape, angle: -60)
    // Glass sheen from the top.
    NSGradient(colors: [.white.withAlphaComponent(0.35), .white.withAlphaComponent(0)])!
        .draw(in: NSBezierPath(roundedRect: body.insetBy(dx: body.width * 0.02, dy: body.width * 0.02),
                               xRadius: body.width * 0.21, yRadius: body.width * 0.21), angle: -90)

    let w = body.width
    // A second, translucent cloud behind: the conversation.
    NSColor.white.withAlphaComponent(0.28).setFill()
    cloud(in: NSRect(x: body.minX + w * 0.30, y: body.minY + w * 0.40, width: w * 0.50, height: w * 0.34)).fill()
    // The cloud in front.
    let front = NSRect(x: body.minX + w * 0.15, y: body.minY + w * 0.24, width: w * 0.62, height: w * 0.42)
    NSColor.white.withAlphaComponent(0.96).setFill()
    cloud(in: front).fill()
    // Three dots: someone is writing.
    indigo.withAlphaComponent(0.6).setFill()
    for step in -1...1 {
        let r = w * 0.034
        let mid = NSPoint(x: front.midX + w * 0.01, y: front.minY + front.height * 0.30)
        NSBezierPath(ovalIn: NSRect(x: mid.x + CGFloat(step) * w * 0.12 - r, y: mid.y - r, width: r * 2, height: r * 2)).fill()
    }

    // The spark, top right, with a soft glow.
    let center = NSPoint(x: front.maxX - w * 0.02, y: front.maxY + w * 0.12)
    NSGraphicsContext.current?.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NSColor.white.withAlphaComponent(0.8)
    glow.shadowBlurRadius = w * 0.04
    glow.set()
    NSColor.white.setFill()
    spark(center: center, radius: w * 0.11).fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.85).setFill()
    spark(center: NSPoint(x: center.x - w * 0.15, y: center.y + w * 0.07), radius: w * 0.045).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: iconset.appending(path: "icon_\(size)x\(size).png"))
    try render(size * 2).write(to: iconset.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print("wrote \(output.path)")
exit(iconutil.terminationStatus)
