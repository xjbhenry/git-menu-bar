// Draws the GitMenuBar app icon and writes a macOS .iconset folder.
//
//   swiftc scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon build/AppIcon.iconset
//   iconutil -c icns build/AppIcon.iconset -o AppIcon.icns
//
// The glyph is drawn by hand (SF Symbols may not be used in app icons).
import AppKit

/// Everything is laid out on a 1024-point canvas and scaled to each output size.
func drawIcon(in context: CGContext) {
    let canvas: CGFloat = 1024

    // Standard macOS icon body: an 824pt rounded square centered on the canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Soft drop shadow under the body.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28,
                      color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.30))
    context.addPath(shape)
    context.setFillColor(CGColor(red: 0.30, green: 0.22, blue: 0.75, alpha: 1))
    context.fillPath()
    context.restoreGState()

    // Diagonal gradient: violet at the top-left to blue at the bottom-right.
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let colors = [
        CGColor(red: 0.62, green: 0.36, blue: 0.98, alpha: 1),
        CGColor(red: 0.36, green: 0.30, blue: 0.92, alpha: 1),
        CGColor(red: 0.16, green: 0.42, blue: 0.95, alpha: 1),
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: body.minX, y: body.maxY),
                               end: CGPoint(x: body.maxX, y: body.minY), options: [])

    // Gentle highlight across the top half for a little depth.
    let shine = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.22),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0),
    ] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(shine, start: CGPoint(x: canvas / 2, y: body.maxY),
                               end: CGPoint(x: canvas / 2, y: canvas / 2), options: [])
    context.restoreGState()

    // Pull-request glyph: a branch on the left, and a branch on the right whose line
    // curves over and points back into it.
    let stroke: CGFloat = 50
    let node: CGFloat = 62          // radius of each ring, measured to the middle of its stroke
    let left: CGFloat = 356, right: CGFloat = 668
    let top: CGFloat = 694, bottom: CGFloat = 330

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -6), blur: 14,
                      color: CGColor(red: 0.08, green: 0.05, blue: 0.35, alpha: 0.35))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.setLineWidth(stroke)
    context.setLineCap(.round)
    context.setLineJoin(.round)

    // Rings.
    for center in [CGPoint(x: left, y: top), CGPoint(x: left, y: bottom), CGPoint(x: right, y: bottom)] {
        context.strokeEllipse(in: CGRect(x: center.x - node, y: center.y - node, width: node * 2, height: node * 2))
    }

    // Left trunk between its two rings.
    context.move(to: CGPoint(x: left, y: top - node))
    context.addLine(to: CGPoint(x: left, y: bottom + node))
    context.strokePath()

    // Right branch: up from its ring, round the corner, and across toward the left ring.
    let arrowBase: CGFloat = 566
    context.move(to: CGPoint(x: right, y: bottom + node))
    context.addLine(to: CGPoint(x: right, y: top - 96))
    context.addQuadCurve(to: CGPoint(x: right - 96, y: top), control: CGPoint(x: right, y: top))
    context.addLine(to: CGPoint(x: arrowBase, y: top))
    context.strokePath()

    // Arrowhead (filled, with rounded corners from the stroke).
    context.setLineWidth(24)
    context.move(to: CGPoint(x: arrowBase - 92, y: top))
    context.addLine(to: CGPoint(x: arrowBase, y: top + 82))
    context.addLine(to: CGPoint(x: arrowBase, y: top - 82))
    context.closePath()
    context.drawPath(using: .fillStroke)

    context.endTransparencyLayer()
    context.restoreGState()
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    let context = graphics.cgContext
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon(in: context)
    return rep.representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write("usage: make-icon <output.iconset>\n".data(using: .utf8)!)
    exit(1)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

// The names and sizes `iconutil` expects.
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try render(pixels: points * scale).write(to: output.appendingPathComponent(name))
    }
}
print("Wrote \(output.path)")
