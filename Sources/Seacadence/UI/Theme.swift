import AppKit
import SwiftUI

/// Shared system colors from Searoom.
enum Theme {
    static let paper = color(0xffffff, 0x1e1e1f)
    static let ink = color(0x1d1d1f, 0xf5f5f7)
    static let soft = color(0x65656a, 0xa8a8ad)
    static let line = color(0xe3e3e6, 0x3a3a3d)
    static let track = color(0xe5e5ea, 0x3f3f43)
    static let blue = color(0x007aff, 0x0a84ff)
    static let link = color(0x0062cc, 0x64adff)
    static let button = color(0x0068d9, 0x0a6fdb)
    static let safe = color(0x1b7a37, 0x5fd07e)
    static let care = color(0x945200, 0xffb74d)

    private static func color(_ light: Int, _ dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                func part(_ shift: Int) -> Double { Double(value >> shift & 0xff) / 255 }
                return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
            }
        )
    }
}
