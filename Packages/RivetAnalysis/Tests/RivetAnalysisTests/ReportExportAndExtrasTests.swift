import Foundation
import RivetCore
import Testing
@testable import RivetAnalysis

@Suite("Reproducible Export, Vela Handoff, dSYM & Firmware Tests")
struct ReportExportAndExtrasTests {
    @Test("Exports reproducible report folder (report.md, evidence.jsonl, manifest.json)")
    func exportsReproducibleReport() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixtures = try AtlasFixtureBuilder.generate(in: tempDir)
        let inv48 = try ArtifactInventoryEngine.analyze(url: fixtures.build48IPAURL)
        let inv49 = try ArtifactInventoryEngine.analyze(url: fixtures.build49IPAURL)
        let comparison = BuildComparisonEngine.compare(baseline: inv48, candidate: inv49)

        let reportDir = tempDir.appendingPathComponent("ReportOut", isDirectory: true)
        let exported = try ReproducibleReportExporter.exportReport(
            baseline: inv48,
            candidate: inv49,
            comparison: comparison,
            omissions: ["DWARF line tables not bundled in fixture"],
            destinationDirectory: reportDir
        )

        #expect(FileManager.default.fileExists(atPath: exported.markdownURL.path))
        #expect(FileManager.default.fileExists(atPath: exported.evidenceJSONLURL.path))
        #expect(FileManager.default.fileExists(atPath: exported.manifestURL.path))

        let markdown = try String(contentsOf: exported.markdownURL, encoding: .utf8)
        #expect(markdown.contains("Compressed Bytes"))
        #expect(markdown.contains("Expanded Bytes"))
        #expect(markdown.contains("DebugSymbolsBlob.bin"))
        #expect(markdown.contains(fixtures.build48SHA256))
        #expect(markdown.contains(fixtures.build49SHA256))

        let manifestData = try Data(contentsOf: exported.manifestURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedManifest = try decoder.decode(ReportManifest.self, from: manifestData)
        #expect(decodedManifest.parserVersion == "rivet-analysis/1.0")
        #expect(decodedManifest.inputArtifacts.count == 2)
        #expect(decodedManifest.omissions == ["DWARF line tables not bundled in fixture"])

        let jsonlText = try String(contentsOf: exported.evidenceJSONLURL, encoding: .utf8)
        let jsonlLines = jsonlText.split(whereSeparator: \.isNewline)
        #expect(jsonlLines.count > 20)
    }

    @Test("Packages verified Vela Files handoff with SHA256.txt and HANDOFF-SUMMARY.json (no private keys)")
    func exportsVerifiedVelaFilesHandoff() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixtures = try AtlasFixtureBuilder.generate(in: tempDir)
        let handoffDir = tempDir.appendingPathComponent("VelaHandoff", isDirectory: true)

        let receipt = try ReproducibleReportExporter.exportVelaFilesHandoff(
            artifactURL: fixtures.build49IPAURL,
            summary: "Atlas Build 49 verified owned artifact ready for Vela signing",
            bundleIdentifier: "com.rivet.fixtures.atlas",
            version: "49.0.0",
            buildNumber: "49",
            destinationDirectory: handoffDir
        )

        #expect(receipt.summary.sourceSHA256 == fixtures.build49SHA256)
        #expect(receipt.summary.copiedSHA256 == fixtures.build49SHA256)
        #expect(receipt.summary.containsPrivateKeys == false)
        #expect(receipt.summary.handoffChannel == "Files")
        #expect(try StreamingHasher.sha256Hex(ofFileAt: receipt.artifactCopyURL) == fixtures.build49SHA256)

        let shaText = try String(contentsOf: receipt.sha256URL, encoding: .utf8)
        #expect(shaText == "\(fixtures.build49SHA256)  Atlas-49.ipa\n")

        let summaryData = try Data(contentsOf: receipt.summaryURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VelaHandoffSummary.self, from: summaryData)
        #expect(decoded.copiedSHA256 == fixtures.build49SHA256)
        #expect(decoded.containsPrivateKeys == false)
    }

    @Test("Matches .dSYM bundle UUID and slice against Apple .ips v2 crash report honestly")
    func matchesDSYMWithIPSCrashReport() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let uuidBytes: [UInt8] = [
            0x41, 0x54, 0x4C, 0x49, 0x00, 0x49, 0x50, 0x00,
            0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x49
        ]
        let dsymMachO = AtlasFixtureBuilder.buildTinyMachOBinary(
            versionLabel: "ATLAS_VER=49.0.0",
            uuidBytes: uuidBytes,
            fileType: 10 // MH_DSYM
        )

        let dsymBundle = tempDir.appendingPathComponent("Atlas.app.dSYM", isDirectory: true)
        let dwarfDir = dsymBundle.appendingPathComponent("Contents/Resources/DWARF", isDirectory: true)
        try FileManager.default.createDirectory(at: dwarfDir, withIntermediateDirectories: true)
        try dsymMachO.write(to: dwarfDir.appendingPathComponent("Atlas"))

        let ipsText = """
        {"app_name":"Atlas","bug_type":"309","incident_id":"INC-49-001","os_version":"iPhone OS 27.0 (24A100)"}
        {"faultingThread":0,"threads":[{"triggered":true,"frames":[{"imageOffset":4112,"imageIndex":0,"symbol":"_main","symbolLocation":16}]}],"usedImages":[{"name":"Atlas","path":"/Applications/Atlas.app/Atlas","arch":"arm64","base":4294967296,"size":16384,"uuid":"41544c49-0049-5000-8000-000000000049"},{"name":"UnmatchedLib","arch":"arm64","uuid":"11111111-2222-3333-4444-555555555555"}]}
        """
        let ipsURL = tempDir.appendingPathComponent("Atlas-Crash.ips")
        try Data(ipsText.utf8).write(to: ipsURL)

        let sniff = try FileStructureSniffer.sniff(url: ipsURL)
        #expect(sniff.kind == .crashReportIPS)

        let report = try DSYMAndFirmwareAnalyzer.matchCrashReport(ipsURL: ipsURL, dsymOrBinaryURLs: [dsymBundle])
        #expect(report.incidentID == "INC-49-001")
        #expect(report.appName == "Atlas")
        #expect(report.crashingThreadIndex == 0)
        #expect(report.crashingFrames.count == 1)
        #expect(report.crashingFrames.first?.imageName == "Atlas")

        let matched = try #require(report.matches.first { $0.imageName == "Atlas" })
        #expect(matched.isMatched)
        #expect(matched.architecture == "arm64")
        #expect(!matched.hasDWARFSections)
        #expect(matched.limitationNote.contains("no __DWARF"))

        let unmatched = try #require(report.matches.first { $0.imageName == "UnmatchedLib" })
        #expect(!unmatched.isMatched)
    }

    @Test("Parses and compares read-only IPSW BuildManifest.plist firmware metadata across builds")
    func parsesAndComparesFirmwareManifests() throws {
        let basePlist = buildFirmwareManifestXML(
            version: "27.0",
            build: "24A100",
            products: ["iPhone17,1"],
            kernelPath: "kernelcache.release.iphone17",
            kernelDigestBase64: Data([0xAA, 0xBB, 0xCC, 0xDD]).base64EncodedString(),
            includeExtraComponent: false
        )
        let candPlist = buildFirmwareManifestXML(
            version: "27.1",
            build: "24B200",
            products: ["iPhone17,1", "iPhone17,2"],
            kernelPath: "kernelcache.release.iphone17",
            kernelDigestBase64: Data([0x11, 0x22, 0x33, 0x44]).base64EncodedString(),
            includeExtraComponent: true
        )

        #expect(FileStructureSniffer.sniff(data: Data(basePlist.utf8), filename: "BuildManifest.plist").kind == .firmwareManifest)

        let baseSummary = try DSYMAndFirmwareAnalyzer.parseFirmwareManifest(data: Data(basePlist.utf8))
        let candSummary = try DSYMAndFirmwareAnalyzer.parseFirmwareManifest(data: Data(candPlist.utf8))
        #expect(baseSummary.isReadOnlyComparisonInput)
        #expect(baseSummary.productBuildVersion == "24A100")
        #expect(candSummary.productBuildVersion == "24B200")
        #expect(baseSummary.boardConfigs == ["d93ap"])

        let diff = DSYMAndFirmwareAnalyzer.compareFirmwareManifests(baseline: baseSummary, candidate: candSummary)
        #expect(diff.isReadOnlyComparisonInput)
        #expect(diff.addedProductTypes == ["iPhone17,2"])
        #expect(diff.removedProductTypes.isEmpty)

        let kernelDelta = try #require(diff.componentDeltas.first { $0.name == "KernelCache" })
        #expect(kernelDelta.changeKind == .modified)
        #expect(kernelDelta.baselineDigest == "aabbccdd")
        #expect(kernelDelta.candidateDigest == "11223344")

        let addedComp = try #require(diff.componentDeltas.first { $0.name == "SEP" })
        #expect(addedComp.changeKind == .added)
    }

    // MARK: - Helpers

    private func buildFirmwareManifestXML(
        version: String,
        build: String,
        products: [String],
        kernelPath: String,
        kernelDigestBase64: String,
        includeExtraComponent: Bool
    ) -> String {
        let productsXML = products.map { "<string>\($0)</string>" }.joined(separator: "\n        ")
        let sepXML = includeExtraComponent ? """
                    <key>SEP</key>
                    <dict>
                        <key>Digest</key><data>AQIDBA==</data>
                        <key>Info</key><dict><key>Path</key><string>Firmware/all_flash/sep-firmware.im4p</string></dict>
                    </dict>
        """ : ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>ProductVersion</key><string>\(version)</string>
            <key>ProductBuildVersion</key><string>\(build)</string>
            <key>SupportedProductTypes</key>
            <array>
                \(productsXML)
            </array>
            <key>BuildIdentities</key>
            <array>
                <dict>
                    <key>Info</key>
                    <dict><key>DeviceClass</key><string>d93ap</string></dict>
                    <key>Manifest</key>
                    <dict>
                        <key>KernelCache</key>
                        <dict>
                            <key>Digest</key><data>\(kernelDigestBase64)</data>
                            <key>Info</key><dict><key>Path</key><string>\(kernelPath)</string></dict>
                        </dict>
        \(sepXML)
                    </dict>
                </dict>
            </array>
        </dict>
        </plist>
        """
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-export-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
