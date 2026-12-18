import Foundation
import RivetAnalysis
import RivetCore
import RivetWorkbench

extension DeterministicToolExecutor {
    // MARK: - Checkpoint & Diff Tools

    func handleCreateCheckpoint(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let label = arguments["label"] ?? "Checkpoint"
        let sourceRel = arguments["sourcePath"]?.isEmpty == false ? (arguments["sourcePath"] ?? "Source") : "Source"
        let sourceURL = try resolveWorkspacePath(sourceRel, in: context.workspace)

        let record = try context.checkpointStore.createCheckpoint(
            projectID: context.workspace.projectID,
            sourceDir: sourceURL,
            label: label
        )
        return ToolHandlerOutput(
            summary: "Created checkpoint '\(record.label)' (\(record.id.prefix(8)), \(record.fileCount) file(s), \(record.cloneOutcome.rawValue)).",
            structuredJSON: try Self.encodeJSON(record),
            evidenceCoordinates: []
        )
    }

    func handleListCheckpoints(context: ToolExecutionContext) throws -> ToolHandlerOutput {
        struct Payload: Encodable {
            let projectID: String
            let checkpoints: [CheckpointRecord]
        }
        let records = context.checkpointStore.listCheckpoints(projectID: context.workspace.projectID)
        let payload = Payload(projectID: context.workspace.projectID, checkpoints: records)
        return ToolHandlerOutput(
            summary: "Listed \(records.count) checkpoint(s) for project '\(context.workspace.projectID)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleRestoreCheckpoint(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let checkpointID = arguments["checkpointID"] ?? ""
        let targetRel = arguments["targetPath"]?.isEmpty == false ? (arguments["targetPath"] ?? "Source") : "Source"
        let targetURL = try resolveWorkspacePath(targetRel, in: context.workspace)

        let checkpoints = context.checkpointStore.listCheckpoints(projectID: context.workspace.projectID)
        guard let record = checkpoints.first(where: { $0.id == checkpointID }) else {
            throw RivetWorkbenchError.checkpointNotFound(id: checkpointID)
        }

        let receipt = try context.checkpointStore.restoreCheckpoint(record, to: targetURL)
        return ToolHandlerOutput(
            summary: "Restored checkpoint '\(record.label)' to '\(targetRel)' (byte-identical: \(receipt.isByteIdentical)).",
            structuredJSON: try Self.encodeJSON(receipt),
            evidenceCoordinates: []
        )
    }

    func handleComputeDiff(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let filePath = arguments["filePath"] ?? "file.txt"

        let oldText: String
        if let oldRel = arguments["oldPath"], !oldRel.isEmpty {
            let oldURL = try resolveWorkspacePath(oldRel, in: context.workspace)
            let reader = try BoundedFileReader(url: oldURL)
            let data = try reader.readUpTo(offset: 0, maxCount: Int(min(UInt64(1_048_576), reader.fileSize)))
            oldText = String(decoding: data, as: UTF8.self)
        } else {
            oldText = arguments["oldText"] ?? ""
        }

        let newText: String
        if let newRel = arguments["newPath"], !newRel.isEmpty {
            let newURL = try resolveWorkspacePath(newRel, in: context.workspace)
            let reader = try BoundedFileReader(url: newURL)
            let data = try reader.readUpTo(offset: 0, maxCount: Int(min(UInt64(1_048_576), reader.fileSize)))
            newText = String(decoding: data, as: UTF8.self)
        } else {
            newText = arguments["newText"] ?? ""
        }

        let summary = UnifiedDiffEngine.computeDiff(
            oldText: oldText,
            newText: newText,
            filePath: filePath
        )
        return ToolHandlerOutput(
            summary: "Computed diff for '\(filePath)': +\(summary.addedLines) / -\(summary.removedLines) line(s).",
            structuredJSON: try Self.encodeJSON(summary),
            evidenceCoordinates: []
        )
    }

    func handleApplySourceEdit(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct EditPayload: Encodable {
            let relativePath: String
            let originalSHA256: String
            let updatedSHA256: String
            let diff: FileDiffSummary
        }

        let rel = arguments["relativePath"] ?? ""
        let newContent = arguments["newContent"] ?? ""
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)

        let existingText: String
        let originalSHA256: String
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let reader = try BoundedFileReader(url: fileURL)
            let data = try reader.readUpTo(offset: 0, maxCount: Int(min(UInt64(1_048_576), reader.fileSize)))
            existingText = String(decoding: data, as: UTF8.self)
            originalSHA256 = try StreamingHasher.sha256Hex(ofFileAt: fileURL)
        } else {
            existingText = ""
            originalSHA256 = StreamingHasher.sha256Hex(of: Data())
        }

        if let expected = arguments["expectedSHA256"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expected.isEmpty,
           expected.lowercased() != originalSHA256.lowercased() {
            throw RivetWorkbenchError.binaryPatchRejected(
                reason: "Stale source edit rejected for '\(rel)': expected SHA-256 \(expected.lowercased()), observed \(originalSHA256)."
            )
        }

        let diff = UnifiedDiffEngine.computeDiff(
            oldText: existingText,
            newText: newContent,
            filePath: rel
        )

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(newContent.utf8).write(to: fileURL, options: [.atomic])
        let updatedSHA256 = try StreamingHasher.sha256Hex(ofFileAt: fileURL)

        let payload = EditPayload(
            relativePath: rel,
            originalSHA256: originalSHA256,
            updatedSHA256: updatedSHA256,
            diff: diff
        )
        let coord = EvidenceCoordinate(
            artifactDigest: updatedSHA256,
            relativePath: rel,
            sourceLine: 1,
            certainty: .observed
        )
        return ToolHandlerOutput(
            summary: "Applied source edit to '\(rel)' (+\(diff.addedLines)/-\(diff.removedLines) lines).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: [coord]
        )
    }

    // MARK: - Binary Inspection & Reversible Scratch Patching Tools

    func handleHexPage(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let rel = arguments["relativePath"] ?? ""
        let offset = UInt64(arguments["offset"] ?? "") ?? 0
        let length = Int(arguments["length"] ?? "") ?? 256
        let includeARM64 = arguments["includeARM64"]?.lowercased() == "true"

        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let digest = try StreamingHasher.sha256Hex(ofFileAt: fileURL)
        let page = try ReversibleBinaryEditor.readHexPage(
            at: fileURL,
            offset: offset,
            length: length,
            includeARM64: includeARM64
        )
        let coord = EvidenceCoordinate(
            artifactDigest: digest,
            relativePath: rel,
            fileOffset: offset,
            certainty: .observed
        )
        return ToolHandlerOutput(
            summary: "Read \(page.bytes.count)-byte hex page from '\(rel)' at offset 0x\(String(offset, radix: 16)).",
            structuredJSON: try Self.encodeJSON(page),
            evidenceCoordinates: [coord]
        )
    }

    func handlePatchPreview(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let rel = arguments["relativePath"] ?? ""
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let entry = try parseSinglePatchEntry(arguments: arguments, toolName: "workbench.patch_preview")

        let preview = try ReversibleBinaryEditor.previewPatch(
            at: fileURL,
            expectedOriginalSHA256: arguments["expectedSHA256"],
            entries: [entry],
            requiresUnencrypted: true
        )
        let coord = EvidenceCoordinate(
            artifactDigest: preview.originalSHA256,
            relativePath: rel,
            architecture: preview.architecture,
            fileOffset: entry.fileOffset,
            certainty: .observed
        )
        let summary = preview.isValid
            ? "Patch preview valid for '\(rel)' at 0x\(String(entry.fileOffset, radix: 16))."
            : "Patch preview rejected for '\(rel)': \(preview.rejectionReason ?? "invalid")."
        return ToolHandlerOutput(
            summary: summary,
            structuredJSON: try Self.encodeJSON(preview),
            evidenceCoordinates: [coord]
        )
    }

    func handlePatchApplyScratch(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let sourceRel = arguments["sourcePath"] ?? ""
        let scratchRel = arguments["scratchDir"] ?? "Changes/BinaryScratch"
        let sourceURL = try resolveWorkspacePath(sourceRel, in: context.workspace)
        let scratchDirURL = try resolveWorkspacePath(scratchRel, in: context.workspace)
        let entry = try parseSinglePatchEntry(arguments: arguments, toolName: "workbench.patch_apply_scratch")

        let receipt = try ReversibleBinaryEditor.applyPatchInScratchCopy(
            sourceURL: sourceURL,
            scratchDirectory: scratchDirURL,
            expectedOriginalSHA256: arguments["expectedSHA256"],
            entries: [entry]
        )
        let coord = EvidenceCoordinate(
            artifactDigest: receipt.patchedSHA256,
            relativePath: scratchRel,
            fileOffset: entry.fileOffset,
            certainty: .observed
        )
        return ToolHandlerOutput(
            summary: "Applied reversible binary patch in scratch copy '\(receipt.scratchFileURL.lastPathComponent)' (original preserved, backup created).",
            structuredJSON: try Self.encodeJSON(receipt),
            evidenceCoordinates: [coord]
        )
    }

    func handlePatchRestore(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct RestorePayload: Encodable {
            let scratchPath: String
            let restoredSHA256: String
            let isByteIdentical: Bool
        }

        let scratchRel = arguments["scratchPath"] ?? ""
        let backupRel = arguments["backupPath"] ?? ""
        let originalSHA256 = arguments["originalSHA256"] ?? ""

        let scratchURL = try resolveWorkspacePath(scratchRel, in: context.workspace)
        let backupURL = try resolveWorkspacePath(backupRel, in: context.workspace)
        let receipt = BinaryPatchReceipt(
            scratchFileURL: scratchURL,
            backupFileURL: backupURL,
            originalSHA256: originalSHA256,
            patchedSHA256: "",
            appliedEntries: [],
            signatureInvalidated: true,
            verifiedAfterWrite: true
        )
        let result = try ReversibleBinaryEditor.restoreFromBackup(receipt: receipt)
        let payload = RestorePayload(
            scratchPath: scratchRel,
            restoredSHA256: result.restoredSHA256,
            isByteIdentical: result.isByteIdentical
        )
        return ToolHandlerOutput(
            summary: "Restored '\(scratchRel)' from backup (byte-identical: \(result.isByteIdentical)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    // MARK: - Workbench State, Surgical Source Patching & Binary Search

    func handleWorkbenchGetState(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        let snapshot: WorkbenchStateSnapshot
        if let bridge = context.appBridge {
            snapshot = await bridge.workbenchStateSnapshot()
        } else {
            let checkpoints = context.checkpointStore.listCheckpoints(projectID: context.workspace.projectID)
            let sdks = (try? context.sdkManager?.discoverInstalledSDKs()) ?? context.installedSDKs
            let repo = RivetLocalGitRepository(rootURL: context.workspace.url(for: .source))
            let gitStatus = try? repo.status()
            let gitBranches = (try? repo.branches()) ?? []
            snapshot = WorkbenchStateSnapshot(
                projectID: context.workspace.projectID,
                checkpointCount: checkpoints.count,
                installedSDKCount: sdks.count,
                gitStatus: gitStatus,
                gitBranchCount: gitBranches.count
            )
        }
        return ToolHandlerOutput(
            summary: "Workbench state: \(snapshot.checkpointCount) checkpoint(s), \(snapshot.installedSDKCount) SDK(s), gitBranch=\(snapshot.gitStatus?.currentBranch ?? "none").",
            structuredJSON: try Self.encodeJSON(snapshot),
            evidenceCoordinates: []
        )
    }

    func handlePatchSourceText(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct SourcePatchPayload: Encodable {
            let relativePath: String
            let originalSHA256: String
            let updatedSHA256: String
            let appliedCount: Int
            let diff: FileDiffSummary
        }

        let rel = arguments["relativePath"] ?? ""
        let oldText = arguments["oldText"] ?? ""
        let newText = arguments["newText"] ?? ""
        let replaceAll = arguments["replaceAll"]?.lowercased() == "true"
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)

        let result = try SourcePatchEditor.applyEdits(
            to: fileURL,
            inside: context.workspace.rootURL,
            expectedSHA256: arguments["expectedSHA256"],
            edits: [SourceTextEdit(oldText: oldText, newText: newText, replaceAll: replaceAll)]
        )
        let payload = SourcePatchPayload(
            relativePath: rel,
            originalSHA256: result.originalSHA256,
            updatedSHA256: result.updatedSHA256,
            appliedCount: result.appliedCount,
            diff: result.diff
        )
        let coord = EvidenceCoordinate(
            artifactDigest: result.updatedSHA256,
            relativePath: rel,
            sourceLine: 1,
            certainty: .observed
        )
        return ToolHandlerOutput(
            summary: "Patched '\(rel)' (\(result.appliedCount) replacement(s), +\(result.diff.addedLines)/-\(result.diff.removedLines) lines).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: [coord]
        )
    }

    func handleFindBinaryBytes(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct BytesMatchPayload: Encodable {
            let relativePath: String
            let matchCount: Int
            let offsets: [UInt64]
        }

        let rel = arguments["relativePath"] ?? ""
        let maxMatches = min(500, max(1, Int(arguments["maxMatches"] ?? "") ?? 50))
        let patternData = try Self.parseHexData(
            arguments["hexPattern"] ?? "",
            fieldName: "hexPattern",
            toolName: "workbench.find_binary_bytes"
        )
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let digest = try StreamingHasher.sha256Hex(ofFileAt: fileURL)
        let offsets = try ReversibleBinaryEditor.findBytes(in: fileURL, pattern: patternData, maxMatches: maxMatches)
        let coords = offsets.prefix(20).map { off in
            EvidenceCoordinate(artifactDigest: digest, relativePath: rel, fileOffset: off, certainty: .observed)
        }
        let payload = BytesMatchPayload(relativePath: rel, matchCount: offsets.count, offsets: offsets)
        return ToolHandlerOutput(
            summary: "Found \(offsets.count) binary byte match(es) in '\(rel)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: coords
        )
    }

    // MARK: - Private Patch Entry Parser

    private func parseSinglePatchEntry(
        arguments: [String: String],
        toolName: String
    ) throws -> BinaryPatchEntry {
        guard let rawOffset = arguments["fileOffset"], let offset = UInt64(rawOffset) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: toolName,
                reason: "fileOffset must be an unsigned integer."
            )
        }
        let expected = try Self.parseHexData(arguments["expectedHex"] ?? "", fieldName: "expectedHex", toolName: toolName)
        let replacement = try Self.parseHexData(arguments["replacementHex"] ?? "", fieldName: "replacementHex", toolName: toolName)
        let label = arguments["label"]?.isEmpty == false ? (arguments["label"] ?? "patch") : "patch"
        return BinaryPatchEntry(
            id: UUID().uuidString.lowercased(),
            label: label,
            fileOffset: offset,
            expectedBytes: expected,
            replacementBytes: replacement
        )
    }
}
