// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RivetCore",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0")
    ],
    products: [
        .library(
            name: "RivetCore",
            targets: ["RivetCore"]
        )
    ],
    targets: [
        .target(
            name: "RivetCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RivetCoreTests",
            dependencies: ["RivetCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
