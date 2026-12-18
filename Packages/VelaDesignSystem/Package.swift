// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VelaDesignSystem",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0"),
        .macOS("27.0")
    ],
    products: [
        .library(
            name: "VelaDesignSystem",
            targets: ["VelaDesignSystem"]
        )
    ],
    targets: [
        .target(
            name: "VelaDesignSystem",
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "VelaDesignSystemTests",
            dependencies: ["VelaDesignSystem"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
