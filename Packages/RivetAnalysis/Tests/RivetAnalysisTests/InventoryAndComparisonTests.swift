import Foundation
import RivetCore
import Testing
@testable import RivetAnalysis

@Suite("Artifact Inventory & Build Comparison Tests")
struct InventoryAndComparisonTests {
    @Test("End-to-end Atlas Build 48 vs Build 49 inventory and comparison")
    func comparesAtlas48And49() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixtures = try AtlasFixtureBuilder.generate(in: tempDir)
        let inv48 = try ArtifactInventoryEngine.analyze(url: fixtures.build48IPAURL)
        let inv49 = try ArtifactInventoryEngine.analyze(url: fixtures.build49IPAURL)

        // Verify inventory metadata for Build 48 and 49
        #expect(inv48.parserVersion == "rivet-analysis/1.0")
        #expect(inv48.bundle?.bundleIdentifier == "com.rivet.fixtures.atlas")
        #expect(inv48.bundle?.shortVersion == "48.0.0")
        #expect(inv49.bundle?.shortVersion == "49.0.0")
        #expect(inv48.bundle?.minimumOSVersion == "27.0")
        #expect(inv48.frameworks.count == 1)
        #expect(inv48.localizations.count == 2)
        #expect(inv48.localizations.first(where: { $0.locale == "en" })?.keyCount == 2)
        #expect(inv49.localizations.first(where: { $0.locale == "en" })?.keyCount == 3)
        #expect(inv48.privacyManifests.first?.accessedAPITypes.keys.contains("NSPrivacyAccessedAPICategoryDiskSpace") == false)
        #expect(inv49.privacyManifests.first?.accessedAPITypes.keys.contains("NSPrivacyAccessedAPICategoryDiskSpace") == true)
        #expect(inv48.binaries.count == 2)
        #expect(inv49.binaries.count == 2)

        // Compare Build 48 (baseline) vs Build 49 (candidate)
        let comparison = BuildComparisonEngine.compare(baseline: inv48, candidate: inv49)
        #expect(comparison.matchedBinaryPairs == 2)
        #expect(comparison.ambiguousMatches.isEmpty)

        // Separate compressed and expanded growth
        #expect(comparison.sizeDelta.baselineCompressedBytes == fixtures.build48CompressedBytes)
        #expect(comparison.sizeDelta.candidateCompressedBytes == fixtures.build49CompressedBytes)
        #expect(comparison.sizeDelta.compressedDeltaBytes > 0)
        #expect(comparison.sizeDelta.baselineExpandedBytes == fixtures.build48ExpandedBytes)
        #expect(comparison.sizeDelta.candidateExpandedBytes == fixtures.build49ExpandedBytes)
        #expect(comparison.sizeDelta.expandedDeltaBytes > 0)
        #expect(comparison.sizeDelta.certainty == .observed)

        // Added framework debug asset
        let addedBlob = try #require(comparison.resourceDeltas.first {
            $0.relativePath == "Payload/Atlas.app/Frameworks/AtlasCore.framework/Assets/DebugSymbolsBlob.bin"
        })
        #expect(addedBlob.changeKind == .added)
        #expect(addedBlob.expandedDeltaBytes > 32_000)
        #expect(addedBlob.certainty == .observed)
        #expect(addedBlob.baselineCoordinate == nil)
        #expect(addedBlob.candidateCoordinate?.artifactDigest == fixtures.build49SHA256)

        // Added dylib dependencies (MetricKit in Atlas, OSLog in AtlasCore)
        #expect(comparison.dependencyDeltas.contains {
            $0.changeKind == .added && $0.libraryPath.contains("MetricKit")
        })
        #expect(comparison.dependencyDeltas.contains {
            $0.changeKind == .added && $0.libraryPath.contains("OSLog")
        })

        // Added symbols with raw + readable names
        let addedSym = try #require(comparison.symbolDeltas.first {
            $0.rawName == "_$s9AtlasCore18TelemetryCollectorC10flushBatchyyF"
        })
        #expect(addedSym.changeKind == .added)
        #expect(addedSym.readableName == "AtlasCore.TelemetryCollector.flushBatch")
        #expect(addedSym.certainty == .observed)
        #expect(addedSym.candidateCoordinate?.virtualAddress != nil)

        // Code/data section growth
        #expect(comparison.sectionDeltas.contains {
            $0.qualifiedSectionName == "__DATA,__data" && $0.deltaBytes > 0
        })
    }

    @Test("Separates PlugIns/*.appex extensions into distinct ExtensionInventoryRecords")
    func separatesAppExtensions() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let widgetPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key><string>com.rivet.fixtures.atlas.widget</string>
            <key>CFBundleDisplayName</key><string>Atlas Widget</string>
            <key>CFBundleExecutable</key><string>AtlasWidget</string>
            <key>NSExtension</key>
            <dict>
                <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
            </dict>
        </dict>
        </plist>
        """
        let widgetBin = AtlasFixtureBuilder.buildTinyMachOBinary(versionLabel: "WIDGET=1")
        var entries = AtlasFixtureBuilder.build48Entries()
        entries.append(("Payload/Atlas.app/PlugIns/AtlasWidget.appex/Info.plist", Data(widgetPlist.utf8), false))
        entries.append(("Payload/Atlas.app/PlugIns/AtlasWidget.appex/AtlasWidget", widgetBin, true))

        let ipaURL = tempDir.appendingPathComponent("AtlasWithExt.ipa")
        try MinimalZipBuilder.buildArchive(entries: entries).write(to: ipaURL)

        let inventory = try ArtifactInventoryEngine.analyze(url: ipaURL)
        #expect(inventory.extensions.count == 1)
        let ext = try #require(inventory.extensions.first)
        #expect(ext.bundleIdentifier == "com.rivet.fixtures.atlas.widget")
        #expect(ext.extensionPointIdentifier == "com.apple.widgetkit-extension")
        #expect(ext.binaries.count == 1)
    }

    @Test("Distinguishes strippedMetadata (inferred) from genuine removal and flags ambiguous renames")
    func distinguishesStrippedMetadataAndAmbiguity() throws {
        let baseSlice = MachOSliceReport(
            architecture: "arm64",
            cpuType: 0x0100_000C,
            cpuSubtype: 0,
            fileType: "execute",
            fileTypeCode: 2,
            sliceOffset: 0,
            sliceSize: 4096,
            uuid: "00000000-0000-0000-0000-000000000001",
            buildVersion: nil,
            encryptionInfo: nil,
            segments: [],
            linkedLibraries: [],
            rpaths: [],
            symbols: [
                MachOSymbolRecord(
                    rawName: "_helper",
                    readableName: "helper",
                    sectionIndex: 1,
                    sectionName: "__TEXT,__text",
                    address: 0x100001000,
                    isDefined: true,
                    isExternal: true
                )
            ],
            hasSymtab: true,
            declaredSymbolCount: 1,
            metadataSummary: .empty,
            codeSignature: nil,
            warnings: []
        )

        let strippedCandidateSlice = MachOSliceReport(
            architecture: "arm64",
            cpuType: 0x0100_000C,
            cpuSubtype: 0,
            fileType: "execute",
            fileTypeCode: 2,
            sliceOffset: 0,
            sliceSize: 4096,
            uuid: "00000000-0000-0000-0000-000000000002",
            buildVersion: nil,
            encryptionInfo: nil,
            segments: [],
            linkedLibraries: [],
            rpaths: [],
            symbols: [],
            hasSymtab: true,
            declaredSymbolCount: 0,
            metadataSummary: .empty,
            codeSignature: nil,
            warnings: []
        )

        let baseInv = makeMinimalInventory(name: "Base", digest: "aaa", path: "Payload/App.app/App", slice: baseSlice)
        let candStripped = makeMinimalInventory(name: "Cand", digest: "bbb", path: "Payload/App.app/App", slice: strippedCandidateSlice)

        let reportStripped = BuildComparisonEngine.compare(baseline: baseInv, candidate: candStripped)
        let symDelta = try #require(reportStripped.symbolDeltas.first)
        #expect(symDelta.changeKind == .strippedMetadata)
        #expect(symDelta.certainty == .inferred)
        #expect(reportStripped.warnings.contains { $0.code == "compare.symbols-stripped" })

        // Different path with same architecture flags an ambiguous match instead of guessing
        let candRenamed = makeMinimalInventory(name: "CandRenamed", digest: "ccc", path: "Payload/NewApp.app/NewApp", slice: baseSlice)
        let reportRenamed = BuildComparisonEngine.compare(baseline: baseInv, candidate: candRenamed)
        #expect(reportRenamed.matchedBinaryPairs == 0)
        #expect(reportRenamed.ambiguousMatches.count == 1)
        #expect(reportRenamed.ambiguousMatches.first?.certainty == .inferred)
    }

    // MARK: - Helpers

    private func makeMinimalInventory(name: String, digest: String, path: String, slice: MachOSliceReport) -> ArtifactInventory {
        ArtifactInventory(
            artifactName: name,
            artifactDigest: digest,
            artifactKind: .ipa,
            compressedBytes: 1000,
            expandedBytes: 4096,
            bundle: nil,
            extensions: [],
            frameworks: [],
            privacyManifests: [],
            localizations: [],
            resourceBreakdown: [],
            entries: [],
            binaries: [
                MachOBinaryReport(
                    relativePath: path,
                    artifactDigest: digest,
                    isUniversalFat: false,
                    isFat64: false,
                    totalBytes: 4096,
                    slices: [slice],
                    warnings: []
                )
            ],
            warnings: []
        )
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-inv-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
