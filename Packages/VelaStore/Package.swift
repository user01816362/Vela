// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VelaStore",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(
            name: "VelaStore",
            targets: ["VelaStore"]
        ),
    ],
    dependencies: [
        .package(path: "../VelaCore"),
    ],
    targets: [
        .target(
            name: "VelaStore",
            dependencies: [
                .product(name: "VelaCore", package: "VelaCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VelaStoreTests",
            dependencies: [
                "VelaStore",
                .product(name: "VelaCore", package: "VelaCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
