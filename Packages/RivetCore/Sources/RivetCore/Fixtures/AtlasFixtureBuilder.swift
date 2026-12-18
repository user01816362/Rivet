import Foundation

/// Summary of deterministic owned Atlas Build 48 & Build 49 artifacts generated on disk.
public struct AtlasFixtureBundle: Equatable, Hashable, Sendable {
    public let rootURL: URL
    public let build48IPAURL: URL
    public let build49IPAURL: URL
    public let sourceRootURL: URL
    public let build48SHA256: String
    public let build49SHA256: String
    public let build48CompressedBytes: UInt64
    public let build49CompressedBytes: UInt64
    public let build48ExpandedBytes: UInt64
    public let build49ExpandedBytes: UInt64

    public init(
        rootURL: URL,
        build48IPAURL: URL,
        build49IPAURL: URL,
        sourceRootURL: URL,
        build48SHA256: String,
        build49SHA256: String,
        build48CompressedBytes: UInt64,
        build49CompressedBytes: UInt64,
        build48ExpandedBytes: UInt64,
        build49ExpandedBytes: UInt64
    ) {
        self.rootURL = rootURL
        self.build48IPAURL = build48IPAURL
        self.build49IPAURL = build49IPAURL
        self.sourceRootURL = sourceRootURL
        self.build48SHA256 = build48SHA256
        self.build49SHA256 = build49SHA256
        self.build48CompressedBytes = build48CompressedBytes
        self.build49CompressedBytes = build49CompressedBytes
        self.build48ExpandedBytes = build48ExpandedBytes
        self.build49ExpandedBytes = build49ExpandedBytes
    }
}

/// Generates 100% deterministic, owned **Atlas Build 48** and **Atlas Build 49** `.ipa` archives
/// and matching `Source/` Swift package files for onboarding, acceptance flows, and unit tests.
public enum AtlasFixtureBuilder {
    /// Delegates to `MachOFixtureBuilder.buildTinyMachOBinary(...)` for cross-package convenience.
    public static func buildTinyMachOBinary(
        versionLabel: String = "ATLAS_VER=48.0.0",
        extraPayloadBytes: Int = 0,
        extraSymbols: [String] = [],
        linkedDylibs: [String] = [
            "/usr/lib/libSystem.B.dylib",
            "/System/Library/Frameworks/Foundation.framework/Foundation"
        ],
        uuidBytes: [UInt8]? = nil,
        fileType: UInt32 = 0x0000_0002
    ) -> Data {
        MachOFixtureBuilder.buildTinyMachOBinary(
            versionLabel: versionLabel,
            extraPayloadBytes: extraPayloadBytes,
            extraSymbols: extraSymbols,
            linkedDylibs: linkedDylibs,
            uuidBytes: uuidBytes,
            fileType: fileType
        )
    }

    /// Delegates to `MinimalZipBuilder.buildArchive(entries:)` for cross-package convenience.
    public static func buildMinimalZipArchive(
        entries: [(path: String, data: Data, compress: Bool)]
    ) throws -> Data {
        try MinimalZipBuilder.buildArchive(entries: entries)
    }

    /// Returns the deterministic archive entries for **Atlas Build 48** (baseline).
    /// Mixes stored (method 0) and raw-deflated (method 8) entries.
    public static func build48Entries() -> [(path: String, data: Data, compress: Bool)] {
        let appBinary = buildTinyMachOBinary(
            versionLabel: "ATLAS_VER=48.0.0",
            extraPayloadBytes: 0,
            extraSymbols: [],
            linkedDylibs: [
                "/usr/lib/libSystem.B.dylib",
                "/System/Library/Frameworks/Foundation.framework/Foundation",
                "@rpath/AtlasCore.framework/AtlasCore"
            ],
            uuidBytes: [
                0x41, 0x54, 0x4C, 0x48, 0x00, 0x48, 0x50, 0x00,
                0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x48
            ],
            fileType: 0x0000_0002 // MH_EXECUTE
        )

        let frameworkBinary = buildTinyMachOBinary(
            versionLabel: "ATLAS_VER=48.0.0",
            extraPayloadBytes: 256,
            extraSymbols: [
                "_$s9AtlasCore14ArchiveCatalogV10entryCountSivg"
            ],
            linkedDylibs: [
                "/usr/lib/libSystem.B.dylib",
                "/System/Library/Frameworks/Foundation.framework/Foundation"
            ],
            uuidBytes: [
                0x41, 0x43, 0x4F, 0x52, 0x00, 0x48, 0x50, 0x00,
                0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x48
            ],
            fileType: 0x0000_0006 // MH_DYLIB
        )

        return [
            ("Payload/Atlas.app/Atlas", appBinary, true),
            (
                "Payload/Atlas.app/Info.plist",
                Data(AtlasFixtureTemplates.appInfoPlist(version: "48.0.0", build: "48").utf8),
                false
            ),
            (
                "Payload/Atlas.app/PrivacyInfo.xcprivacy",
                Data(AtlasFixtureTemplates.privacyManifest(includeDiskSpaceReason: false).utf8),
                true
            ),
            (
                "Payload/Atlas.app/en.lproj/Localizable.strings",
                Data(AtlasFixtureTemplates.englishStrings(build: 48).utf8),
                false
            ),
            (
                "Payload/Atlas.app/ar.lproj/Localizable.strings",
                Data(AtlasFixtureTemplates.arabicStrings(build: 48).utf8),
                false
            ),
            ("Payload/Atlas.app/Frameworks/AtlasCore.framework/AtlasCore", frameworkBinary, true),
            (
                "Payload/Atlas.app/Frameworks/AtlasCore.framework/Info.plist",
                Data(AtlasFixtureTemplates.frameworkInfoPlist(build: "48").utf8),
                false
            )
        ]
    }

    /// Returns the deterministic archive entries for **Atlas Build 49** (candidate with measured
    /// library growth: extra symbols, extra dylib dependency, expanded binary payload, and
    /// `Frameworks/AtlasCore.framework/Assets/DebugSymbolsBlob.bin`).
    public static func build49Entries() -> [(path: String, data: Data, compress: Bool)] {
        let appBinary = buildTinyMachOBinary(
            versionLabel: "ATLAS_VER=49.0.0",
            extraPayloadBytes: 2_048,
            extraSymbols: [
                "_$s9AtlasCore18TelemetryCollectorC10flushBatchyyF",
                "-[AtlasDiagnosticsController exportSnapshot]"
            ],
            linkedDylibs: [
                "/usr/lib/libSystem.B.dylib",
                "/System/Library/Frameworks/Foundation.framework/Foundation",
                "@rpath/AtlasCore.framework/AtlasCore",
                "/System/Library/Frameworks/MetricKit.framework/MetricKit"
            ],
            uuidBytes: [
                0x41, 0x54, 0x4C, 0x49, 0x00, 0x49, 0x50, 0x00,
                0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x49
            ],
            fileType: 0x0000_0002 // MH_EXECUTE
        )

        let frameworkBinary = buildTinyMachOBinary(
            versionLabel: "ATLAS_VER=49.0.0",
            extraPayloadBytes: 8_192,
            extraSymbols: [
                "_$s9AtlasCore14ArchiveCatalogV10entryCountSivg",
                "_$s9AtlasCore16DebugSymbolIndexC4loadyyF",
                "_$s9AtlasCore16DebugSymbolIndexC6lookup4nameSSSgSS_tF",
                "_$s9AtlasCore20UnstrippedTableCacheC11materialize10Foundation4DataVyF"
            ],
            linkedDylibs: [
                "/usr/lib/libSystem.B.dylib",
                "/System/Library/Frameworks/Foundation.framework/Foundation",
                "/System/Library/Frameworks/OSLog.framework/OSLog"
            ],
            uuidBytes: [
                0x41, 0x43, 0x4F, 0x52, 0x00, 0x49, 0x50, 0x00,
                0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x49
            ],
            fileType: 0x0000_0006 // MH_DYLIB
        )

        var debugBlob = Data("ATLAS_DEBUG_SYMBOLS_BLOB_V49\n".utf8)
        debugBlob.append(MachOFixtureBuilder.deterministicBytes(count: 32_768, seed: 0xDE80_4900_0000_0049))

        return [
            ("Payload/Atlas.app/Atlas", appBinary, true),
            (
                "Payload/Atlas.app/Info.plist",
                Data(AtlasFixtureTemplates.appInfoPlist(version: "49.0.0", build: "49").utf8),
                false
            ),
            (
                "Payload/Atlas.app/PrivacyInfo.xcprivacy",
                Data(AtlasFixtureTemplates.privacyManifest(includeDiskSpaceReason: true).utf8),
                true
            ),
            (
                "Payload/Atlas.app/en.lproj/Localizable.strings",
                Data(AtlasFixtureTemplates.englishStrings(build: 49).utf8),
                false
            ),
            (
                "Payload/Atlas.app/ar.lproj/Localizable.strings",
                Data(AtlasFixtureTemplates.arabicStrings(build: 49).utf8),
                false
            ),
            ("Payload/Atlas.app/Frameworks/AtlasCore.framework/AtlasCore", frameworkBinary, true),
            (
                "Payload/Atlas.app/Frameworks/AtlasCore.framework/Info.plist",
                Data(AtlasFixtureTemplates.frameworkInfoPlist(build: "49").utf8),
                false
            ),
            ("Payload/Atlas.app/Frameworks/AtlasCore.framework/Assets/DebugSymbolsBlob.bin", debugBlob, true)
        ]
    }

    /// Writes `Atlas-48.ipa`, `Atlas-49.ipa`, and matching `Source/` Swift package files inside `directory`.
    public static func generate(in directory: URL) throws -> AtlasFixtureBundle {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let entries48 = build48Entries()
        let entries49 = build49Entries()

        let ipa48Data = try buildMinimalZipArchive(entries: entries48)
        let ipa49Data = try buildMinimalZipArchive(entries: entries49)

        let ipa48URL = directory.appendingPathComponent("Atlas-48.ipa", isDirectory: false)
        let ipa49URL = directory.appendingPathComponent("Atlas-49.ipa", isDirectory: false)
        try ipa48Data.write(to: ipa48URL, options: [.atomic])
        try ipa49Data.write(to: ipa49URL, options: [.atomic])

        let sourceRootURL = directory.appendingPathComponent("Source", isDirectory: true)
        try writeSourceTree(at: sourceRootURL)

        let expanded48 = entries48.reduce(UInt64(0)) { $0 + UInt64($1.data.count) }
        let expanded49 = entries49.reduce(UInt64(0)) { $0 + UInt64($1.data.count) }

        return AtlasFixtureBundle(
            rootURL: directory,
            build48IPAURL: ipa48URL,
            build49IPAURL: ipa49URL,
            sourceRootURL: sourceRootURL,
            build48SHA256: StreamingHasher.sha256Hex(of: ipa48Data),
            build49SHA256: StreamingHasher.sha256Hex(of: ipa49Data),
            build48CompressedBytes: UInt64(ipa48Data.count),
            build49CompressedBytes: UInt64(ipa49Data.count),
            build48ExpandedBytes: expanded48,
            build49ExpandedBytes: expanded49
        )
    }

    /// Writes the owned `AtlasCore` Swift package source files inside `sourceRoot`.
    public static func writeSourceTree(at sourceRoot: URL) throws {
        let files: [(relativePath: String, content: String)] = [
            ("Package.swift", AtlasFixtureTemplates.atlasSourcePackageSwift),
            ("Sources/AtlasCore/AtlasCore.swift", AtlasFixtureTemplates.atlasCoreSwift),
            ("Sources/AtlasCore/AtlasConfig.swift", AtlasFixtureTemplates.atlasConfigSwift),
            ("Tests/AtlasCoreTests/AtlasCoreTests.swift", AtlasFixtureTemplates.atlasCoreTestsSwift)
        ]

        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        for file in files {
            let destination = try SafePath.resolve(relativePath: file.relativePath, inside: sourceRoot)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(file.content.utf8).write(to: destination, options: [.atomic])
        }
    }
}
