// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TonieTausch",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "TonieTausch",
            path: "Sources/TonieTausch",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AppKit"),
            ]
        )
    ]
)
