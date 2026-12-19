// swift-tools-version: 6.0
import PackageDescription
import Foundation

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vendorDir = "\(packageDir)/Vendor"

let package = Package(
    name: "S2T",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "S2T", targets: ["S2T"])
    ],
    targets: [
        .target(
            name: "CTinyASR",
            path: "Sources/CTinyASR",
            publicHeadersPath: "include"
        ),
        .target(
            name: "S2TCore",
            dependencies: ["CTinyASR"],
            path: "Sources/S2TCore",
            resources: [
                .copy("Resources/silero_vad.onnx"),
                .copy("Resources/tinypar.tpar"),
                .copy("Resources/install-silero.sh"),
                .copy("Resources/silero.py")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z"),
                .unsafeFlags(["-L\(vendorDir)", "-ltinyasr"]),
                .linkedFramework("Carbon"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "S2T",
            dependencies: ["S2TCore"],
            path: "Sources/S2TApp"
        ),
        .testTarget(
            name: "S2TTests",
            dependencies: ["S2TCore"],
            path: "Tests/S2TTests"
        )
    ]
)
