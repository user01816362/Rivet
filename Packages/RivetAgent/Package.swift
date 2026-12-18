// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RivetAgent",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0")
    ],
    products: [
        .library(
            name: "RivetAgent",
            targets: ["RivetAgent"]
        )
    ],
    dependencies: [
        .package(path: "../RivetCore"),
        .package(path: "../RivetAnalysis"),
        .package(path: "../RivetWorkbench"),
        .package(path: "../RivetEnvironment"),
        .package(path: "../RivetChat")
    ],
    targets: [
        .target(
            name: "RivetAgent",
            dependencies: [
                .product(name: "RivetCore", package: "RivetCore"),
                .product(name: "RivetAnalysis", package: "RivetAnalysis"),
                .product(name: "RivetWorkbench", package: "RivetWorkbench"),
                .product(name: "RivetEnvironment", package: "RivetEnvironment"),
                .product(name: "RivetChat", package: "RivetChat")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RivetAgentTests",
            dependencies: [
                "RivetAgent",
                .product(name: "RivetCore", package: "RivetCore"),
                .product(name: "RivetAnalysis", package: "RivetAnalysis"),
                .product(name: "RivetWorkbench", package: "RivetWorkbench"),
                .product(name: "RivetEnvironment", package: "RivetEnvironment"),
                .product(name: "RivetChat", package: "RivetChat")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
