// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RivetChat",
    defaultLocalization: "en",
    platforms: [
        .iOS("27.0"),
        .macOS("15.0")
    ],
    products: [
        .library(
            name: "RivetChat",
            targets: ["RivetChat"]
        )
    ],
    dependencies: [
        .package(path: "../RivetCore")
    ],
    targets: [
        .target(
            name: "RivetChat",
            dependencies: ["RivetCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RivetChatTests",
            dependencies: ["RivetChat", "RivetCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
