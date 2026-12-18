// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VelaGuests",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(
            name: "VelaGuests",
            targets: ["VelaGuests"]
        ),
    ],
    dependencies: [
        .package(path: "../VelaCore"),
    ],
    targets: [
        .target(
            name: "VelaGuests",
            dependencies: [
                .product(name: "VelaCore", package: "VelaCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VelaGuestsTests",
            dependencies: [
                "VelaGuests",
                .product(name: "VelaCore", package: "VelaCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
