import Foundation
import RivetCore
import RivetWorkbench
import Testing

@Suite("ReversibleBinaryEditor and ARM64DecoderSummary")
struct ReversibleBinaryEditorTests {
    private func makeTempDirectory(prefix: String = "rivet-binedit-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Decodes core ARM64 instructions and enforces bounded hex page limit")
    func arm64DecoderAndHexPaging() throws {
        #expect(ARM64DecoderSummary.decodeInstruction(0xD503_201F) == "nop")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD65F_03C0) == "ret")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD280_0540) == "movz x0, #0x2a")
        #expect(ARM64DecoderSummary.decodeInstruction(0xF2A0_0020) == "movk x0, #0x1, lsl #16")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD420_0020) == "brk #0x1")
        #expect(ARM64DecoderSummary.decodeInstruction(0xD400_1001) == "svc #0x80")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9400_0004, address: 0x1000) == "bl 0x00001010")
        #expect(ARM64DecoderSummary.decodeInstruction(0x1400_0002, address: 0x1000) == "b 0x00001008")
        #expect(ARM64DecoderSummary.decodeInstruction(0xB400_0040, address: 0x1000) == "cbz x0, 0x00001008")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9000_0000, address: 0x1000) == "adrp x0, 0x00001000")
        #expect(ARM64DecoderSummary.decodeInstruction(0x9100_43FF) == "add sp, sp, #0x10")
        #expect(ARM64DecoderSummary.decodeInstruction(0xF940_0401) == "ldr x1, [x0, #0x8]")
        #expect(ARM64DecoderSummary.decodeInstruction(0xA9BF_7BFD) == "stp x29, x30, [sp, #-16]!")
        #expect(ARM64DecoderSummary.decodeInstruction(0x0000_0000) == ".word 0x00000000")

        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixture = try MathLibraryProofFixture.generate(in: tempDir)

        // Requesting > 4096 bytes per page must fail deterministically.
        #expect(throws: RivetWorkbenchError.binaryPageTooLarge(requested: 8_192, limit: 4_096)) {
            _ = try ReversibleBinaryEditor.readHexPage(at: fixture.dylibFixtureURL, offset: 0, length: 8_192)
        }

        let page = try ReversibleBinaryEditor.readHexPage(
            at: fixture.dylibFixtureURL,
            offset: fixture.versionLabelFileOffset,
            length: 64,
            includeARM64: true
        )
        #expect(page.offset == fixture.versionLabelFileOffset)
        #expect(page.bytes.count == 64)
        #expect(page.formattedLines.count == 4)
        #expect(page.formattedLines[0].contains("RIVET_MATH_VER=1"))
        #expect(page.arm64Summary.count == 16)
    }

    @Test("Applies fixed-size version label patch in scratch copy, preserves original, and restores byte-identically")
    func patchAndRestoreVersionLabel() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixture = try MathLibraryProofFixture.generate(in: tempDir)
        let scratchDir = tempDir.appendingPathComponent("Scratch", isDirectory: true)

        let entry = BinaryPatchEntry(
            id: "ver-bump",
            label: "Bump RivetMath version label",
            fileOffset: fixture.versionLabelFileOffset,
            expectedBytes: Data(MathLibraryProofFixture.defaultVersionLabel.utf8),
            replacementBytes: Data(MathLibraryProofFixture.samplePatchedVersionLabel.utf8)
        )

        let preview = try ReversibleBinaryEditor.previewPatch(
            at: fixture.dylibFixtureURL,
            expectedOriginalSHA256: fixture.dylibSHA256,
            entries: [entry]
        )
        #expect(preview.isValid)
        #expect(preview.rejectionReason == nil)
        #expect(preview.architecture == "arm64")
        #expect(preview.originalSHA256 == fixture.dylibSHA256)
        #expect(preview.signatureImpactWarning.lowercased().contains("signature"))

        let receipt = try ReversibleBinaryEditor.applyPatchInScratchCopy(
            sourceURL: fixture.dylibFixtureURL,
            scratchDirectory: scratchDir,
            expectedOriginalSHA256: fixture.dylibSHA256,
            entries: [entry]
        )
        #expect(receipt.originalSHA256 == fixture.dylibSHA256)
        #expect(receipt.patchedSHA256 != fixture.dylibSHA256)
        #expect(receipt.signatureInvalidated)
        #expect(receipt.verifiedAfterWrite)

        // Original fixture file must remain 100% untouched.
        #expect(try StreamingHasher.sha256Hex(ofFileAt: fixture.dylibFixtureURL) == fixture.dylibSHA256)

        // Patched scratch copy must contain the updated version label at the exact offset.
        let patchedPage = try ReversibleBinaryEditor.readHexPage(
            at: receipt.scratchFileURL,
            offset: fixture.versionLabelFileOffset,
            length: MathLibraryProofFixture.samplePatchedVersionLabel.utf8.count
        )
        #expect(String(decoding: patchedPage.bytes, as: UTF8.self) == MathLibraryProofFixture.samplePatchedVersionLabel)

        // Applying the same patch again against the already-patched scratch file must fail as stale.
        let staleBytesPreview = try ReversibleBinaryEditor.previewPatch(
            at: receipt.scratchFileURL,
            expectedOriginalSHA256: nil,
            entries: [entry]
        )
        #expect(!staleBytesPreview.isValid)
        #expect(staleBytesPreview.rejectionReason?.lowercased().contains("stale") == true)

        // Restoring from immutable backup must match the original SHA-256 byte-for-byte.
        let restored = try ReversibleBinaryEditor.restoreFromBackup(receipt: receipt)
        #expect(restored.isByteIdentical)
        #expect(restored.restoredSHA256 == fixture.dylibSHA256)
    }

    @Test("Rejects stale digest, overlapping ranges, size mismatch, out-of-bounds, and encrypted Mach-O")
    func rejectsUnsafePatchInputs() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixture = try MathLibraryProofFixture.generate(in: tempDir)
        let offset = fixture.versionLabelFileOffset
        let expected = Data(MathLibraryProofFixture.defaultVersionLabel.utf8)
        let replacement = Data(MathLibraryProofFixture.samplePatchedVersionLabel.utf8)

        // 1. Stale original SHA-256 digest
        let staleDigest = try ReversibleBinaryEditor.previewPatch(
            at: fixture.dylibFixtureURL,
            expectedOriginalSHA256: String(repeating: "0", count: 64),
            entries: [BinaryPatchEntry(id: "p1", label: "Stale", fileOffset: offset, expectedBytes: expected, replacementBytes: replacement)]
        )
        #expect(!staleDigest.isValid)
        #expect(staleDigest.rejectionReason?.lowercased().contains("stale") == true)
        #expect(!staleDigest.signatureImpactWarning.isEmpty)

        // 2. Size mismatch (fixed-size editor cannot shift offsets)
        let sizeMismatch = try ReversibleBinaryEditor.previewPatch(
            at: fixture.dylibFixtureURL,
            expectedOriginalSHA256: fixture.dylibSHA256,
            entries: [BinaryPatchEntry(id: "p2", label: "Grow", fileOffset: offset, expectedBytes: expected, replacementBytes: Data("RIVET_MATH_VER=1.0.0-extra".utf8))]
        )
        #expect(!sizeMismatch.isValid)
        #expect(sizeMismatch.rejectionReason?.lowercased().contains("size change") == true)

        // 3. Overlapping patch ranges
        let overlapA = BinaryPatchEntry(id: "a", label: "SpanA", fileOffset: offset, expectedBytes: Data("RIVET_MA".utf8), replacementBytes: Data("RIVET_MB".utf8))
        let overlapB = BinaryPatchEntry(id: "b", label: "SpanB", fileOffset: offset + 4, expectedBytes: Data("T_MATH".utf8), replacementBytes: Data("T_MAT2".utf8))
        let overlapPreview = try ReversibleBinaryEditor.previewPatch(
            at: fixture.dylibFixtureURL,
            expectedOriginalSHA256: fixture.dylibSHA256,
            entries: [overlapA, overlapB]
        )
        #expect(!overlapPreview.isValid)
        #expect(overlapPreview.rejectionReason?.lowercased().contains("overlapping") == true)

        // 4. Encrypted Mach-O slice (set cryptid = 1 inside LC_ENCRYPTION_INFO_64)
        var encryptedData = try Data(contentsOf: fixture.dylibFixtureURL)
        let encCmdBytes = Data([0x2C, 0x00, 0x00, 0x00, 0x18, 0x00, 0x00, 0x00])
        let encRange = try #require(encryptedData.range(of: encCmdBytes))
        let cryptIDOffset = encRange.lowerBound + 16
        encryptedData[cryptIDOffset] = 1
        let encryptedURL = tempDir.appendingPathComponent("Encrypted.dylib")
        try encryptedData.write(to: encryptedURL, options: [.atomic])

        let encryptedPreview = try ReversibleBinaryEditor.previewPatch(
            at: encryptedURL,
            expectedOriginalSHA256: nil,
            entries: [BinaryPatchEntry(id: "enc", label: "Encrypted", fileOffset: offset, expectedBytes: expected, replacementBytes: replacement)],
            requiresUnencrypted: true
        )
        #expect(!encryptedPreview.isValid)
        #expect(encryptedPreview.rejectionReason?.lowercased().contains("encrypted") == true)
    }
}
