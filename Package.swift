// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Aside",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Aside",
            path: "Sources/Aside",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
