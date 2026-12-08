// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AudioRouter",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "AudioRouter", targets: ["AudioRouter"])
    ],
    targets: [
        .target(
            name: "AudioRouterCore",
            path: "Sources/AudioRouter",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "AudioRouter",
            dependencies: ["AudioRouterCore"],
            path: "Sources/AudioRouterMain",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
