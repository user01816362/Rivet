// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RivetWorkbench",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0")
    ],
    products: [
        .library(
            name: "RivetWorkbench",
            targets: ["RivetWorkbench"]
        )
    ],
    dependencies: [
        .package(path: "../RivetCore")
    ],
    targets: [
        .target(
            name: "RivetWorkbench",
            dependencies: [
                .product(name: "RivetCore", package: "RivetCore")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RivetWorkbenchTests",
            dependencies: [
                "RivetWorkbench",
                .product(name: "RivetCore", package: "RivetCore")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
