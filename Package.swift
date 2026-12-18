// swift-tools-version: 6.2
// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi

import PackageDescription

let package = Package(
    name: "spfk-loudness",
    defaultLocalization: "en",
    platforms: [.macOS(.v13), .iOS(.v16),],
    products: [
        .library(
            name: "SPFKLoudness",
            targets: ["SPFKLoudness"]
        ),
        // Times the meter on decoded audio -- see Sources/LoudnessBench. Build in release.
        .executable(name: "spfk-loudness-bench", targets: ["LoudnessBench"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ryanfrancesconi/spfk-base", from: "1.7.0"),
        .package(url: "https://github.com/ryanfrancesconi/spfk-audio-base", from: "1.6.1"),
        .package(url: "https://github.com/ryanfrancesconi/spfk-testing", from: "1.1.0"),
        .package(url: "https://github.com/apple/swift-numerics", from: "1.1.1"),
    ],
    targets: [
        .target(
            name: "SPFKLoudness",
            dependencies: [
                .product(name: "SPFKBase", package: "spfk-base"),
                .product(name: "SPFKAudioBase", package: "spfk-audio-base"),
            ]
        ),
        .executableTarget(
            name: "LoudnessBench",
            dependencies: [
                "SPFKLoudness",
                .product(name: "SPFKBase", package: "spfk-base"),
                .product(name: "SPFKAudioBase", package: "spfk-audio-base"),
                .product(name: "SPFKBench", package: "spfk-testing"),
            ]
        ),
        .testTarget(
            name: "SPFKLoudnessTests",
            dependencies: [
                .targetItem(name: "SPFKLoudness", condition: nil),
                .product(name: "SPFKTesting", package: "spfk-testing"),
                .product(name: "SPFKBaseTesting", package: "spfk-base"),
                .product(name: "Numerics", package: "swift-numerics"),
            ]
        ),
    ]
)
