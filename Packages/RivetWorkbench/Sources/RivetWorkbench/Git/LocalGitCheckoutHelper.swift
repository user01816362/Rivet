import Foundation
import RivetCore

/// Transactional working-tree staging and rollback helper for `RivetLocalGitRepository.checkoutSnapshot`.
/// Stages all target blobs and snapshots existing working-tree files before mutating any workspace file,
/// restoring the exact prior working tree and `HEAD` if any mid-loop I/O error occurs.
enum LocalGitCheckoutHelper {
    struct VerifiedBlobEntry: Sendable {
        let relativePath: String
        let destinationURL: URL
        let blobURL: URL
    }

    static func performTransactionalCheckout(
        verifiedBlobs: [VerifiedBlobEntry],
        existingWorkingPaths: [String],
        rootURL: URL,
        rivetDirURL: URL,
        headFileURL: URL,
        targetCommitID: String,
        clearIndex: () throws -> Void
    ) throws {
        let fm = FileManager.default
        let txID = UUID().uuidString.lowercased()
        let stageRoot = try SafePath.resolve(relativePath: ".checkout-stage-\(txID)", inside: rivetDirURL)
        let backupRoot = try SafePath.resolve(relativePath: ".checkout-backup-\(txID)", inside: rivetDirURL)

        try fm.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        defer {
            if fm.fileExists(atPath: stageRoot.path) { try? fm.removeItem(at: stageRoot) }
            if fm.fileExists(atPath: backupRoot.path) { try? fm.removeItem(at: backupRoot) }
        }

        // Phase 1: Materialize all target blobs in staging BEFORE touching the working tree.
        var stagedEntries: [(entry: VerifiedBlobEntry, stagedURL: URL)] = []
        stagedEntries.reserveCapacity(verifiedBlobs.count)
        for entry in verifiedBlobs {
            let stagedURL = try SafePath.resolve(relativePath: entry.relativePath, inside: stageRoot)
            try fm.createDirectory(at: stagedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try APFSStorageHelper.cloneOrCopy(from: entry.blobURL, to: stagedURL)
            stagedEntries.append((entry, stagedURL))
        }

        // Phase 2: Snapshot all existing working-tree files and HEAD into safety backup.
        let originalHeadData = try? Data(contentsOf: headFileURL)
        var backedUpPaths: [(relativePath: String, workingURL: URL, backupURL: URL)] = []
        backedUpPaths.reserveCapacity(existingWorkingPaths.count)
        for relPath in existingWorkingPaths.sorted() {
            let workingURL = try SafePath.resolve(relativePath: relPath, inside: rootURL)
            guard fm.fileExists(atPath: workingURL.path) else { continue }
            let backupURL = try SafePath.resolve(relativePath: relPath, inside: backupRoot)
            try fm.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try APFSStorageHelper.cloneOrCopy(from: workingURL, to: backupURL)
            backedUpPaths.append((relPath, workingURL, backupURL))
        }

        // Phase 3: Apply staged working-tree updates with full rollback on ANY mid-loop failure.
        let existingSet = Set(backedUpPaths.map(\.relativePath))
        let targetPaths = Set(verifiedBlobs.map(\.relativePath))
        var placedPaths: [URL] = []

        do {
            for existing in backedUpPaths where !targetPaths.contains(existing.relativePath) {
                if fm.fileExists(atPath: existing.workingURL.path) {
                    try fm.removeItem(at: existing.workingURL)
                }
            }

            for item in stagedEntries {
                let parent = item.entry.destinationURL.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                if fm.fileExists(atPath: item.entry.destinationURL.path) {
                    _ = try fm.replaceItemAt(item.entry.destinationURL, withItemAt: item.stagedURL)
                } else {
                    try fm.moveItem(at: item.stagedURL, to: item.entry.destinationURL)
                }
                if !existingSet.contains(item.entry.relativePath) {
                    placedPaths.append(item.entry.destinationURL)
                }
            }

            try Data("\(targetCommitID)\n".utf8).write(to: headFileURL, options: [.atomic])
            try clearIndex()
        } catch {
            // Rollback working tree and HEAD to exact pre-checkout backup state.
            for addedURL in placedPaths {
                if fm.fileExists(atPath: addedURL.path) {
                    try? fm.removeItem(at: addedURL)
                }
            }
            for item in backedUpPaths {
                let parent = item.workingURL.deletingLastPathComponent()
                try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
                if fm.fileExists(atPath: item.workingURL.path) {
                    try? fm.removeItem(at: item.workingURL)
                }
                if fm.fileExists(atPath: item.backupURL.path) {
                    _ = try? APFSStorageHelper.cloneOrCopy(from: item.backupURL, to: item.workingURL)
                }
            }
            if let originalHeadData {
                try? originalHeadData.write(to: headFileURL, options: [.atomic])
            }
            if let workbenchError = error as? RivetWorkbenchError {
                throw workbenchError
            }
            if let coreError = error as? RivetCoreError {
                throw coreError
            }
            throw RivetWorkbenchError.gitOperationFailed(
                stage: "git-checkout",
                reason: error.localizedDescription
            )
        }
    }
}
