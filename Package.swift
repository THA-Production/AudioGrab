// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AudioGrab",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "AudioGrab",
            path: "Sources/AudioGrab"
        )
    ]
)
