import Darwin
import Foundation
import RivetAnalysis
import RivetCore
import RivetWorkbench

/// Authorized owned-project ARM64 binary patch presets with fixed little-endian machine code.
public enum ARM64PatchPreset: String, CaseIterable, Codable, Hashable, Sendable {
    case nop
    case ret
    case return0 = "return_0"
    case return1 = "return_1"

    public var replacementBytes: Data {
        switch self {
        case .nop:
            return Data([0x1F, 0x20, 0x03, 0xD5])
        case .ret:
            return Data([0xC0, 0x03, 0x5F, 0xD6])
        case .return0:
            return Data([0x00, 0x00, 0x80, 0xD2, 0xC0, 0x03, 0x5F, 0xD6])
        case .return1:
            return Data([0x20, 0x00, 0x80, 0xD2, 0xC0, 0x03, 0x5F, 0xD6])
        }
    }

    public var replacementHex: String {
        replacementBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public var disassemblySummary: String {
        switch self {
        case .nop: return "nop"
        case .ret: return "ret"
        case .return0: return "mov x0, #0; ret"
        case .return1: return "mov x0, #1; ret"
        }
    }
}

extension DeterministicToolExecutor {
    func handleWorkbenchARM64PatchPreset(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct PresetPatchPayload: Encodable {
            let relativePath: String
            let preset: String
            let disassembly: String
            let fileOffset: UInt64
            let expectedHex: String
            let replacementHex: String
            let dryRun: Bool
            let applied: Bool
            let originalSHA256: String
            let patchedSHA256: String?
            let verifiedLCUUID: String?
            let checkpointID: String?
            let checkpointTargetPath: String?
            let signatureImpactWarning: String
        }

        let rel = arguments["relativePath"] ?? ""
        let normalizedRel = PermissionPolicyEngine.normalizeRelativePath(rel)
        let lowerRel = normalizedRel.lowercased()
        if lowerRel == "originals" || lowerRel.hasPrefix("originals/") {
            throw RivetWorkbenchError.binaryPatchRejected(
                reason: "Refused 'workbench.arm64_patch_preset' targeting '\(rel)': Originals/ is strictly immutable."
            )
        }

        guard let rawPreset = arguments["preset"], let preset = ARM64PatchPreset(rawValue: rawPreset) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "workbench.arm64_patch_preset",
                reason: "Parameter 'preset' must be one of: nop, ret, return_0, return_1."
            )
        }
        guard let rawOffset = arguments["fileOffset"], let fileOffset = UInt64(rawOffset) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "workbench.arm64_patch_preset",
                reason: "Parameter 'fileOffset' must be an unsigned integer."
            )
        }
        guard fileOffset.isMultiple(of: 4) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "workbench.arm64_patch_preset",
                reason: "ARM64 instruction patch offset 0x\(String(fileOffset, radix: 16)) must be 4-byte aligned."
            )
        }

        let expectedBytes = try Self.parseHexData(
            arguments["expected_hex"] ?? "",
            fieldName: "expected_hex",
            toolName: "workbench.arm64_patch_preset"
        )
        let replacementBytes = preset.replacementBytes
        guard expectedBytes.count == replacementBytes.count else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "workbench.arm64_patch_preset",
                reason: "Preset '\(preset.rawValue)' requires exactly \(replacementBytes.count) bytes in 'expected_hex', received \(expectedBytes.count) bytes."
            )
        }

        let dryRun = (arguments["dry_run"]?.lowercased() ?? "true") != "false"
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)

        var verifiedUUID: String?
        if let rawExpectedUUID = arguments["expected_lc_uuid"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawExpectedUUID.isEmpty {
            verifiedUUID = try verifyMachOLCUUID(
                at: fileURL,
                relativePath: rel,
                expectedUUID: rawExpectedUUID
            )
        }

        let label = arguments["label"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLabel = (label?.isEmpty == false) ? (label ?? "arm64-\(preset.rawValue)") : "arm64-\(preset.rawValue)"

        let entry = BinaryPatchEntry(
            id: UUID().uuidString.lowercased(),
            label: effectiveLabel,
            fileOffset: fileOffset,
            expectedBytes: expectedBytes,
            replacementBytes: replacementBytes
        )
        let preview = try ReversibleBinaryEditor.previewPatch(
            at: fileURL,
            expectedOriginalSHA256: nil,
            entries: [entry],
            requiresUnencrypted: true
        )
        guard preview.isValid else {
            throw RivetWorkbenchError.binaryPatchRejected(
                reason: preview.rejectionReason ?? "ARM64 preset patch validation failed."
            )
        }

        let formattedExpectedHex = expectedBytes.map { String(format: "%02X", $0) }.joined(separator: " ")

        if dryRun {
            let payload = PresetPatchPayload(
                relativePath: normalizedRel,
                preset: preset.rawValue,
                disassembly: preset.disassemblySummary,
                fileOffset: fileOffset,
                expectedHex: formattedExpectedHex,
                replacementHex: preset.replacementHex,
                dryRun: true,
                applied: false,
                originalSHA256: preview.originalSHA256,
                patchedSHA256: nil,
                verifiedLCUUID: verifiedUUID,
                checkpointID: nil,
                checkpointTargetPath: nil,
                signatureImpactWarning: preview.signatureImpactWarning
            )
            let coord = EvidenceCoordinate(
                artifactDigest: preview.originalSHA256,
                relativePath: normalizedRel,
                architecture: preview.architecture,
                fileOffset: fileOffset,
                certainty: .observed
            )
            return ToolHandlerOutput(
                summary: "Dry-run preview valid for ARM64 preset '\(preset.rawValue)' (\(preset.disassemblySummary)) on '\(normalizedRel)' at 0x\(String(fileOffset, radix: 16)); no bytes modified.",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: [coord]
            )
        }

        let (checkpoint, checkpointTargetRel) = try createPrePatchCheckpoint(
            forFileAt: fileURL,
            relativePath: normalizedRel,
            label: "Pre-ARM64-\(preset.rawValue)-\(fileURL.lastPathComponent)",
            context: context
        )

        try applyAtomicInPlacePatch(fileURL: fileURL, offset: fileOffset, replacementBytes: replacementBytes)

        let postReader = try BoundedFileReader(url: fileURL)
        let verifiedBytes = try postReader.readData(offset: fileOffset, count: replacementBytes.count)
        guard verifiedBytes == replacementBytes else {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "arm64-preset-post-verify",
                reason: "Post-write verification mismatch at 0x\(String(fileOffset, radix: 16))."
            )
        }
        let patchedSHA256 = try StreamingHasher.sha256Hex(ofFileAt: fileURL)

        let payload = PresetPatchPayload(
            relativePath: normalizedRel,
            preset: preset.rawValue,
            disassembly: preset.disassemblySummary,
            fileOffset: fileOffset,
            expectedHex: formattedExpectedHex,
            replacementHex: preset.replacementHex,
            dryRun: false,
            applied: true,
            originalSHA256: preview.originalSHA256,
            patchedSHA256: patchedSHA256,
            verifiedLCUUID: verifiedUUID,
            checkpointID: checkpoint.id,
            checkpointTargetPath: checkpointTargetRel,
            signatureImpactWarning: preview.signatureImpactWarning
        )
        let coord = EvidenceCoordinate(
            artifactDigest: patchedSHA256,
            relativePath: normalizedRel,
            architecture: preview.architecture,
            fileOffset: fileOffset,
            certainty: .observed
        )
        return ToolHandlerOutput(
            summary: "Applied ARM64 preset '\(preset.rawValue)' (\(preset.disassemblySummary)) to '\(normalizedRel)' at 0x\(String(fileOffset, radix: 16)) with pre-patch checkpoint \(checkpoint.id.prefix(8)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: [coord]
        )
    }

    // MARK: - Private ARM64 Patch Helpers

    private func verifyMachOLCUUID(
        at fileURL: URL,
        relativePath: String,
        expectedUUID: String
    ) throws -> String {
        let reader = try BoundedFileReader(url: fileURL)
        let report = try MachOBinaryParser.parse(reader: reader, relativePath: relativePath)
        let targetNorm = normalizeUUIDString(expectedUUID)
        for slice in report.slices {
            if let sliceUUID = slice.uuid, normalizeUUIDString(sliceUUID) == targetNorm {
                return sliceUUID
            }
        }
        let found = report.slices.compactMap(\.uuid)
        let foundDesc = found.isEmpty ? "none" : found.joined(separator: ", ")
        throw RivetWorkbenchError.binaryPatchRejected(
            reason: "Mach-O LC_UUID mismatch for '\(relativePath)': expected '\(expectedUUID)', observed [\(foundDesc)]."
        )
    }

    private func normalizeUUIDString(_ raw: String) -> String {
        raw.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func createPrePatchCheckpoint(
        forFileAt fileURL: URL,
        relativePath: String,
        label: String,
        context: ToolExecutionContext
    ) throws -> (CheckpointRecord, String) {
        let parentDir = fileURL.deletingLastPathComponent()
        let checkpointsRoot = context.checkpointStore.checkpointsRootURL
        let overlapsStore = (try? SafePath.validateInsideRoot(parentDir, root: checkpointsRoot)) != nil
            || (try? SafePath.validateInsideRoot(checkpointsRoot, root: parentDir)) != nil

        let parentComponents = relativePath.split(separator: "/").dropLast()
        let parentRel = parentComponents.isEmpty ? "." : parentComponents.joined(separator: "/")

        if !overlapsStore && parentRel != "." {
            let record = try context.checkpointStore.createCheckpoint(
                projectID: context.workspace.projectID,
                sourceDir: parentDir,
                label: label
            )
            return (record, parentRel)
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-arm64-cp-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let stagedFile = stagingDir.appendingPathComponent(fileURL.lastPathComponent, isDirectory: false)
        _ = try APFSStorageHelper.cloneOrCopy(from: fileURL, to: stagedFile)
        let record = try context.checkpointStore.createCheckpoint(
            projectID: context.workspace.projectID,
            sourceDir: stagingDir,
            label: label
        )
        return (record, parentRel)
    }

    private func applyAtomicInPlacePatch(
        fileURL: URL,
        offset: UInt64,
        replacementBytes: Data
    ) throws {
        let parentDir = fileURL.deletingLastPathComponent()
        let tempURL = parentDir.appendingPathComponent(
            ".\(fileURL.lastPathComponent).arm64tmp-\(UUID().uuidString.lowercased().prefix(8))",
            isDirectory: false
        )
        var replaced = false
        defer {
            if !replaced, FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        _ = try APFSStorageHelper.cloneOrCopy(from: fileURL, to: tempURL)
        _ = tempURL.path.withCString { Darwin.chmod($0, mode_t(0o644)) }

        let fd = tempURL.path.withCString { Darwin.open($0, O_RDWR | O_CLOEXEC) }
        guard fd >= 0 else {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "arm64-preset-open",
                reason: "open() failed with errno \(errno)"
            )
        }
        defer { Darwin.close(fd) }

        let normalized = Data(replacementBytes)
        let (endOffset, overflow) = offset.addingReportingOverflow(UInt64(normalized.count))
        guard !overflow, endOffset <= UInt64(Int64.max) else {
            throw RivetCoreError.arithmeticOverflow(context: "arm64 preset pwrite offset")
        }

        var written = 0
        try normalized.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while written < normalized.count {
                let rc = Darwin.pwrite(fd, base.advanced(by: written), normalized.count - written, off_t(offset) + off_t(written))
                if rc < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    throw RivetWorkbenchError.binaryIOFailed(
                        stage: "arm64-preset-write",
                        reason: "pwrite() failed with errno \(err)"
                    )
                }
                if rc == 0 {
                    throw RivetWorkbenchError.binaryIOFailed(
                        stage: "arm64-preset-write",
                        reason: "pwrite() wrote 0 bytes."
                    )
                }
                written += rc
            }
        }
        if Darwin.fsync(fd) != 0 {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "arm64-preset-fsync",
                reason: "fsync() failed with errno \(errno)"
            )
        }

        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
        replaced = true
    }
}
