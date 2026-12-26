// swift-tools-version: 6.0
// Note: Release builds use ./build.sh (direct swiftc targeting macOS 27.2 Liquid Glass APIs).
import PackageDescription

let package = Package(
    name: "TranscribeApp",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(
            name: "TranscribeApp",
            targets: ["TranscribeApp"]
        )
    ],
    targets: [
        .executableTarget(
            name: "TranscribeApp",
            path: "Sources/TranscribeApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
