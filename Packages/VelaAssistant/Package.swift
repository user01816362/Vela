// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VelaAssistant",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(
            name: "VelaAssistant",
            targets: ["VelaAssistant"]
        ),
    ],
    dependencies: [
        .package(path: "../VelaCore"),
        .package(path: "../VelaSigning"),
    ],
    targets: [
        .target(
            name: "VelaAssistant",
            dependencies: [
                .product(name: "VelaCore", package: "VelaCore"),
                .product(name: "VelaSigning", package: "VelaSigning"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VelaAssistantTests",
            dependencies: [
                "VelaAssistant",
                .product(name: "VelaCore", package: "VelaCore"),
                .product(name: "VelaSigning", package: "VelaSigning"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
