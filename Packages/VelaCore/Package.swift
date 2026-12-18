// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VelaCore",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(
            name: "VelaCore",
            targets: ["VelaCore"]
        ),
    ],
    targets: [
        .target(
            name: "VelaCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VelaCoreTests",
            dependencies: ["VelaCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
