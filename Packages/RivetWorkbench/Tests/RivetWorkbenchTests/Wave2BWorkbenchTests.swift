import Foundation
import RivetCore
import RivetWorkbench
import Testing

@Suite("Wave 2B RivetWorkbench Regression Tests")
struct Wave2BWorkbenchTests {
    private func makeTempDirectory(prefix: String = "rivet-w2b-wb") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("VM-address-aware ARM64/arm64e decoding and ADRP+ADD/LDR symbolic annotation")
    func vmAddressDisassemblyAndSymbolicAnnotation() throws {
        let baseVM: UInt64 = 0x0000_0001_0000_4000

        // Verify arm64e PAC, conditional branches, test-bit branches, logical, csel/cset, mul/div, loads
        #expect(ARM64DecoderSummary.decodeInstruction(0xD503_237F, address: baseVM) == "pacibsp")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD503_23FF, address: baseVM) == "autibsp")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD65F_0FFF, address: baseVM) == "retab")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD65F_0BFF, address: baseVM) == "retaa")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD61F_0100, address: baseVM) == "br x8")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD63F_0100, address: baseVM) == "blr x8")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD73F_0909, address: baseVM) == "blraa x8, x9")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD71F_0D1F, address: baseVM) == "brab x8, sp")
        #expect(ARM64DecoderSummary.decodeInstruction(0x5400_0081, address: baseVM) == "b.ne 0x100004010")
        #expect(ARM64DecoderSummary.decodeInstruction(0x3628_0080, address: baseVM) == "tbz w0, #5, 0x100004010")
        #expect(ARM64DecoderSummary.decodeInstruction(0xB740_0041, address: baseVM) == "tbnz x1, #40, 0x100004008")
        #expect(ARM64DecoderSummary.decodeInstruction(0x1000_0100, address: baseVM) == "adr x0, 0x100004020")
        #expect(ARM64DecoderSummary.decodeInstruction(0xAA01_03E0, address: baseVM) == "mov x0, x1")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9280_00A0, address: baseVM) == "movn x0, #0x5")
        #expect(ARM64DecoderSummary.decodeInstruction(0xF100_401F, address: baseVM) == "cmp x0, #0x10")
        #expect(ARM64DecoderSummary.decodeInstruction(0xEA01_001F, address: baseVM) == "tst x0, x1")
        #expect(ARM64DecoderSummary.decodeInstruction(0x8A02_0020, address: baseVM) == "and x0, x1, x2")
        #expect(ARM64DecoderSummary.decodeInstruction(0xAA02_0020, address: baseVM) == "orr x0, x1, x2")
        #expect(ARM64DecoderSummary.decodeInstruction(0xCA02_0020, address: baseVM) == "eor x0, x1, x2")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9A82_0020, address: baseVM) == "csel x0, x1, x2, eq")
        #expect(ARM64DecoderSummary.decodeInstruction(0x1A9F_07E0, address: baseVM) == "cset w0, ne")
        #expect(ARM64DecoderSummary.decodeInstruction(0x3940_0C20, address: baseVM) == "ldrb w0, [x1, #0x3]")
        #expect(ARM64DecoderSummary.decodeInstruction(0x7940_0820, address: baseVM) == "ldrh w0, [x1, #0x4]")
        #expect(ARM64DecoderSummary.decodeInstruction(0x5800_0080, address: baseVM) == "ldr x0, 0x100004010")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9B02_7C20, address: baseVM) == "mul x0, x1, x2")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9AC2_0820, address: baseVM) == "udiv x0, x1, x2")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9AC2_0C20, address: baseVM) == "sdiv x0, x1, x2")

        // Build instruction sequence at 0x100004000:
        // 0x100004000: pacibsp
        // 0x100004004: adrp x0, 0x100008000  (pageDelta = +4 pages -> immhi=1, immlo=0 -> 0x9000_0020)
        // 0x100004008: add  x0, x0, #0x120   (0x9104_8000 -> resolves 0x100008120)
        // 0x10000400C: bl   0x100004040      (delta = +0x34 = 13*4 -> 0x9400_000D)
        let words: [UInt32] = [0xD503_237F, 0x9000_0020, 0x9104_8000, 0x9400_000D]
        var codeBytes = Data()
        for word in words {
            var le = word.littleEndian
            withUnsafeBytes(of: &le) { codeBytes.append(contentsOf: $0) }
        }

        let annotated = ARM64SymbolicAnnotator.disassembleAndAnnotate(
            bytes: codeBytes,
            baseVMAddress: baseVM,
            baseFileOffset: 0x4000,
            symbols: [0x0000_0001_0000_4040: "_rivet_log_endpoint"],
            strings: [0x0000_0001_0000_8120: "https://api.example.com/v1"]
        )

        #expect(annotated.count == 4)
        #expect(annotated[0].mnemonic == "pacibsp")
        #expect(annotated[1].mnemonic == "adrp")
        #expect(annotated[1].branchTargetVM == 0x0000_0001_0000_8000)
        #expect(annotated[2].mnemonic == "add")
        #expect(annotated[2].branchTargetVM == 0x0000_0001_0000_8120)
        #expect(annotated[2].resolvedComment == "; \"https://api.example.com/v1\"")
        #expect(annotated[2].formattedLine.contains("https://api.example.com/v1"))
        #expect(annotated[3].mnemonic == "bl")
        #expect(annotated[3].branchTargetVM == 0x0000_0001_0000_4040)
        #expect(annotated[3].resolvedSymbol == "_rivet_log_endpoint")
        #expect(annotated[3].resolvedComment == "; _rivet_log_endpoint")
    }

    @Test("ReversibleBinaryEditor translates Mach-O fileOffset to true vmAddress and finds byte patterns")
    func machOVMTranslationAndFindBytes() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixture = try MathLibraryProofFixture.generate(in: tempDir)
        let matches = try ReversibleBinaryEditor.findBytes(
            in: fixture.dylibFixtureURL,
            pattern: Data(MathLibraryProofFixture.defaultVersionLabel.utf8),
            maxMatches: 10
        )
        #expect(matches.contains(fixture.versionLabelFileOffset))

        let page = try ReversibleBinaryEditor.readHexPage(
            at: fixture.dylibFixtureURL,
            offset: fixture.versionLabelFileOffset,
            length: 32,
            includeARM64: true
        )
        let expectedVM = UInt64(0x0000_0001_0000_0000) + fixture.versionLabelFileOffset
        #expect(page.baseVMAddress == expectedVM)
        #expect(page.structuredInstructions.count == 8)
        #expect(page.structuredInstructions[0].vmAddress == expectedVM)
        #expect(page.structuredInstructions[0].fileOffset == fixture.versionLabelFileOffset)
        #expect(page.arm64Summary[0].hasPrefix("0x10000"))
    }

    @Test("SourcePatchEditor applies surgical edits, rejects stale SHA-256, ambiguous matches, and Originals/")
    func sourcePatchEditorGuardsAndDiff() throws {
        let workspace = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let sourceDir = workspace.appendingPathComponent("Source", isDirectory: true)
        let originalsDir = workspace.appendingPathComponent("Originals", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: originalsDir, withIntermediateDirectories: true)

        let sourceFile = sourceDir.appendingPathComponent("Config.swift")
        let initialText = "let mode = \"debug\"\nlet retries = 3\nlet fallback = \"debug\"\n"
        try Data(initialText.utf8).write(to: sourceFile, options: [.atomic])
        let initialSHA = try StreamingHasher.sha256Hex(ofFileAt: sourceFile)

        // 1. Stale SHA-256 rejected without mutating file
        #expect(throws: SourcePatchError.staleFileDigest(
            expected: String(repeating: "a", count: 64),
            actual: initialSHA
        )) {
            _ = try SourcePatchEditor.applyEdits(
                to: sourceFile,
                inside: workspace,
                expectedSHA256: String(repeating: "a", count: 64),
                edits: [SourceTextEdit(oldText: "let retries = 3", newText: "let retries = 5")]
            )
        }

        // 2. Ambiguous match rejected when replaceAll == false
        #expect(throws: SourcePatchError.ambiguousMatch(editIndex: 0, matchCount: 2)) {
            _ = try SourcePatchEditor.applyEdits(
                to: sourceFile,
                inside: workspace,
                expectedSHA256: initialSHA,
                edits: [SourceTextEdit(oldText: "\"debug\"", newText: "\"release\"", replaceAll: false)]
            )
        }

        // 3. Immutable Originals/ unconditionally rejected
        let originalFile = originalsDir.appendingPathComponent("Untouched.txt")
        try Data("immutable\n".utf8).write(to: originalFile, options: [.atomic])
        #expect(throws: SourcePatchError.self) {
            _ = try SourcePatchEditor.applyEdits(
                to: originalFile,
                inside: workspace,
                expectedSHA256: nil,
                edits: [SourceTextEdit(oldText: "immutable", newText: "hacked")]
            )
        }
        #expect(try String(contentsOf: originalFile, encoding: .utf8) == "immutable\n")

        // 4. Surgical edit succeeds with verified SHA-256 and unified diff
        let result = try SourcePatchEditor.applyEdits(
            to: sourceFile,
            inside: workspace,
            expectedSHA256: initialSHA,
            edits: [
                SourceTextEdit(oldText: "let retries = 3", newText: "let retries = 5"),
                SourceTextEdit(oldText: "\"debug\"", newText: "\"release\"", replaceAll: true)
            ]
        )
        #expect(result.originalSHA256 == initialSHA)
        #expect(result.updatedSHA256 != initialSHA)
        #expect(result.appliedCount == 3)
        #expect(result.diff.addedLines == 3)
        #expect(result.diff.removedLines == 3)
        let afterText = try String(contentsOf: sourceFile, encoding: .utf8)
        #expect(afterText == "let mode = \"release\"\nlet retries = 5\nlet fallback = \"release\"\n")
    }

    @Test("CheckpointStore rejects ancestor self-destruction when checkpointsRootURL is inside targetDir")
    func checkpointRejectsAncestorSelfDestruction() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let parentWorkspace = tempRoot.appendingPathComponent("Project", isDirectory: true)
        let nestedCheckpoints = parentWorkspace.appendingPathComponent("Changes/Checkpoints", isDirectory: true)
        let safeSource = parentWorkspace.appendingPathComponent("Source", isDirectory: true)
        try FileManager.default.createDirectory(at: safeSource, withIntermediateDirectories: true)
        try Data("hello\n".utf8).write(to: safeSource.appendingPathComponent("Main.swift"))

        let store = CheckpointStore(checkpointsRootURL: nestedCheckpoints)
        let record = try store.createCheckpoint(projectID: "atlas", sourceDir: safeSource, label: "Safe")

        // Attempting to restore into ancestor `parentWorkspace` (which contains `nestedCheckpoints`) MUST fail!
        #expect(throws: RivetWorkbenchError.self) {
            _ = try store.restoreCheckpoint(record, to: parentWorkspace)
        }
        // Checkpoint store must remain completely intact!
        #expect(store.listCheckpoints(projectID: "atlas").count == 1)
    }

    @Test("SDKManager rejects dot-prefixed IDs, .previous, and registry.json and keeps rollback registry synced")
    func sdkManagerRejectsReservedIDsAndSyncsRollback() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sdksRoot = tempRoot.appendingPathComponent("SDKs", isDirectory: true)
        let sdkSourceV1 = tempRoot.appendingPathComponent("sdk-v1", isDirectory: true)
        let sdkSourceV2 = tempRoot.appendingPathComponent("sdk-v2", isDirectory: true)
        try FileManager.default.createDirectory(at: sdkSourceV1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sdkSourceV2, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: sdkSourceV1.appendingPathComponent("SDKSettings.json"))
        try Data("v2".utf8).write(to: sdkSourceV2.appendingPathComponent("SDKSettings.json"))

        let shaV1 = try StreamingHasher.sha256Hex(ofDirectoryAt: sdkSourceV1)
        let shaV2 = try StreamingHasher.sha256Hex(ofDirectoryAt: sdkSourceV2)
        let manager = SDKManager(sdksRootURL: sdksRoot)

        for badID in [".previous", "registry.json", ".hidden-sdk"] {
            let badManifest = SDKManifestInput(
                id: badID,
                name: "Linux Swift",
                platform: "linux",
                version: "6.0",
                targetTriple: "aarch64-unknown-linux-gnu",
                minimumOS: "6.0",
                provenance: "user-imported-open-source",
                expectedSHA256: shaV1,
                compilerPairing: "swift-6.0"
            )
            #expect(throws: RivetWorkbenchError.self) {
                _ = try manager.stageAndInstallImportedSDK(from: sdkSourceV1, manifest: badManifest)
            }
        }

        // Valid v1 -> v2 install -> rollback restores v1 and keeps registry.json synchronized
        let m1 = SDKManifestInput(
            id: "swift-linux-arm64",
            name: "Swift Linux",
            platform: "linux",
            version: "6.0.0",
            targetTriple: "aarch64-unknown-linux-gnu",
            minimumOS: "6.0",
            provenance: "user-imported-open-source",
            expectedSHA256: shaV1,
            compilerPairing: "swift-6.0"
        )
        let m2 = SDKManifestInput(
            id: "swift-linux-arm64",
            name: "Swift Linux",
            platform: "linux",
            version: "6.0.1",
            targetTriple: "aarch64-unknown-linux-gnu",
            minimumOS: "6.0",
            provenance: "user-imported-open-source",
            expectedSHA256: shaV2,
            compilerPairing: "swift-6.0"
        )
        _ = try manager.stageAndInstallImportedSDK(from: sdkSourceV1, manifest: m1)
        _ = try manager.stageAndInstallImportedSDK(from: sdkSourceV2, manifest: m2)
        let rolled = try manager.rollbackToPreviousSDK(id: "swift-linux-arm64")
        #expect(rolled?.version == "6.0.0")
        #expect(rolled?.sha256 == shaV1)

        let discovered = try manager.discoverInstalledSDKs()
        #expect(discovered.count == 1)
        #expect(discovered[0].version == "6.0.0")
        #expect(discovered[0].sha256 == shaV1)
    }
}
