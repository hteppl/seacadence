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

    // At Finder's smallest size, leave enough space for each bar to read separately.
    let small = pixels <= 32
    let heights: [CGFloat] = small ? [128, 320, 512, 256, 128] : [106, 230, 406, 242, 512, 310, 372, 206, 106]
    let step: CGFloat = (small ? 128 : 70) * scale
    NSColor(srgbRed: 0, green: 122.0 / 255, blue: 1, alpha: 1).setFill()
    for (index, height) in heights.enumerated() {
        let center = 512 * scale + CGFloat(index - heights.count / 2) * step
        let width = pixels == 16 && index == 2 ? 2 : (small ? 64 : 46) * scale
        var x = center - width / 2
        if small { x = x.rounded(index < heights.count / 2 ? .down : .up) }
        let rect = NSRect(x: x, y: (512 - height / 2) * scale, width: width, height: height * scale)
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
