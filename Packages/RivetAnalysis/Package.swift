// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RivetAnalysis",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0")
    ],
    products: [
        .library(
            name: "RivetAnalysis",
            targets: ["RivetAnalysis"]
        )
    ],
    dependencies: [
        .package(path: "../RivetCore")
    ],
    targets: [
        .target(
            name: "RivetAnalysis",
            dependencies: [
                .product(name: "RivetCore", package: "RivetCore")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RivetAnalysisTests",
            dependencies: [
                "RivetAnalysis",
                .product(name: "RivetCore", package: "RivetCore")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
