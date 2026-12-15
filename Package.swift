// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UsageBar",
    platforms: [.macOS(.v14)],
    targets: [
        // Fetching and parsing: no UI, so it can be tested on its own.
        .target(name: "UsageCore"),
        // The menu bar app.
        .executableTarget(name: "UsageBar", dependencies: ["UsageCore"]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"]),
    ]
)
