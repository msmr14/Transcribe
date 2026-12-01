// swift-tools-version: 6.0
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
