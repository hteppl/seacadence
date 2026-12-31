// Usage: swift packaging/icon.swift build/Seacadence.icns
import AppKit

func draw(_ pixels: Int, at target: URL) throws {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 1024

    NSColor.white.setFill()
    NSBezierPath(
        roundedRect: NSRect(x: 100 * scale, y: 100 * scale, width: 824 * scale, height: 824 * scale),
        xRadius: 185 * scale, yRadius: 185 * scale
    ).fill()

    // Keep the same five bars at both display scales. Leave room for the
    // highlights and shadows macOS applies to each bar in the Dock.
    let heights: [CGFloat] = [160, 376, 544, 312, 160]
    let step = (136 * scale).rounded()
    let thickness = (88 * scale).rounded()
    NSColor(srgbRed: 0, green: 122.0 / 255, blue: 1, alpha: 1).setFill()
    for (index, height) in heights.enumerated() {
        // Snap the edges to whole pixels, rounding outwards on either side.
        let offset = index - heights.count / 2
        let center = 512 * scale + CGFloat(offset) * step
        let width = offset == 0 ? (thickness / 2).rounded(.up) * 2 : thickness
        let x = (center - width / 2).rounded(offset < 0 ? .down : .up)
        let halfHeight = (height * scale / 2).rounded()
        let rect = NSRect(x: x, y: 512 * scale - halfHeight, width: width, height: 2 * halfHeight)
        NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
    }
    try bitmap.representation(using: .png, properties: [:])!.write(to: target)
}

let target = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = target.deletingPathExtension().appendingPathExtension("iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size, at: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2, at: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = try Process.run(
    URL(fileURLWithPath: "/usr/bin/iconutil"),
    arguments: ["-c", "icns", iconset.path, "-o", target.path]
)
tool.waitUntilExit()
exit(tool.terminationStatus)
