// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Grabby",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Grabby", targets: ["Grabby"])
    ],
    targets: [
        .executableTarget(
            name: "Grabby",
            path: "Sources/Grabby",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        )
    ]
)
