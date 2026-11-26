// Renders the AudioGrab app icon into an .iconset folder from the master artwork.
// Usage: swift scripts/make_icon.swift <output.iconset> [master.png]
import AppKit

let args = CommandLine.arguments
let output = URL(fileURLWithPath: args.count > 1 ? args[1] : "AppIcon.iconset")
let masterPath = args.count > 2 ? args[2] : "Resources/AppIcon-master.png"
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

guard let master = NSImage(contentsOfFile: masterPath) else {
    FileHandle.standardError.write("Can't read \(masterPath)\n".data(using: .utf8)!)
    exit(1)
}

func render(pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = NSSize(width: pixels, height: pixels)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    let size = CGFloat(pixels)
    // macOS icon grid: the tile is ~80% of the canvas with a soft shadow around it.
    let tile = NSRect(x: size * 0.1, y: size * 0.1, width: size * 0.8, height: size * 0.8)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.01)
    shadow.shadowBlurRadius = size * 0.025
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    master.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

for variant in variants {
    guard let png = render(pixels: variant.pixels) else {
        FileHandle.standardError.write("Failed to render \(variant.name)\n".data(using: .utf8)!)
        exit(1)
    }
    try png.write(to: output.appendingPathComponent("\(variant.name).png"))
}
print("Wrote \(variants.count) images to \(output.path)")
