// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RivetDesignSystem",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0")
    ],
    products: [
        .library(
            name: "RivetDesignSystem",
            targets: ["RivetDesignSystem"]
        )
    ],
    dependencies: [
        .package(path: "../RivetCore"),
        .package(path: "../RivetChat")
    ],
    targets: [
        .target(
            name: "RivetDesignSystem",
            dependencies: [
                .product(name: "RivetCore", package: "RivetCore"),
                .product(name: "RivetChat", package: "RivetChat")
            ],
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
