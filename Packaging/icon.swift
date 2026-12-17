import AppKit

// Draws the app icon at every size macOS needs: a download arrow over a tray.
let out = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale, s = CGFloat(px) / 1024
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let t = NSAffineTransform(); t.scale(by: s); t.concat()
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
        NSGradient(starting: NSColor(srgbRed: 0.24, green: 0.36, blue: 0.86, alpha: 1), ending: NSColor(srgbRed: 0.11, green: 0.17, blue: 0.52, alpha: 1))!.draw(in: tile, angle: -90)
        NSColor.white.setStroke()
        let p = NSBezierPath()
        p.lineWidth = 72; p.lineCapStyle = .round; p.lineJoinStyle = .round
        p.move(to: NSPoint(x: 512, y: 740)); p.line(to: NSPoint(x: 512, y: 430))
        p.move(to: NSPoint(x: 376, y: 560)); p.line(to: NSPoint(x: 512, y: 424)); p.line(to: NSPoint(x: 648, y: 560))
        p.move(to: NSPoint(x: 300, y: 400)); p.line(to: NSPoint(x: 300, y: 290)); p.line(to: NSPoint(x: 724, y: 290)); p.line(to: NSPoint(x: 724, y: 400))
        p.stroke()
        try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}
