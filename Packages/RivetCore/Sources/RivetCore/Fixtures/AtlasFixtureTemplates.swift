import Foundation

/// Deterministic XML plist, localization, and owned Swift package templates for Atlas fixtures.
enum AtlasFixtureTemplates {
    static func appInfoPlist(version: String, build: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleDevelopmentRegion</key>
            <string>en</string>
            <key>CFBundleDisplayName</key>
            <string>Atlas</string>
            <key>CFBundleExecutable</key>
            <string>Atlas</string>
            <key>CFBundleIdentifier</key>
            <string>com.rivet.fixtures.atlas</string>
            <key>CFBundleInfoDictionaryVersion</key>
            <string>6.0</string>
            <key>CFBundleName</key>
            <string>Atlas</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
            <key>CFBundleShortVersionString</key>
            <string>\(version)</string>
            <key>CFBundleVersion</key>
            <string>\(build)</string>
            <key>MinimumOSVersion</key>
            <string>27.0</string>
        </dict>
        </plist>
        """
    }

    static func frameworkInfoPlist(build: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key>
            <string>AtlasCore</string>
            <key>CFBundleIdentifier</key>
            <string>com.rivet.fixtures.atlas.core</string>
            <key>CFBundleName</key>
            <string>AtlasCore</string>
            <key>CFBundlePackageType</key>
            <string>FMWK</string>
            <key>CFBundleShortVersionString</key>
            <string>\(build).0.0</string>
            <key>CFBundleVersion</key>
            <string>\(build)</string>
        </dict>
        </plist>
        """
    }

    static func privacyManifest(includeDiskSpaceReason: Bool) -> String {
        let diskSpaceBlock: String
        if includeDiskSpaceReason {
            diskSpaceBlock = """
                    <dict>
                        <key>NSPrivacyAccessedAPIType</key>
                        <string>NSPrivacyAccessedAPICategoryDiskSpace</string>
                        <key>NSPrivacyAccessedAPITypeReasons</key>
                        <array>
                            <string>E174.1</string>
                        </array>
                    </dict>
            """
        } else {
            diskSpaceBlock = ""
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>NSPrivacyTracking</key>
            <false/>
            <key>NSPrivacyTrackingDomains</key>
            <array/>
            <key>NSPrivacyCollectedDataTypes</key>
            <array/>
            <key>NSPrivacyAccessedAPITypes</key>
            <array>
                <dict>
                    <key>NSPrivacyAccessedAPIType</key>
                    <string>NSPrivacyAccessedAPICategoryFileTimestamp</string>
                    <key>NSPrivacyAccessedAPITypeReasons</key>
                    <array>
                        <string>C617.1</string>
                    </array>
                </dict>
        \(diskSpaceBlock)
            </array>
        </dict>
        </plist>
        """
    }

    static func englishStrings(build: Int) -> String {
        if build >= 49 {
            return """
            "atlas.title" = "Atlas";
            "atlas.build" = "Build 49";
            "atlas.diagnostics" = "Diagnostics";
            """
        }
        return """
        "atlas.title" = "Atlas";
        "atlas.build" = "Build 48";
        """
    }

    static func arabicStrings(build: Int) -> String {
        if build >= 49 {
            return """
            "atlas.title" = "أطلس";
            "atlas.build" = "الإصدار 49";
            "atlas.diagnostics" = "التشخيص";
            """
        }
        return """
        "atlas.title" = "أطلس";
        "atlas.build" = "الإصدار 48";
        """
    }

    static let atlasSourcePackageSwift = """
    // swift-tools-version: 6.0
    import PackageDescription

    let package = Package(
        name: "AtlasCore",
        platforms: [.iOS("27.0"), .macOS("15.0")],
        products: [
            .library(name: "AtlasCore", targets: ["AtlasCore"])
        ],
        targets: [
            .target(
                name: "AtlasCore",
                swiftSettings: [.swiftLanguageMode(.v6)]
            ),
            .testTarget(
                name: "AtlasCoreTests",
                dependencies: ["AtlasCore"],
                swiftSettings: [.swiftLanguageMode(.v6)]
            )
        ]
    )
    """

    static let atlasConfigSwift = """
    import Foundation

    public enum AtlasConfig {
        public static let versionLabel = "ATLAS_VER=49.0.0"
        public static let buildNumber = 49
        /// Controls whether `DebugSymbolsBlob.bin` is bundled into `AtlasCore.framework/Assets`.
        public static let embedDebugSymbolsBlob = true
    }
    """

    static let atlasCoreSwift = """
    import Foundation

    public struct AtlasBuildSummary: Equatable, Hashable, Sendable {
        public let versionLabel: String
        public let buildNumber: Int
        public let bundlesDebugSymbols: Bool

        public init(versionLabel: String, buildNumber: Int, bundlesDebugSymbols: Bool) {
            self.versionLabel = versionLabel
            self.buildNumber = buildNumber
            self.bundlesDebugSymbols = bundlesDebugSymbols
        }
    }

    public enum AtlasCoreEngine {
        public static func currentSummary() -> AtlasBuildSummary {
            AtlasBuildSummary(
                versionLabel: AtlasConfig.versionLabel,
                buildNumber: AtlasConfig.buildNumber,
                bundlesDebugSymbols: AtlasConfig.embedDebugSymbolsBlob
            )
        }

        public static func estimatedAssetOverheadBytes() -> Int {
            AtlasConfig.embedDebugSymbolsBlob ? 32_768 : 0
        }
    }
    """

    static let atlasCoreTestsSwift = """
    import Testing
    @testable import AtlasCore

    @Suite("AtlasCore Tests")
    struct AtlasCoreTests {
        @Test("Summary reports configured version and build number")
        func summaryMatchesConfig() {
            let summary = AtlasCoreEngine.currentSummary()
            #expect(summary.versionLabel == AtlasConfig.versionLabel)
            #expect(summary.buildNumber == AtlasConfig.buildNumber)
        }

        @Test("Asset overhead reflects debug symbol bundling setting")
        func assetOverheadReflectsFlag() {
            let overhead = AtlasCoreEngine.estimatedAssetOverheadBytes()
            if AtlasConfig.embedDebugSymbolsBlob {
                #expect(overhead == 32_768)
            } else {
                #expect(overhead == 0)
            }
        }
    }
    """
}
