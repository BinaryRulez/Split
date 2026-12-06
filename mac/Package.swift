// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Split",
    platforms: [.macOS(.v13)],
    targets: [
        // The menu bar app (SMAppService for the login item needs macOS 13).
        .executableTarget(
            name: "Split",
            path: "Sources/Split"
        ),
    ]
)
