// swift-tools-version: 6.0
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let library = root.appendingPathComponent(".local/src/tinyasr/target/release/libtinyasr.a")

let package = Package(
    name: "Seacadence",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(name: "CTinyASR"),
        .executableTarget(
            name: "Seacadence",
            dependencies: ["CTinyASR"],
            linkerSettings: [.unsafeFlags([library.path])]
        ),
        .testTarget(name: "SeacadenceTests", dependencies: ["Seacadence"]),
    ]
)
