import AppKit

// The app's tick gauge around a play triangle. Small sizes get fewer, thicker ticks.
let out = CommandLine.arguments[1]

func draw(_ s: CGFloat) {
    let rect = NSRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.098, dy: s * 0.098)
    let radius = s * 0.18
    let body = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    NSGradient(starting: NSColor(white: 0.17, alpha: 1), ending: NSColor(white: 0.03, alpha: 1))!.draw(in: body, angle: -90)

    // Light rim keeps the dark tile visible on a dark Dock.
    let rim = max(s * 0.006, 0.5)
    let edge = NSBezierPath(roundedRect: rect.insetBy(dx: rim / 2, dy: rim / 2), xRadius: radius - rim / 2, yRadius: radius - rim / 2)
    edge.lineWidth = rim
    NSColor(white: 1, alpha: 0.2).setStroke()
    edge.stroke()

    let (count, width, length): (Int, CGFloat, CGFloat) =
        s <= 16 ? (0, 0, 0) : s <= 32 ? (13, 0.042, 0.085) : s <= 64 ? (19, 0.03, 0.09) : (31, 0.02, 0.095)
    let c = s / 2, outer = s * 0.325
    // The gauge is open at the bottom, so nudge it down to look centred.
    let cy = count == 0 ? c : c - s * 0.025
    for i in 0..<count {
        let t = CGFloat(i) / CGFloat(count - 1)
        let a = (225 - 270 * t) * .pi / 180
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: c + cos(a) * (outer - s * length), y: cy + sin(a) * (outer - s * length)))
        tick.line(to: NSPoint(x: c + cos(a) * outer, y: cy + sin(a) * outer))
        tick.lineWidth = s * width
        tick.lineCapStyle = .round
        NSColor(white: t <= 0.7 ? 0.9 : 0.32, alpha: 1).setStroke()
        tick.stroke()
    }

    // Play triangle, centred on its centroid, corners rounded by the stroke.
    let r = s * (count == 0 ? 0.22 : 0.115)
    let play = NSBezierPath()
    play.move(to: NSPoint(x: c + r, y: cy))
    play.line(to: NSPoint(x: c - r / 2, y: cy + r * 0.866))
    play.line(to: NSPoint(x: c - r / 2, y: cy - r * 0.866))
    play.close()
    play.lineWidth = s * 0.035
    play.lineJoinStyle = .round
    NSColor.white.set()
    play.fill()
    play.stroke()
}

for (name, px) in [("16",16),("16@2x",32),("32",32),("32@2x",64),("128",128),("128@2x",256),("256",256),("256@2x",512),("512",512),("512@2x",1024)] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
