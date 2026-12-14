// Draws the app icon (Dock, Finder) from the menu bar gift icon and writes an
// .iconset folder; scripts/build-app.sh turns it into AppIcon.icns with iconutil.
// Usage: swift scripts/make-app-icon.swift <glyph.svg> <output.iconset> [style]
// Styles: green (default), blue, red-on-white.
import AppKit

struct Style {
    let top: NSColor
    let bottom: NSColor
    let glyph: NSColor
}

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
}

let styles: [String: Style] = [
    "green": Style(top: rgb(0.30, 0.80, 0.40), bottom: rgb(0.10, 0.55, 0.25), glyph: .white),
    "blue": Style(top: rgb(0.20, 0.56, 0.98), bottom: rgb(0.10, 0.30, 0.78), glyph: .white),
    "red-on-white": Style(top: rgb(1, 1, 1), bottom: rgb(0.92, 0.92, 0.93), glyph: rgb(0.85, 0.15, 0.15)),
]

let args = CommandLine.arguments
guard (3...4).contains(args.count), let glyph = NSImage(contentsOfFile: args[1]),
      let style = styles[args.count == 4 ? args[3] : "green"]
else {
    FileHandle.standardError.write(Data(
        "usage: make-app-icon.swift <glyph.svg> <output.iconset> [green|blue|red-on-white]\n".utf8
    ))
    exit(1)
}
let output = URL(fileURLWithPath: args[2])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

/// One icon at `pixels` × `pixels`: rounded square with a gradient, coloured glyph.
func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    let size = CGFloat(pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS icon grid: the shape takes ~80 % of the canvas.
    let inset = size * 0.1
    let shape = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let path = NSBezierPath(roundedRect: shape, xRadius: shape.width * 0.225, yRadius: shape.width * 0.225)
    NSGradient(starting: style.top, ending: style.bottom)!.draw(in: path, angle: -90)
    if style.top == rgb(1, 1, 1) {
        // Light background: a thin border so the shape stays visible on a light Dock.
        NSColor(white: 0, alpha: 0.12).setStroke()
        path.lineWidth = max(1, size / 256)
        path.stroke()
    }
    // Glyph: draw the template, then fill its alpha with the glyph colour.
    let glyphRect = shape.insetBy(dx: shape.width * 0.2, dy: shape.height * 0.2)
    let tinted = NSImage(size: glyphRect.size, flipped: false) { rect in
        glyph.draw(in: rect)
        style.glyph.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    tinted.draw(in: glyphRect)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try render(points).write(to: output.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(points * 2).write(to: output.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
