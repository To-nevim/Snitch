// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Snitch",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Snitch",
            path: "Sources/Snitch",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
