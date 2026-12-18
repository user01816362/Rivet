import Foundation
import RivetCore
import RivetWorkbench

extension InspectorViewModel {
    // MARK: - Hex Viewer & Reversible Scratch Binary Patching

    /// Reads a bounded hex page (max 4,096 bytes) via `ReversibleBinaryEditor.readHexPage`.
    func loadHexPage(
        relativePath: String? = nil,
        offset: UInt64? = nil,
        length: Int = 256
    ) async {
        guard let layout = boundLayout else { return }
        let targetRel = relativePath ?? hexRelativePath
        guard !targetRel.isEmpty else { return }
        let targetOffset = offset ?? hexOffset
        let includeARM64 = hexIncludeARM64

        hexRelativePath = targetRel
        hexOffset = targetOffset

        do {
            let page = try await Task.detached(priority: .userInitiated) {
                let fileURL = try SafePath.resolve(relativePath: targetRel, inside: layout.rootURL)
                return try ReversibleBinaryEditor.readHexPage(
                    at: fileURL,
                    offset: targetOffset,
                    length: min(max(16, length), ReversibleBinaryEditor.maxHexPageBytes),
                    includeARM64: includeARM64
                )
            }.value
            hexPage = page
            lastError = nil
        } catch {
            hexPage = nil
            lastError = error.localizedDescription
        }
    }

    /// Advances the hex viewer by one 256-byte page safely without overflow.
    func pageHexForward(step: UInt64 = 256) async {
        guard let totalSize = hexPage?.totalFileSize, totalSize > 0 else { return }
        let (candidate, overflow) = hexOffset.addingReportingOverflow(step)
        let nextOffset = (overflow || candidate >= totalSize) ? hexOffset : candidate
        await loadHexPage(offset: nextOffset)
    }

    /// Moves the hex viewer backward by one 256-byte page safely without underflow.
    func pageHexBackward(step: UInt64 = 256) async {
        let nextOffset = hexOffset >= step ? (hexOffset - step) : 0
        await loadHexPage(offset: nextOffset)
    }

    /// Dry-run validates a fixed-size version label patch against the currently inspected binary.
    func previewFixedSizeVersionPatch() async {
        guard let layout = boundLayout, !hexRelativePath.isEmpty else {
            lastError = "Select a binary file (or generate the RivetMath proof dylib) before previewing a patch."
            return
        }
        let targetRel = hexRelativePath
        let replacementLabel = patchVersionLabel
        let knownBundle = mathFixtureBundle

        do {
            let preview = try await Task.detached(priority: .userInitiated) {
                let fileURL = try SafePath.resolve(relativePath: targetRel, inside: layout.rootURL)
                let entry = try Self.makeVersionLabelPatchEntry(
                    fileURL: fileURL,
                    replacementLabel: replacementLabel,
                    knownBundle: knownBundle
                )
                return try ReversibleBinaryEditor.previewPatch(
                    at: fileURL,
                    expectedOriginalSHA256: nil,
                    entries: [entry],
                    requiresUnencrypted: true
                )
            }.value

            patchPreview = preview
            lastPatchRestoreMessage = nil
            lastError = preview.isValid ? nil : preview.rejectionReason
        } catch {
            patchPreview = nil
            lastError = error.localizedDescription
        }
    }

    /// Applies a validated fixed-size patch strictly in a scratch copy under `Changes/BinaryScratch`,
    /// preserving an immutable `.rivet_backup` and leaving originals completely untouched.
    func applyScratchBinaryPatch() async {
        guard let layout = boundLayout, !hexRelativePath.isEmpty else { return }
        let targetRel = hexRelativePath
        let replacementLabel = patchVersionLabel
        let knownBundle = mathFixtureBundle

        do {
            let receipt = try await Task.detached(priority: .userInitiated) {
                let sourceURL = try SafePath.resolve(relativePath: targetRel, inside: layout.rootURL)
                let scratchDir = try SafePath.resolve(
                    relativePath: "\(WorkspaceFolder.changes.rawValue)/BinaryScratch",
                    inside: layout.rootURL
                )
                let entry = try Self.makeVersionLabelPatchEntry(
                    fileURL: sourceURL,
                    replacementLabel: replacementLabel,
                    knownBundle: knownBundle
                )
                return try ReversibleBinaryEditor.applyPatchInScratchCopy(
                    sourceURL: sourceURL,
                    scratchDirectory: scratchDir,
                    expectedOriginalSHA256: nil,
                    entries: [entry]
                )
            }.value

            lastPatchReceipt = receipt
            lastPatchRestoreMessage = nil
            lastStatusMessage = "Patched scratch copy verified (SHA-256 \(receipt.patchedSHA256.prefix(12))). Original untouched."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Restores the patched scratch binary from its immutable `.rivet_backup` and verifies SHA-256 identity.
    func restoreLastBinaryPatch() async {
        guard let receipt = lastPatchReceipt else { return }
        do {
            let restored = try await Task.detached(priority: .userInitiated) {
                try ReversibleBinaryEditor.restoreFromBackup(receipt: receipt)
            }.value
            lastPatchRestoreMessage = restored.isByteIdentical
                ? "Restored byte-identical original (SHA-256 \(restored.restoredSHA256.prefix(12)))."
                : "Restored SHA-256 \(restored.restoredSHA256.prefix(12)) did not match original."
            lastStatusMessage = lastPatchRestoreMessage
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Build Preflight, SDK Manager & Math Library Proof Fixture

    /// Discovers verified SDKs currently installed inside Rivet's Application Support SDK registry.
    func refreshInstalledSDKs() async {
        let manager = sdkManager
        let discovered = await Task.detached(priority: .utility) {
            (try? manager.discoverInstalledSDKs()) ?? []
        }.value
        installedSDKs = discovered
    }

    /// Rolls back an installed SDK slot to its retained `.previous` copy.
    func rollbackSDK(id: String) async {
        let manager = sdkManager
        do {
            let restored = try await Task.detached(priority: .userInitiated) {
                try manager.rollbackToPreviousSDK(id: id)
            }.value
            await refreshInstalledSDKs()
            if let restored {
                lastStatusMessage = "Rolled back SDK '\(restored.name)' to version \(restored.version)."
            } else {
                lastStatusMessage = "No previous retained copy found for SDK '\(id)'."
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Evaluates honest toolchain, SDK, target-platform, and execution-location prerequisites without faking builds.
    func runBuildPreflight() async {
        await refreshInstalledSDKs()
        let result = BuildPipelineEngine.preflightPlan(
            for: buildSpec,
            installedSDKs: installedSDKs,
            hasLocalCompilerToolchain: false
        )
        lastBuildResult = result
        lastStatusMessage = "Completed build preflight for \(buildSpec.targetKind.rawValue) (\(buildSpec.targetTriple))."
        lastError = nil
    }

    /// Generates Milestone 4's owned **RivetMath** proof workspace and Mach-O `.dylib` fixture
    /// containing `"RIVET_MATH_VER=1.0.0"` in `__DATA,__const`.
    func generateMathLibraryProofFixture() async {
        guard let layout = boundLayout else { return }
        do {
            let bundle = try await Task.detached(priority: .userInitiated) {
                let destDir = try SafePath.resolve(
                    relativePath: "\(WorkspaceFolder.builds.rawValue)/MathProof",
                    inside: layout.rootURL
                )
                return try MathLibraryProofFixture.generate(in: destDir)
            }.value
            mathFixtureBundle = bundle
            mathFixtureGenerated = true
            patchVersionLabel = MathLibraryProofFixture.samplePatchedVersionLabel
            let relDylib = "Builds/MathProof/Builds/libRivetMath.dylib"
            await loadHexPage(relativePath: relDylib, offset: bundle.versionLabelFileOffset)
            lastStatusMessage = "Generated RivetMath proof dylib (SHA-256 \(bundle.dylibSHA256.prefix(12))) at offset 0x\(String(bundle.versionLabelFileOffset, radix: 16))."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Parses Swift/Clang compiler diagnostics from raw log output.
    func parseCompilerDiagnostics(log: String) -> [CompilerDiagnostic] {
        BuildPipelineEngine.parseCompilerDiagnostics(from: log)
    }

    // MARK: - Private Nonisolated Helpers

    private nonisolated static func makeVersionLabelPatchEntry(
        fileURL: URL,
        replacementLabel: String,
        knownBundle: MathLibraryFixtureBundle?
    ) throws -> BinaryPatchEntry {
        let replacementBytes = Data(replacementLabel.utf8)

        if let knownBundle,
           knownBundle.dylibFixtureURL.standardizedFileURL.path == fileURL.standardizedFileURL.path {
            let expected = Data(knownBundle.versionLabel.utf8)
            return BinaryPatchEntry(
                id: "version-label",
                label: "Fixed-size version label (__DATA,__const)",
                fileOffset: knownBundle.versionLabelFileOffset,
                expectedBytes: expected,
                replacementBytes: replacementBytes
            )
        }

        let reader = try BoundedFileReader(url: fileURL)
        let probeSize = Int(min(reader.fileSize, 131_072))
        let probeData = Data(try reader.readUpTo(offset: 0, maxCount: probeSize))
        let prefixes = ["RIVET_MATH_VER=", "ATLAS_VER="]

        for prefix in prefixes {
            let needle = Data(prefix.utf8)
            if let foundRange = probeData.range(of: needle) {
                let startOffset = probeData.distance(from: probeData.startIndex, to: foundRange.lowerBound)
                var endOffset = startOffset
                let bytes = Array(probeData)
                while endOffset < bytes.count, bytes[endOffset] >= 0x20, bytes[endOffset] <= 0x7E {
                    endOffset += 1
                }
                let expectedLength = max(needle.count, endOffset - startOffset)
                let expectedSlice = Data(bytes[startOffset..<(startOffset + expectedLength)])
                return BinaryPatchEntry(
                    id: "version-label",
                    label: "Fixed-size version label (\(prefix)...)",
                    fileOffset: UInt64(startOffset),
                    expectedBytes: expectedSlice,
                    replacementBytes: replacementBytes
                )
            }
        }

        let fallbackCount = max(1, min(replacementBytes.count, probeData.count))
        let expected = Data(probeData.prefix(fallbackCount))
        return BinaryPatchEntry(
            id: "raw-offset-patch",
            label: "Bytes at 0x0",
            fileOffset: 0,
            expectedBytes: expected,
            replacementBytes: replacementBytes
        )
    }
}
