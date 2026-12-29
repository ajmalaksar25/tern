// Draws the app icon: swift tools/Icon.swift <output.iconset>
import AppKit

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
let mint = 0x70EAD0, teal = 0x008878, ink = 0x102421

// Everything is laid out on a 1024 canvas, y up. The tile follows the macOS icon grid.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)

/// A superellipse corner, so the curvature eases into the straight edges.
func squircle(_ r: CGRect, radius: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    let k = radius * 1.28  // the eased corner starts a little before a circular one would
    let corners: [(CGPoint, CGFloat, CGFloat)] = [
        (CGPoint(x: r.maxX - k, y: r.maxY - k), 1, 1), (CGPoint(x: r.minX + k, y: r.maxY - k), -1, 1),
        (CGPoint(x: r.minX + k, y: r.minY + k), -1, -1), (CGPoint(x: r.maxX - k, y: r.minY + k), 1, -1),
    ]
    for (i, (c, sx, sy)) in corners.enumerated() {
        for step in 0...48 {
            var a = CGFloat(step) / 48 * .pi / 2
            if i % 2 == 1 { a = .pi / 2 - a }
            let p = CGPoint(x: c.x + sx * k * pow(cos(a), 0.7), y: c.y + sy * k * pow(sin(a), 0.7))
            path.elementCount == 0 ? path.move(to: p) : path.line(to: p)
        }
    }
    path.close()
    return path
}

func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func gradient(_ stops: [(Int, CGFloat)], from: CGPoint, to: CGPoint) {
    var locations = stops.map { $0.1 }
    NSGradient(colors: stops.map { rgb($0.0) }, atLocations: &locations, colorSpace: .sRGB)!
        .draw(from: from, to: to, options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
}

func clipped(_ path: NSBezierPath, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

/// Shadow offsets and blur ignore the transform, so they are scaled here.
func shadow(_ color: NSColor, dy: CGFloat, blur: CGFloat, scale: CGFloat) {
    let s = NSShadow()
    s.shadowColor = color
    s.shadowOffset = CGSize(width: 0, height: dy * scale)
    s.shadowBlurRadius = blur * scale
    s.set()
}

/// A soft bevel: the shadow of everything outside the shape, falling inward from one edge.
func innerEdge(_ path: NSBezierPath, _ color: NSColor, dy: CGFloat, blur: CGFloat, scale: CGFloat) {
    clipped(path) {
        let outside = NSBezierPath(rect: path.bounds.insetBy(dx: -200, dy: -200))
        outside.append(path)
        outside.windingRule = .evenOdd
        shadow(color, dy: dy, blur: blur, scale: scale)
        NSColor.black.setFill()
        outside.fill()
    }
}

func drawIcon(scale: CGFloat) {
    let plate = squircle(tile, radius: 186)
    NSGraphicsContext.saveGraphicsState()
    shadow(.black.withAlphaComponent(0.34), dy: -14, blur: 30, scale: scale)
    rgb(ink).setFill()
    plate.fill()
    NSGraphicsContext.restoreGraphicsState()

    clipped(plate) {
        gradient([(0x18352F, 0), (ink, 0.5), (0x091614, 1)], from: pt(300, 924), to: pt(700, 100))
        NSGradient(starting: rgb(teal, 0.34), ending: rgb(teal, 0))!
            .draw(fromCenter: pt(400, 700), radius: 0, toCenter: pt(400, 700), radius: 520, options: [])
    }
    innerEdge(plate, rgb(0xD6FFF4, 0.24), dy: -5, blur: 5, scale: scale)
    innerEdge(plate, .black.withAlphaComponent(0.5), dy: 6, blur: 9, scale: scale)

    guard let mark = NSImage(contentsOfFile: "docs/brand/mark.svg") else { fatalError("Missing mark") }
    let rect = CGRect(x: 188, y: 198, width: 640, height: 640)
    let layer = NSGraphicsContext.current!.cgContext
    layer.beginTransparencyLayer(auxiliaryInfo: nil)
    mark.draw(in: rect)
    rgb(mint).setFill()
    rect.fill(using: .sourceIn)
    layer.endTransparencyLayer()
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift tools/Icon.swift <output.iconset>\n".utf8))
    exit(64)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

for points in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = points * density
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!.retagging(with: .sRGB)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let scale = CGFloat(pixels) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
        drawIcon(scale: scale)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(density == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
