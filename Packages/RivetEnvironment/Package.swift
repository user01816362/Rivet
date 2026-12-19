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
        .package(path: "../RivetCore"),
        .package(path: "../RivetAnalysis"),
        .package(path: "../RivetWorkbench"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.28.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.10.0")
    ],
    targets: [
        .target(
            name: "RivetEnvironment",
            dependencies: [
                "RivetCore",
                "RivetAnalysis",
                "RivetWorkbench",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOTransportServices", package: "swift-nio-transport-services"),
                .product(name: "Crypto", package: "swift-crypto")
            ],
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
