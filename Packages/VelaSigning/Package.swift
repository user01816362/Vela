// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VelaSigning",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(
            name: "VelaSigning",
            targets: ["VelaSigning"]
        ),
    ],
    dependencies: [
        .package(path: "../VelaCore"),
    ],
    targets: [
        .target(
            name: "VelaSigning",
            dependencies: [
                .product(name: "VelaCore", package: "VelaCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VelaSigningTests",
            dependencies: [
                "VelaSigning",
                .product(name: "VelaCore", package: "VelaCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
