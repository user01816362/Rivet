import Foundation
import RivetCore

/// Metadata describing an immutable APFS-cloned (or copy-fallback) directory checkpoint.
public struct CheckpointRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let projectID: String
    public let label: String
    public let snapshotFolderName: String
    public let createdAt: Date
    public let treeSHA256: String
    public let cloneOutcome: CloneOutcome
    public let fileCount: Int
    public let logicalBytes: UInt64

    public init(
        id: String,
        projectID: String,
        label: String,
        snapshotFolderName: String,
        createdAt: Date,
        treeSHA256: String,
        cloneOutcome: CloneOutcome,
        fileCount: Int,
        logicalBytes: UInt64
    ) {
        self.id = id
        self.projectID = projectID
        self.label = label
        self.snapshotFolderName = snapshotFolderName
        self.createdAt = createdAt
        self.treeSHA256 = treeSHA256
        self.cloneOutcome = cloneOutcome
        self.fileCount = fileCount
        self.logicalBytes = logicalBytes
    }
}

/// Cryptographic proof produced after atomically restoring a checkpoint into a target directory.
public struct RestoreVerificationReceipt: Codable, Hashable, Sendable {
    public let checkpointID: String
    public let expectedTreeSHA256: String
    public let restoredTreeSHA256: String
    public let isByteIdentical: Bool
    public let safetyBackupCheckpointID: String?
    public let restoredAt: Date

    public init(
        checkpointID: String,
        expectedTreeSHA256: String,
        restoredTreeSHA256: String,
        isByteIdentical: Bool,
        safetyBackupCheckpointID: String?,
        restoredAt: Date
    ) {
        self.checkpointID = checkpointID
        self.expectedTreeSHA256 = expectedTreeSHA256
        self.restoredTreeSHA256 = restoredTreeSHA256
        self.isByteIdentical = isByteIdentical
        self.safetyBackupCheckpointID = safetyBackupCheckpointID
        self.restoredAt = restoredAt
    }
}
