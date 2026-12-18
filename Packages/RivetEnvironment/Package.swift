// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RivetEnvironment",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0")
    ],
    products: [
        .library(
            name: "RivetEnvironment",
            targets: ["RivetEnvironment"]
        )
    ],
    dependencies: [
        .package(path: "../RivetCore")
    ],
    targets: [
        .target(
            name: "RivetEnvironment",
            dependencies: ["RivetCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RivetEnvironmentTests",
            dependencies: ["RivetEnvironment", "RivetCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
