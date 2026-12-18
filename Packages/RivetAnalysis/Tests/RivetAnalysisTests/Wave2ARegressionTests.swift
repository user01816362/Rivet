import Foundation
import RivetCore
import Testing
@testable import RivetAnalysis

@Suite("Wave 2A Regression, Archive, Provisioning & Smart Dump Tests")
struct Wave2ARegressionTests {
    @Test("Duplicate ZIP entry paths compare cleanly without crashing BuildComparisonEngine")
    func duplicateZipEntriesDoNotCrashComparison() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bin = AtlasFixtureBuilder.buildTinyMachOBinary(versionLabel: "DUP=1")
        let baseZip = try MinimalZipBuilder.buildArchive(entries: [
            (path: "Payload/Dup.app/Dup", data: bin, compress: false),
            (path: "Payload/Dup.app/Asset.txt", data: Data("v1-first".utf8), compress: false),
            (path: "Payload/Dup.app/Asset.txt", data: Data("v1-second".utf8), compress: false)
        ])
        let candZip = try MinimalZipBuilder.buildArchive(entries: [
            (path: "Payload/Dup.app/Dup", data: bin, compress: false),
            (path: "Payload/Dup.app/Asset.txt", data: Data("v2-first".utf8), compress: false),
            (path: "Payload/Dup.app/Asset.txt", data: Data("v2-second-longer".utf8), compress: false)
        ])

        let baseURL = tempDir.appendingPathComponent("base.ipa")
        let candURL = tempDir.appendingPathComponent("cand.ipa")
        try baseZip.write(to: baseURL)
        try candZip.write(to: candURL)

        let baseInv = try ArtifactInventoryEngine.analyze(url: baseURL)
        let candInv = try ArtifactInventoryEngine.analyze(url: candURL)
        #expect(baseInv.warnings.contains { $0.code == "zip.duplicate-entry" })

        let comparison = BuildComparisonEngine.compare(baseline: baseInv, candidate: candInv)
        #expect(comparison.matchedBinaryPairs == 1)
        #expect(comparison.resourceDeltas.contains { $0.relativePath == "Payload/Dup.app/Asset.txt" })
    }

    @Test("Crafted UInt64.max __swift5_types and __objc_classlist sections never overflow")
    func craftedUInt64MaxSectionsDoNotOverflow() throws {
        var bin = Data()
        // mach_header_64 (32 bytes): 1 LC_SEGMENT_64 with 2 sections = 72 + 160 = 232 bytes
        appendUInt32LE(0xFEED_FACF, to: &bin)
        appendUInt32LE(0x0100_000C, to: &bin) // CPU_TYPE_ARM64
        appendUInt32LE(0, to: &bin)
        appendUInt32LE(2, to: &bin)           // MH_EXECUTE
        appendUInt32LE(1, to: &bin)           // ncmds
        appendUInt32LE(232, to: &bin)         // sizeofcmds
        appendUInt32LE(0x0020_0085, to: &bin) // MH_PIE | MH_TWOLEVEL
        appendUInt32LE(0, to: &bin)

        // LC_SEGMENT_64 (__TEXT, 2 sections)
        appendUInt32LE(0x0000_0019, to: &bin)
        appendUInt32LE(232, to: &bin)
        appendFixed16("__TEXT", to: &bin)
        appendUInt64LE(0x1_0000_0000, to: &bin)
        appendUInt64LE(4096, to: &bin)
        appendUInt64LE(0, to: &bin)
        appendUInt64LE(512, to: &bin)
        appendUInt32LE(5, to: &bin)
        appendUInt32LE(5, to: &bin)
        appendUInt32LE(2, to: &bin)
        appendUInt32LE(0, to: &bin)

        // Section 1: __swift5_types with size = UInt64.max
        appendSection64(name: "__swift5_types", seg: "__TEXT", addr: 0x1_0000_0100, size: UInt64.max, offset: 0, to: &bin)
        // Section 2: __objc_classlist with size = UInt64.max
        appendSection64(name: "__objc_classlist", seg: "__TEXT", addr: 0x1_0000_0200, size: UInt64.max, offset: 0, to: &bin)
        bin.append(Data(count: 512 - bin.count))

        let report = try MachOBinaryParser.parse(data: bin, relativePath: "CraftedMax")
        let slice = try #require(report.slices.first)
        #expect(slice.metadataSummary.swiftTypeDescriptorCount <= Int(slice.sliceSize / 4))
        #expect(slice.metadataSummary.objcClassCount <= Int(slice.sliceSize / 8))
        #expect(slice.hardening?.isPIE == true)
        #expect(slice.hardening?.isTwoLevelNamespace == true)
    }

    @Test("Oversized JSONL line skips cleanly without corrupt tail emission and FTS5 caps tokens at 24")
    func oversizedJSONLSkipsCleanlyAndFTS5SanitizesStackTraces() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. FTS5QuerySanitizer deduplicates and caps long pasted stack traces at 24 unique tokens
        let repeatedStack = (0..<60).map { "Frame\($0 % 30) DuplicateTok" }.joined(separator: " ")
        let tokens = FTS5QuerySanitizer.extractTokens(from: repeatedStack)
        #expect(tokens.count == 24)
        #expect(Set(tokens.map { $0.lowercased() }).count == 24)

        // 2. Oversized (> 512 KiB) JSONL line between two valid records
        let coord = EvidenceCoordinate(artifactDigest: "dig", relativePath: "Atlas", architecture: "arm64")
        let recBefore = EvidenceRecord(id: "before", scope: .symbol, title: "_before_fn\0nul", body: "alpha", coordinate: coord)
        let recAfter = EvidenceRecord(id: "after", scope: .symbol, title: "_after_fn", body: "omega", coordinate: coord)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var rawJSONL = try encoder.encode(recBefore)
        rawJSONL.append(0x0A)
        let hugeLine = "{\"id\":\"oversized\",\"pad\":\"" + String(repeating: "Z", count: 600_000) + "\"}"
        rawJSONL.append(Data(hugeLine.utf8))
        rawJSONL.append(0x0A)
        rawJSONL.append(try encoder.encode(recAfter))
        rawJSONL.append(0x0A)

        let indexDir = tempDir.appendingPathComponent("SearchIdx", isDirectory: true)
        try FileManager.default.createDirectory(at: indexDir, withIntermediateDirectories: true)
        let index = EvidenceSearchIndex(directoryURL: indexDir)
        try rawJSONL.write(to: index.jsonlURL)

        var emittedLines: [Data] = []
        try EvidenceJSONLStore.streamLines(from: index.jsonlURL) { line in
            emittedLines.append(line)
        }
        #expect(emittedLines.count == 2)

        try index.rebuildFromJSONL()
        let afterHit = try index.search(EvidenceSearchQuery(text: "_after_fn"))
        #expect(!afterHit.usedJSONLFallback)
        #expect(afterHit.totalMatches == 1)
        #expect(afterHit.records.first?.id == "after")

        let beforeHit = try index.search(EvidenceSearchQuery(text: "alpha"))
        #expect(beforeHit.totalMatches == 1)
        #expect(beforeHit.records.first?.id == "before")

        let excluded = try index.sqliteURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }

    @Test("StaticArchiveReader parses synthetic BSD ar archive with extended filename and Mach-O member")
    func parsesStaticArchiveWithBSDExtendedName() throws {
        let objMachO = AtlasFixtureBuilder.buildTinyMachOBinary(versionLabel: "STATIC=1", fileType: 1)

        var arData = Data("!<arch>\n".utf8)
        appendARMember(name: "__.SYMDEF SORTED", payload: Data([0, 0, 0, 0]), useBSDExtended: true, to: &arData)
        appendARMember(name: "AtlasMathStaticObject.o", payload: objMachO, useBSDExtended: true, to: &arData)

        #expect(FileStructureSniffer.sniff(data: arData, filename: "libAtlasMath.a").kind == .staticArchive)

        let report = try StaticArchiveReader.read(data: arData, relativePath: "libAtlasMath.a")
        #expect(report.members.count == 2)
        #expect(report.members[0].isSymdef)
        #expect(report.members[0].name == "__.SYMDEF SORTED")
        #expect(report.members[1].name == "AtlasMathStaticObject.o")
        #expect(report.members[1].isMachO)
        #expect(report.members[1].machOReport?.slices.first?.architecture == "arm64")
        #expect(report.members[1].machOReport?.slices.first?.fileType == "object")
    }

    @Test("MobileProvisionParser extracts CMS XML plist, Team ID, expiration, and entitlement drift")
    func parsesMobileProvisionAndDetectsDrift() throws {
        let xmlPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Name</key><string>Atlas Dev Profile</string>
            <key>AppIDName</key><string>Atlas App</string>
            <key>TeamName</key><string>Rivet Engineering</string>
            <key>TeamIdentifier</key><array><string>TEAM987654</string></array>
            <key>UUID</key><string>11111111-2222-3333-4444-555555555555</string>
            <key>ExpirationDate</key><date>2028-01-01T00:00:00Z</date>
            <key>ProvisionedDevices</key><array><string>UDID1</string><string>UDID2</string></array>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key><string>TEAM987654.com.rivet.fixtures.atlas</string>
                <key>get-task-allow</key><true/>
                <key>aps-environment</key><string>development</string>
            </dict>
        </dict>
        </plist>
        """
        var cmsWrapped = Data([0x30, 0x82, 0x05, 0x00, 0x06, 0x09, 0x2A, 0x86, 0x48])
        cmsWrapped.append(Data(xmlPlist.utf8))
        cmsWrapped.append(Data([0xA0, 0x82, 0x01, 0x00, 0xDE, 0xAD, 0xBE, 0xEF]))

        let summary = try MobileProvisionParser.parse(data: cmsWrapped, relativePath: "embedded.mobileprovision")
        #expect(summary.name == "Atlas Dev Profile")
        #expect(summary.primaryTeamIdentifier == "TEAM987654")
        #expect(summary.provisionedDeviceCount == 2)
        #expect(summary.entitlements["get-task-allow"] == "true")
        #expect(summary.entitlements["aps-environment"] == "development")

        let drift = MobileProvisionParser.compareEntitlements(
            profile: summary,
            signedEntitlements: [
                "application-identifier": "TEAM987654.com.rivet.fixtures.atlas",
                "get-task-allow": "false"
            ]
        )
        #expect(drift.contains { $0.entitlementKey == "get-task-allow" && $0.changeKind == .modified })
        #expect(drift.contains { $0.entitlementKey == "aps-environment" && $0.changeKind == .removed })
    }

    @Test("SmartDumpTreeExporter atomically creates SKILL.md (<4 KiB), manifest.json (<20 KiB), targets/, and zip")
    func exportsSmartDumpTreeAtomically() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixtures = try AtlasFixtureBuilder.generate(in: tempDir)
        let inv49 = try ArtifactInventoryEngine.analyze(url: fixtures.build49IPAURL)
        let evidenceRoot = tempDir.appendingPathComponent("Evidence", isDirectory: true)
        let zipOut = tempDir.appendingPathComponent("Atlas49-SmartDump.zip")

        let receipt = try SmartDumpTreeExporter.export(
            inventory: inv49,
            evidenceRootURL: evidenceRoot,
            profile: .standard,
            exportZipTo: zipOut
        )

        // Verify no leftover .staging-* directories
        let topNames = try FileManager.default.contentsOfDirectory(atPath: evidenceRoot.path)
        #expect(!topNames.contains { $0.hasPrefix(".staging-") })

        // Verify SKILL.md (< 4 KiB) and manifest.json (< 20 KiB)
        let skillData = try Data(contentsOf: receipt.skillMarkdownURL)
        #expect(skillData.count > 0 && skillData.count < 4_096)
        let skillText = String(decoding: skillData, as: UTF8.self)
        #expect(skillText.contains(inv49.artifactDigest))
        #expect(skillText.contains("Targets"))

        let manifestData = try Data(contentsOf: receipt.manifestURL)
        #expect(manifestData.count > 0 && manifestData.count < 20_480)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedManifest = try decoder.decode(SmartDumpManifest.self, from: manifestData)
        #expect(decodedManifest.artifactDigest == inv49.artifactDigest)
        #expect(decodedManifest.parserVersion == inv49.parserVersion)
        #expect(decodedManifest.totalTargetCount == 2)

        // Verify bundle & target directory outputs
        #expect(FileManager.default.fileExists(atPath: receipt.rootDirectoryURL.appendingPathComponent("bundle/Info.plist").path))
        #expect(FileManager.default.fileExists(atPath: receipt.rootDirectoryURL.appendingPathComponent("bundle/localizations.json").path))
        let appTargetDir = try #require(receipt.targetDirectories["Payload/Atlas.app/Atlas"])
        for relFile in [
            "macho.json",
            "load_commands.txt",
            "entitlements.plist",
            "der_entitlements.xml",
            "headers/ObjC.h",
            "headers/SwiftTypes.swift",
            "symbols.txt",
            "strings.txt",
            "strings/urls.txt",
            "strings/identifiers.txt"
        ] {
            #expect(FileManager.default.fileExists(atPath: appTargetDir.appendingPathComponent(relFile).path))
        }

        // Verify exported .zip archive is valid and cache-excluded
        let zipReader = try SafeZipArchiveReader(url: zipOut)
        let zipListing = try zipReader.listEntries()
        #expect(zipListing.entries.contains { $0.path == "SKILL.md" })
        #expect(zipListing.entries.contains { $0.path == "manifest.json" })
        #expect(!zipListing.entries.contains { $0.path.hasSuffix(".sqlite") })
    }

    // MARK: - Helpers

    private func appendARMember(name: String, payload: Data, useBSDExtended: Bool, to data: inout Data) {
        var memberPayload = Data()
        let headerName: String
        if useBSDExtended {
            var nameBytes = Data(name.utf8)
            while nameBytes.count % 4 != 0 { nameBytes.append(0) }
            headerName = "#1/\(nameBytes.count)"
            memberPayload.append(nameBytes)
            memberPayload.append(payload)
        } else {
            headerName = name
            memberPayload.append(payload)
        }

        func padField(_ text: String, width: Int) -> Data {
            var bytes = Array(text.utf8.prefix(width))
            while bytes.count < width { bytes.append(0x20) }
            return Data(bytes)
        }

        data.append(padField(headerName, width: 16))
        data.append(padField("0", width: 12))
        data.append(padField("0", width: 6))
        data.append(padField("0", width: 6))
        data.append(padField("100644", width: 8))
        data.append(padField("\(memberPayload.count)", width: 10))
        data.append(Data([0x60, 0x0A]))
        data.append(memberPayload)
        if memberPayload.count % 2 == 1 {
            data.append(0x0A)
        }
    }

    private func appendSection64(name: String, seg: String, addr: UInt64, size: UInt64, offset: UInt32, to data: inout Data) {
        appendFixed16(name, to: &data)
        appendFixed16(seg, to: &data)
        appendUInt64LE(addr, to: &data)
        appendUInt64LE(size, to: &data)
        appendUInt32LE(offset, to: &data)
        appendUInt32LE(0, to: &data)
        appendUInt32LE(0, to: &data)
        appendUInt32LE(0, to: &data)
        appendUInt32LE(0, to: &data)
        appendUInt32LE(0, to: &data)
        appendUInt32LE(0, to: &data)
        appendUInt32LE(0, to: &data)
    }

    private func appendFixed16(_ str: String, to data: inout Data) {
        let bytes = Array(str.utf8.prefix(16))
        data.append(contentsOf: bytes)
        if bytes.count < 16 { data.append(Data(count: 16 - bytes.count)) }
    }

    private func appendUInt32LE(_ v: UInt32, to data: inout Data) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private func appendUInt64LE(_ v: UInt64, to data: inout Data) {
        for shift in stride(from: 0, through: 56, by: 8) {
            data.append(UInt8((v >> shift) & 0xFF))
        }
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-wave2a-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
