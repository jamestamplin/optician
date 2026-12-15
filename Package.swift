// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Optician",
    platforms: [.macOS(.v14)],
    targets: [
        // Fetching and parsing: no UI, so it can be tested on its own.
        .target(name: "OpticianCore"),
        // The menu bar app.
        .executableTarget(name: "Optician", dependencies: ["OpticianCore"]),
        .testTarget(name: "OpticianCoreTests", dependencies: ["OpticianCore"]),
    ]
)
