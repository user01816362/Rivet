import Foundation
import RivetCore
import Testing
@testable import RivetWorkbench

@Suite("SDK Normalizer, Parser, Extractor & Manager")
struct SDKToolsAndManagerTests {

    // MARK: - SDKTBDNormalizer

    @Test("SDKTBDNormalizer strips arm64e.x1-ios and inserts arm64-ios in TBD v5 JSON")
    func tbdV5JSONNormalization() throws {
        let input = """
        {
          "tapi_tbd_version": 5,
          "main_library": {
            "target_info": [
              { "target": "arm64e-ios", "min_deployment": "27.0" },
              { "target": "arm64e.x1-ios", "min_deployment": "27.0" }
            ],
            "exported_symbols": [
              { "targets": ["arm64e-ios", "arm64e.x1-ios"], "symbols": ["_foo"] },
              { "targets": ["arm64e.x1-ios"], "symbols": ["_only_x1"] }
            ]
          }
        }
        """
        let (output, changed) = SDKTBDNormalizer.normalizeTBDText(input)
        #expect(changed)
        #expect(output.contains("\"arm64-ios\""))
        #expect(output.contains("\"arm64e-ios\""))
        #expect(!output.contains("arm64e.x1-ios"))
        #expect(!output.contains("_only_x1"))
    }

    @Test("SDKTBDNormalizer normalizes TBD v3/v4 YAML flow lists and block sequences")
    func tbdYAMLNormalization() {
        let yaml = """
        --- !tapi-tbd
        tbd-version:     4
        targets:         [ arm64e-ios, arm64e.x1-ios ]
        uuids:
          - target:          arm64e-ios
            value:           11111111-2222-3333-4444-555555555555
          - target:          arm64e.x1-ios
            value:           AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        exports:
          - targets:
            - arm64e-ios
            - arm64e.x1-ios
            symbols: [ _bar ]
        ...
        """
        let (output, changed) = SDKTBDNormalizer.normalizeTBDText(yaml)
        #expect(changed)
        #expect(output.contains("[ arm64-ios, arm64e-ios ]"))
        #expect(!output.contains("arm64e.x1-ios"))
        #expect(!output.contains("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        #expect(output.contains("    - arm64-ios"))
    }

    // MARK: - SDKSettingsParser

    @Test("SDKSettingsParser locates valid iPhoneOS SDK and rejects non-device platforms")
    func settingsParserAcceptsIOSAndRejectsSimulators() throws {
        let root = makeTempDir("parser")
        defer { try? FileManager.default.removeItem(at: root) }

        let iosSDK = try createSyntheticIOSSDK(in: root.appendingPathComponent("nested/iPhoneOS27.3.sdk"), version: "27.3", includeTesting: true)
        let parsed = try SDKSettingsParser.locateAndParseSDK(in: root)
        #expect(parsed.version == "27.3")
        #expect(parsed.canonicalName == "iphoneos27.3")
        #expect(parsed.displayName == "iOS 27.3")
        #expect(parsed.hasSwiftTesting)
        #expect(parsed.frameworkCount == 2)
        #expect(parsed.usrLibStubCount >= 1)
        #expect(parsed.sdkRootURL.resolvingSymlinksInPath() == iosSDK.resolvingSymlinksInPath())

        // Non-device simulator SDK must be rejected
        let simRoot = makeTempDir("sim-parser")
        defer { try? FileManager.default.removeItem(at: simRoot) }
        let simSDK = simRoot.appendingPathComponent("iPhoneSimulator27.3.sdk")
        try FileManager.default.createDirectory(at: simSDK.appendingPathComponent("usr/lib"), withIntermediateDirectories: true)
        let simSettings = """
        {"CanonicalName":"iphonesimulator27.3","DisplayName":"Simulator - iOS 27.3","Version":"27.3"}
        """
        try Data(simSettings.utf8).write(to: simSDK.appendingPathComponent("SDKSettings.json"))
        try Data("stub".utf8).write(to: simSDK.appendingPathComponent("usr/lib/libSystem.tbd"))

        #expect(throws: RivetWorkbenchError.self) {
            _ = try SDKSettingsParser.locateAndParseSDK(in: simRoot)
        }
    }

    // MARK: - SDKArchiveExtractor (ZIP, TAR, Zip-Slip Rejection)

    @Test("SDKArchiveExtractor extracts ZIP (stored + deflate) and TAR while rejecting Zip-Slip")
    func archiveExtractionAndZipSlipGuards() throws {
        let root = makeTempDir("extract")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Valid ZIP with stored + deflate entries
        let zipURL = root.appendingPathComponent("sample.sdk.zip")
        let zipData = try buildSyntheticZip(entries: [
            (name: "iPhoneOS27.3.sdk/SDKSettings.json", content: Data("{\"Version\":\"27.3\"}".utf8), deflate: false),
            (name: "iPhoneOS27.3.sdk/usr/lib/libSystem.tbd", content: Data(String(repeating: "arm64e-ios ", count: 32).utf8), deflate: true)
        ])
        try zipData.write(to: zipURL)

        let zipDest = root.appendingPathComponent("zip-out")
        let zipResult = try SDKArchiveExtractor.extract(from: zipURL, to: zipDest)
        #expect(zipResult.format == .zip)
        #expect(zipResult.extractedFileCount == 2)
        #expect(FileManager.default.fileExists(atPath: zipDest.appendingPathComponent("iPhoneOS27.3.sdk/SDKSettings.json").path))

        // 2. Malicious Zip-Slip ZIP must be rejected
        let evilZipURL = root.appendingPathComponent("evil.zip")
        let evilZip = try buildSyntheticZip(entries: [
            (name: "../../outside.txt", content: Data("pwned".utf8), deflate: false)
        ])
        try evilZip.write(to: evilZipURL)
        #expect(throws: SDKArchiveExtractionError.unsafeEntryPath("../../outside.txt")) {
            _ = try SDKArchiveExtractor.extract(from: evilZipURL, to: root.appendingPathComponent("evil-zip-out"))
        }

        // 3. Valid TAR + TAR.XZ with internal relative symlink
        let tarBytes = buildSyntheticTar(entries: [
            (name: "iPhoneOS27.3.sdk/usr/lib/libSystem.B.tbd", type: UInt8(ascii: "0"), content: Data("stub".utf8), link: ""),
            (name: "iPhoneOS27.3.sdk/usr/lib/libSystem.tbd", type: UInt8(ascii: "2"), content: Data(), link: "libSystem.B.tbd")
        ])
        let tarXZURL = root.appendingPathComponent("sample.tar.xz")
        try StreamingXZDecoder.encodeAll(tarBytes, algorithm: .xz).write(to: tarXZURL)

        let tarDest = root.appendingPathComponent("tar-out")
        let tarResult = try SDKArchiveExtractor.extract(from: tarXZURL, to: tarDest)
        #expect(tarResult.format == .tarXZ)
        #expect(tarResult.extractedFileCount == 1)
        #expect(tarResult.extractedSymlinkCount == 1)

        // 4. Escaping symlink inside TAR must be rejected
        let evilTarBytes = buildSyntheticTar(entries: [
            (name: "usr/lib/escape.tbd", type: UInt8(ascii: "2"), content: Data(), link: "../../../../etc/passwd")
        ])
        let evilTarURL = root.appendingPathComponent("evil.tar")
        try evilTarBytes.write(to: evilTarURL)
        #expect(throws: SDKArchiveExtractionError.escapingSymlink(path: "usr/lib/escape.tbd", target: "../../../../etc/passwd")) {
            _ = try SDKArchiveExtractor.extract(from: evilTarURL, to: root.appendingPathComponent("evil-tar-out"))
        }
    }

    // MARK: - SDKManager Operations, Container Rebase & BuildPipelineEngine

    @Test("SDKManager importLocalSDK, setActiveSDK, inspectSDK, deleteSDK, and container UUID rebase")
    func sdkManagerEndToEndLifecycle() throws {
        let workspace = makeTempDir("manager")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let oldContainerSDKs = workspace.appendingPathComponent("container-old/SDKs")
        let srcSDK273 = try createSyntheticIOSSDK(in: workspace.appendingPathComponent("src/iPhoneOS27.3.sdk"), version: "27.3", includeTesting: true)
        let srcSDK272 = try createSyntheticIOSSDK(in: workspace.appendingPathComponent("src/iPhoneOS27.2.sdk"), version: "27.2", includeTesting: false)

        let manager = SDKManager(sdksRootURL: oldContainerSDKs)
        let rec273 = try manager.importLocalSDK(from: srcSDK273, normalizeTBDs: true)
        #expect(rec273.version == "27.3")
        #expect(rec273.tbdNormalizedForArm64)
        #expect(rec273.hasSwiftTesting)
        #expect(rec273.isActive)

        let rec272 = try manager.importLocalSDK(from: srcSDK272, normalizeTBDs: true)
        #expect(rec272.version == "27.2")
        #expect(rec272.isActive)

        // Switch active SDK back to 27.3
        let activated = try manager.setActiveSDK(id: rec273.id)
        #expect(activated.id == rec273.id)
        #expect(activated.isActive)

        // Inspect SDK
        let summary = try manager.inspectSDK(id: rec273.id)
        #expect(summary.version == "27.3")
        #expect(summary.frameworks.contains { $0.name == "Foundation" && $0.hasTBD && $0.hasHeaders })
        #expect(summary.hasSwiftTesting)

        // BuildPipelineEngine preflight accepts active iPhoneOS 27.3 even when spec says iPhoneOS27.0!
        let buildSpec = BuildConfigurationSpec(
            targetKind: .swiftUIApp,
            languages: ["Swift"],
            sdkName: "iPhoneOS27.0",
            architecture: "arm64",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            configuration: .debug,
            signingState: "unsigned",
            executionLocation: .localNative,
            dependencyLockSummary: []
        )
        let plan = BuildPipelineEngine.preflightPlan(
            for: buildSpec,
            installedSDKs: try manager.discoverInstalledSDKs(),
            hasLocalCompilerToolchain: true
        )
        #expect(plan.stages.first(where: { $0.stage == .compile })?.status == .pendingDevice)

        // Simulate iOS container UUID rotation by moving the entire SDKs directory to a new path
        let rotatedContainerSDKs = workspace.appendingPathComponent("container-new/SDKs")
        try FileManager.default.createDirectory(at: rotatedContainerSDKs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: oldContainerSDKs, to: rotatedContainerSDKs)

        let rotatedManager = SDKManager(sdksRootURL: rotatedContainerSDKs)
        let rediscovered = try rotatedManager.discoverInstalledSDKs()
        #expect(rediscovered.count == 2)
        for item in rediscovered {
            #expect(item.installedPath.hasPrefix(rotatedContainerSDKs.resolvingSymlinksInPath().path))
            #expect(FileManager.default.fileExists(atPath: item.installedPath))
        }

        // Delete 27.2 and confirm only 27.3 remains
        try rotatedManager.deleteSDK(id: rec272.id, deleteBackup: true)
        let remaining = try rotatedManager.discoverInstalledSDKs()
        #expect(remaining.map(\.id) == [rec273.id])
        #expect(!SDKManager.macXcodeSliceScript.isEmpty)
    }

    // MARK: - Fixture Builders

    private func makeTempDir(_ label: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rivet-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func createSyntheticIOSSDK(in sdkDir: URL, version: String, includeTesting: Bool) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: sdkDir.appendingPathComponent("usr/lib"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sdkDir.appendingPathComponent("System/Library/Frameworks/Foundation.framework/Headers"), withIntermediateDirectories: true)

        let settings = """
        {
          "CanonicalName": "iphoneos\(version)",
          "DisplayName": "iOS \(version)",
          "Version": "\(version)",
          "ProductBuildVersion": "27C99",
          "SupportedTargets": {
            "iphoneos": {
              "MinimumDeploymentTarget": "16.0",
              "ValidDeploymentTargets": ["16.0", "\(version)"]
            }
          }
        }
        """
        try Data(settings.utf8).write(to: sdkDir.appendingPathComponent("SDKSettings.json"))

        let tbd = """
        --- !tapi-tbd
        tbd-version: 4
        targets: [ arm64e-ios, arm64e.x1-ios ]
        install-name: '/usr/lib/libSystem.B.dylib'
        ...
        """
        try Data(tbd.utf8).write(to: sdkDir.appendingPathComponent("usr/lib/libSystem.B.tbd"))
        try fm.createSymbolicLink(
            atPath: sdkDir.appendingPathComponent("usr/lib/libSystem.tbd").path,
            withDestinationPath: "libSystem.B.tbd"
        )
        try Data(tbd.utf8).write(to: sdkDir.appendingPathComponent("System/Library/Frameworks/Foundation.framework/Foundation.tbd"))
        if includeTesting {
            try fm.createDirectory(at: sdkDir.appendingPathComponent("Developer/Library/Frameworks/Testing.framework"), withIntermediateDirectories: true)
        }
        return sdkDir
    }

    private func buildSyntheticZip(entries: [(name: String, content: Data, deflate: Bool)]) throws -> Data {
        var archive = Data()
        var centralDir = Data()
        var offsets: [UInt32] = []

        func appendLE16(_ data: inout Data, _ v: UInt16) {
            data.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
        }
        func appendLE32(_ data: inout Data, _ v: UInt32) {
            data.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
        }
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in data {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc & 1) != 0 ? (0xEDB8_8320 ^ (crc >> 1)) : (crc >> 1) }
            }
            return crc ^ 0xFFFF_FFFF
        }

        for entry in entries {
            offsets.append(UInt32(archive.count))
            let nameData = Data(entry.name.utf8)
            let payload = entry.deflate ? try StreamingXZDecoder.encodeAll(entry.content, algorithm: .rawDeflate) : entry.content
            let method: UInt16 = entry.deflate ? 8 : 0
            let crc = crc32(entry.content)

            appendLE32(&archive, 0x0403_4B50)
            appendLE16(&archive, 20); appendLE16(&archive, 0); appendLE16(&archive, method)
            appendLE16(&archive, 0); appendLE16(&archive, 0)
            appendLE32(&archive, crc)
            appendLE32(&archive, UInt32(payload.count))
            appendLE32(&archive, UInt32(entry.content.count))
            appendLE16(&archive, UInt16(nameData.count))
            appendLE16(&archive, 0)
            archive.append(nameData)
            archive.append(payload)

            appendLE32(&centralDir, 0x0201_4B50)
            appendLE16(&centralDir, 0x031E); appendLE16(&centralDir, 20); appendLE16(&centralDir, 0)
            appendLE16(&centralDir, method); appendLE16(&centralDir, 0); appendLE16(&centralDir, 0)
            appendLE32(&centralDir, crc)
            appendLE32(&centralDir, UInt32(payload.count))
            appendLE32(&centralDir, UInt32(entry.content.count))
            appendLE16(&centralDir, UInt16(nameData.count))
            appendLE16(&centralDir, 0); appendLE16(&centralDir, 0); appendLE16(&centralDir, 0); appendLE16(&centralDir, 0)
            appendLE32(&centralDir, UInt32(0o100644) << 16)
            appendLE32(&centralDir, offsets.last ?? 0)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        archive.append(centralDir)

        appendLE32(&archive, 0x0605_4B50)
        appendLE16(&archive, 0); appendLE16(&archive, 0)
        appendLE16(&archive, UInt16(entries.count)); appendLE16(&archive, UInt16(entries.count))
        appendLE32(&archive, UInt32(centralDir.count))
        appendLE32(&archive, cdOffset)
        appendLE16(&archive, 0)
        return archive
    }

    private func buildSyntheticTar(entries: [(name: String, type: UInt8, content: Data, link: String)]) -> Data {
        var out = Data()
        for entry in entries {
            var block = [UInt8](repeating: 0, count: 512)
            for (i, b) in entry.name.utf8.enumerated() where i < 100 { block[i] = b }
            for (i, b) in "0000644\0".utf8.enumerated() { block[100 + i] = b }
            for (i, b) in "0000000\0".utf8.enumerated() { block[108 + i] = b }
            for (i, b) in "0000000\0".utf8.enumerated() { block[116 + i] = b }
            let sizeOct = String(entry.content.count, radix: 8)
            let paddedSize = String(repeating: "0", count: max(0, 11 - sizeOct.count)) + sizeOct + "\0"
            for (i, b) in paddedSize.utf8.enumerated() where i < 12 { block[124 + i] = b }
            for (i, b) in "00000000000\0".utf8.enumerated() { block[136 + i] = b }
            for i in 148..<156 { block[i] = 32 }
            block[156] = entry.type
            for (i, b) in entry.link.utf8.enumerated() where i < 100 { block[157 + i] = b }
            for (i, b) in "ustar\0".utf8.enumerated() { block[257 + i] = b }
            block[263] = UInt8(ascii: "0"); block[264] = UInt8(ascii: "0")

            let checksum = block.reduce(0) { $0 + Int($1) }
            let cksumOct = String(checksum, radix: 8)
            let paddedCksum = String(repeating: "0", count: max(0, 6 - cksumOct.count)) + cksumOct + "\0 "
            for (i, b) in paddedCksum.utf8.enumerated() where i < 8 { block[148 + i] = b }

            out.append(contentsOf: block)
            out.append(entry.content)
            let rem = entry.content.count % 512
            if rem != 0 {
                out.append(contentsOf: [UInt8](repeating: 0, count: 512 - rem))
            }
        }
        out.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        return out
    }
}
