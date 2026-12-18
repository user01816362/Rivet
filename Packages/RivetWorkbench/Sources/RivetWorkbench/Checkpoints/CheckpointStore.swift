import Foundation
import RivetCore

/// APFS-first checkpoint store providing deterministic tree hashing, atomic staging,
/// lock-serialized index updates, retention pruning with protected-snapshot pinning,
/// and byte-identical verified restore.
public struct CheckpointStore: Sendable {
    public let checkpointsRootURL: URL
    public let maxCheckpointsPerProject: Int

    public init(checkpointsRootURL: URL, maxCheckpointsPerProject: Int = 20) {
        self.checkpointsRootURL = checkpointsRootURL
        self.maxCheckpointsPerProject = max(1, maxCheckpointsPerProject)
    }

    /// Creates a new checkpoint snapshot of `sourceDir` for `projectID`.
    /// Stages via `APFSStorageHelper.cloneOrCopy`, verifies tree SHA-256, commits atomically,
    /// and prunes older snapshots while never evicting `protectedSnapshotName`.
    public func createCheckpoint(
        projectID: String,
        sourceDir: URL,
        label: String,
        protectedSnapshotName: String? = nil
    ) throws -> CheckpointRecord {
        try rejectOverlappingStorePath(sourceDir)
        let projectDir = try ensureProjectDirectory(projectID: projectID)
        try verifyDirectoryExists(sourceDir)

        let sourceTreeSHA256 = try StreamingHasher.sha256Hex(ofDirectoryAt: sourceDir)
        let fileCount = CheckpointIndexHelper.countRegularFiles(at: sourceDir)
        let measurement = APFSStorageHelper.measureDirectory(at: sourceDir)
        let nextSequence = try CheckpointIndexHelper.reserveSequenceNumber(in: projectDir)

        let checkpointID = UUID().uuidString.lowercased()
        let createdAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let slug = SafePath.sanitizedSlug(label, fallback: "checkpoint")
        let shortID = String(checkpointID.prefix(8))
        let paddedSeq = CheckpointIndexHelper.zeroPaddedSequence(nextSequence)
        let snapshotFolderName = "cp-\(paddedSeq)-\(slug)-\(shortID)"

        guard SafePath.isSafeSingleComponent(snapshotFolderName) else {
            throw RivetWorkbenchError.checkpointPathInvalid(path: snapshotFolderName)
        }

        let stagingName = ".staging-\(checkpointID)"
        let stagingURL = try SafePath.resolve(relativePath: stagingName, inside: projectDir)
        let finalSnapshotURL = try SafePath.resolve(relativePath: snapshotFolderName, inside: projectDir)

        var movedToFinal = false
        defer {
            if !movedToFinal, FileManager.default.fileExists(atPath: stagingURL.path) {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }

        let cloneOutcome = try APFSStorageHelper.cloneOrCopy(from: sourceDir, to: stagingURL)
        let stagedSHA256 = try StreamingHasher.sha256Hex(ofDirectoryAt: stagingURL)
        guard stagedSHA256 == sourceTreeSHA256 else {
            throw RivetWorkbenchError.checkpointIntegrityMismatch(
                expected: sourceTreeSHA256,
                actual: stagedSHA256
            )
        }

        do {
            try FileManager.default.moveItem(at: stagingURL, to: finalSnapshotURL)
            movedToFinal = true
        } catch {
            throw RivetWorkbenchError.checkpointOperationFailed(
                stage: "checkpoint-commit",
                reason: error.localizedDescription
            )
        }

        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = CheckpointRecord(
            id: checkpointID,
            projectID: projectID,
            label: trimmedLabel.isEmpty ? "Checkpoint" : label,
            snapshotFolderName: snapshotFolderName,
            createdAt: createdAt,
            treeSHA256: sourceTreeSHA256,
            cloneOutcome: cloneOutcome,
            fileCount: fileCount,
            logicalBytes: measurement.logicalBytes
        )

        try CheckpointIndexHelper.withProjectIndexLock(in: projectDir) {
            var existingRecords = CheckpointIndexHelper.loadIndex(in: projectDir)
            existingRecords.append(record)
            let pruned = CheckpointIndexHelper.pruneRecords(
                existingRecords,
                in: projectDir,
                maxCount: maxCheckpointsPerProject,
                newestSnapshotName: snapshotFolderName,
                protectedSnapshotName: protectedSnapshotName
            )
            try CheckpointIndexHelper.saveIndex(pruned, in: projectDir)
        }
        return record
    }

    /// Lists recorded checkpoints for `projectID`, newest first.
    public func listCheckpoints(projectID: String) -> [CheckpointRecord] {
        guard SafePath.isSafeSingleComponent(projectID),
              let projectDir = try? SafePath.resolve(relativePath: projectID, inside: checkpointsRootURL) else {
            return []
        }
        guard FileManager.default.fileExists(atPath: projectDir.path) else {
            return []
        }
        let loaded = (try? CheckpointIndexHelper.withProjectIndexLock(in: projectDir) {
            CheckpointIndexHelper.loadIndex(in: projectDir)
        }) ?? []
        let records = loaded.filter { record in
            guard SafePath.isSafeSingleComponent(record.snapshotFolderName),
                  let snapshotURL = try? SafePath.resolve(
                    relativePath: record.snapshotFolderName,
                    inside: projectDir
                  ) else {
                return false
            }
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: snapshotURL.path, isDirectory: &isDir)
                && isDir.boolValue
        }
        return CheckpointIndexHelper.sortNewestFirst(records)
    }

    /// Atomically restores `record` into `targetDir` with an automatic `"Before Restore"` safety
    /// checkpoint protecting `record.snapshotFolderName`, rollback on swap failure, and a full
    /// post-restore SHA-256 verification proving byte-for-byte identity.
    public func restoreCheckpoint(
        _ record: CheckpointRecord,
        to targetDir: URL
    ) throws -> RestoreVerificationReceipt {
        guard SafePath.isSafeSingleComponent(record.projectID) else {
            throw RivetCoreError.invalidPathComponent(component: record.projectID)
        }
        guard SafePath.isSafeSingleComponent(record.snapshotFolderName) else {
            throw RivetWorkbenchError.checkpointPathInvalid(path: record.snapshotFolderName)
        }

        let projectDir = try SafePath.resolve(relativePath: record.projectID, inside: checkpointsRootURL)
        let snapshotURL = try SafePath.resolve(relativePath: record.snapshotFolderName, inside: projectDir)
        _ = try SafePath.validateInsideRoot(snapshotURL, root: checkpointsRootURL)

        var snapshotIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: snapshotURL.path, isDirectory: &snapshotIsDir),
              snapshotIsDir.boolValue else {
            throw RivetWorkbenchError.checkpointNotFound(id: record.id)
        }

        // Reject BOTH targetDir inside checkpointsRootURL AND checkpointsRootURL inside targetDir
        // so restoring can never destroy or overwrite the checkpoint store itself.
        try rejectOverlappingStorePath(targetDir)

        let snapshotSHA256 = try StreamingHasher.sha256Hex(ofDirectoryAt: snapshotURL)
        guard snapshotSHA256 == record.treeSHA256 else {
            throw RivetWorkbenchError.checkpointIntegrityMismatch(
                expected: record.treeSHA256,
                actual: snapshotSHA256
            )
        }

        var targetIsDir: ObjCBool = false
        let targetExists = FileManager.default.fileExists(atPath: targetDir.path, isDirectory: &targetIsDir)
        if targetExists && !targetIsDir.boolValue {
            throw RivetWorkbenchError.checkpointPathInvalid(path: targetDir.path)
        }

        var safetyBackupID: String?
        if targetExists {
            let safetyRecord = try createCheckpoint(
                projectID: record.projectID,
                sourceDir: targetDir,
                label: "Before Restore",
                protectedSnapshotName: record.snapshotFolderName
            )
            safetyBackupID = safetyRecord.id
        }

        let parentDir = targetDir.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw RivetWorkbenchError.checkpointOperationFailed(
                stage: "restore-prepare",
                reason: error.localizedDescription
            )
        }

        let opID = UUID().uuidString.lowercased()
        let stagedRestoreURL = parentDir.appendingPathComponent(".rivet-restore-stage-\(opID)", isDirectory: true)
        let displacedOriginalURL = parentDir.appendingPathComponent(".rivet-restore-prev-\(opID)", isDirectory: true)

        defer {
            if FileManager.default.fileExists(atPath: stagedRestoreURL.path) {
                try? FileManager.default.removeItem(at: stagedRestoreURL)
            }
        }

        _ = try APFSStorageHelper.cloneOrCopy(from: snapshotURL, to: stagedRestoreURL)
        let stagedHash = try StreamingHasher.sha256Hex(ofDirectoryAt: stagedRestoreURL)
        guard stagedHash == record.treeSHA256 else {
            throw RivetWorkbenchError.checkpointIntegrityMismatch(
                expected: record.treeSHA256,
                actual: stagedHash
            )
        }

        try performAtomicSwapAndVerify(
            stagedRestoreURL: stagedRestoreURL,
            displacedOriginalURL: displacedOriginalURL,
            targetDir: targetDir,
            targetExisted: targetExists,
            expectedHash: record.treeSHA256
        )

        let restoredSHA256 = try StreamingHasher.sha256Hex(ofDirectoryAt: targetDir)
        return RestoreVerificationReceipt(
            checkpointID: record.id,
            expectedTreeSHA256: record.treeSHA256,
            restoredTreeSHA256: restoredSHA256,
            isByteIdentical: restoredSHA256 == record.treeSHA256,
            safetyBackupCheckpointID: safetyBackupID,
            restoredAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        )
    }

    // MARK: - Private Helpers

    private func rejectOverlappingStorePath(_ candidateDir: URL) throws {
        if (try? SafePath.validateInsideRoot(candidateDir, root: checkpointsRootURL)) != nil {
            throw RivetWorkbenchError.checkpointPathInvalid(path: candidateDir.path)
        }
        if (try? SafePath.validateInsideRoot(checkpointsRootURL, root: candidateDir)) != nil {
            throw RivetWorkbenchError.checkpointPathInvalid(path: candidateDir.path)
        }
    }

    private func performAtomicSwapAndVerify(
        stagedRestoreURL: URL,
        displacedOriginalURL: URL,
        targetDir: URL,
        targetExisted: Bool,
        expectedHash: String
    ) throws {
        let fm = FileManager.default
        if targetExisted {
            do {
                try fm.moveItem(at: targetDir, to: displacedOriginalURL)
            } catch {
                throw RivetWorkbenchError.checkpointOperationFailed(
                    stage: "restore-displace",
                    reason: error.localizedDescription
                )
            }

            do {
                try fm.moveItem(at: stagedRestoreURL, to: targetDir)
            } catch {
                try? fm.moveItem(at: displacedOriginalURL, to: targetDir)
                throw RivetWorkbenchError.checkpointOperationFailed(
                    stage: "restore-swap",
                    reason: error.localizedDescription
                )
            }

            let actualHash = try StreamingHasher.sha256Hex(ofDirectoryAt: targetDir)
            if actualHash != expectedHash {
                try? fm.removeItem(at: targetDir)
                try? fm.moveItem(at: displacedOriginalURL, to: targetDir)
                throw RivetWorkbenchError.checkpointIntegrityMismatch(
                    expected: expectedHash,
                    actual: actualHash
                )
            }

            try? fm.removeItem(at: displacedOriginalURL)
        } else {
            do {
                try fm.moveItem(at: stagedRestoreURL, to: targetDir)
            } catch {
                throw RivetWorkbenchError.checkpointOperationFailed(
                    stage: "restore-move",
                    reason: error.localizedDescription
                )
            }

            let actualHash = try StreamingHasher.sha256Hex(ofDirectoryAt: targetDir)
            if actualHash != expectedHash {
                try? fm.removeItem(at: targetDir)
                throw RivetWorkbenchError.checkpointIntegrityMismatch(
                    expected: expectedHash,
                    actual: actualHash
                )
            }
        }
    }

    private func ensureProjectDirectory(projectID: String) throws -> URL {
        guard SafePath.isSafeSingleComponent(projectID) else {
            throw RivetCoreError.invalidPathComponent(component: projectID)
        }
        do {
            try FileManager.default.createDirectory(
                at: checkpointsRootURL,
                withIntermediateDirectories: true
            )
            let projectDir = try SafePath.resolve(relativePath: projectID, inside: checkpointsRootURL)
            try FileManager.default.createDirectory(
                at: projectDir,
                withIntermediateDirectories: true
            )
            return projectDir
        } catch let error as RivetCoreError {
            throw error
        } catch {
            throw RivetWorkbenchError.checkpointOperationFailed(
                stage: "checkpoint-prepare",
                reason: error.localizedDescription
            )
        }
    }

    private func verifyDirectoryExists(_ url: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue else {
            throw RivetWorkbenchError.checkpointPathInvalid(path: url.path)
        }
    }
}
