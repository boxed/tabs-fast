// Draws the app icon: a guitar pick over a strip of tab staff, on a macOS-style rounded square.
// Usage: swift icon/make_icon.swift OUT_DIR  (writes OUT_DIR/icon_<size>.png for the sizes iconutil needs)
import Cocoa

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)

    // Background: the 824pt rounded square of Apple's icon grid, with a soft drop shadow.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    NSColor.black.setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.18, blue: 0.24, alpha: 1),
               ending: NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 1))!.draw(in: tilePath, angle: -90)

    // Six tab-staff strings, thicker toward the bass like real strings.
    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()
    for i in 0..<6 {
        let y = 330 + CGFloat(i) * 72
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 100, y: y))
        line.line(to: NSPoint(x: 924, y: y))
        line.lineWidth = 12 - CGFloat(i) * 1.6
        NSColor(srgbRed: 0.78, green: 0.80, blue: 0.86, alpha: 0.55).setStroke()
        line.stroke()
    }
    // A few fret numbers on the staff, as in a tab.
    let font = NSFont.monospacedSystemFont(ofSize: 62, weight: .bold)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(srgbRed: 0.93, green: 0.94, blue: 0.97, alpha: 0.9)]
    for (x, string, fret) in [(180.0, 4, "5"), (180.0, 2, "7"), (845.0, 5, "0"), (845.0, 1, "3")] {
        let text = NSAttributedString(string: fret, attributes: attrs)
        let sz = text.size()
        let center = NSPoint(x: x, y: 330 + CGFloat(string) * 72)
        let bg = NSRect(x: center.x - sz.width / 2 - 8, y: center.y - 34, width: sz.width + 16, height: 68)
        // Break the string behind the number with the background color at that height.
        let t = (924 - center.y) / 824
        NSColor(srgbRed: 0.16 - 0.10 * t, green: 0.18 - 0.11 * t, blue: 0.24 - 0.14 * t, alpha: 1).setFill()
        bg.fill()
        text.draw(at: NSPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2))
    }
    NSGraphicsContext.restoreGraphicsState()

    // The pick: same outline as the menu bar icon, scaled up, with a drop shadow and a warm gradient.
    let pick = NSBezierPath()
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 512 + (x - 9) * 33, y: 238 + (y - 1.5) * 33) }
    pick.move(to: p(9, 1.5))
    pick.curve(to: p(1.5, 13), controlPoint1: p(6, 4), controlPoint2: p(1.5, 8.5))
    pick.curve(to: p(9, 17), controlPoint1: p(1.5, 16), controlPoint2: p(5, 17))
    pick.curve(to: p(16.5, 13), controlPoint1: p(13, 17), controlPoint2: p(16.5, 16))
    pick.curve(to: p(9, 1.5), controlPoint1: p(16.5, 8.5), controlPoint2: p(12, 4))
    pick.close()
    NSGraphicsContext.saveGraphicsState()
    let pickShadow = NSShadow()
    pickShadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
    pickShadow.shadowBlurRadius = 30
    pickShadow.shadowOffset = NSSize(width: 0, height: -14)
    pickShadow.set()
    NSColor.black.setFill()
    pick.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(srgbRed: 1.00, green: 0.62, blue: 0.20, alpha: 1),
               ending: NSColor(srgbRed: 0.88, green: 0.22, blue: 0.16, alpha: 1))!.draw(in: pick, angle: -70)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for size in [16, 32, 64, 128, 256, 512, 1024] {
    let png = drawIcon(size: CGFloat(size)).representation(using: .png, properties: [:])!
    try png.write(to: out.appendingPathComponent("icon_\(size).png"))
}
