// swift-tools-version: 6.2
import PackageDescription

// AsideCore is plain Swift with no Apple-only frameworks, so its tests also run on Linux.
// The app itself needs macOS (SwiftUI, Speech, Core Audio).
var targets: [Target] = [
    .target(
        name: "AsideCore",
        path: "Sources/AsideCore",
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
        name: "AsideCoreTests",
        dependencies: ["AsideCore"],
        path: "Tests/AsideCoreTests",
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
]

#if os(macOS)
targets.append(
    .executableTarget(
        name: "Aside",
        dependencies: ["AsideCore"],
        path: "Sources/Aside",
        swiftSettings: [.swiftLanguageMode(.v5)]
    )
)
#endif

let package = Package(
    name: "Aside",
    platforms: [.macOS(.v26)],
    targets: targets
)
