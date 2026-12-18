import Darwin
import Foundation
import RivetCore

/// Pure-Swift local Git inspector and snapshot history store operating strictly inside `Source/`
/// without spawning external binaries or performing automatic network pushes.
public struct RivetLocalGitRepository: Sendable {
    public let rootURL: URL

    static let maxDiffFileBytes = 4 * 1024 * 1024

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    var gitDirURL: URL { rootURL.appendingPathComponent(".git", isDirectory: true) }
    var headFileURL: URL { gitDirURL.appendingPathComponent("HEAD", isDirectory: false) }
    var headsDirURL: URL { gitDirURL.appendingPathComponent("refs/heads", isDirectory: true) }
    var rivetDirURL: URL { gitDirURL.appendingPathComponent("rivet", isDirectory: true) }
    var blobsDirURL: URL { rivetDirURL.appendingPathComponent("blobs", isDirectory: true) }
    var commitsDirURL: URL { rivetDirURL.appendingPathComponent("commits", isDirectory: true) }
    var indexFileURL: URL { rivetDirURL.appendingPathComponent("index.json", isDirectory: false) }

    /// Initializes `.git` metadata and Rivet's local object store while preserving any existing
    /// `.git/HEAD` and `.git/refs/heads/*` entries.
    public func initRepository(defaultBranch: String = "main") throws {
        guard Self.isValidBranchName(defaultBranch) else {
            throw RivetWorkbenchError.gitInvalidReference(name: defaultBranch)
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: headsDirURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: blobsDirURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: commitsDirURL, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: headFileURL.path) {
                try Data("ref: refs/heads/\(defaultBranch)\n".utf8).write(to: headFileURL, options: [.atomic])
            }
        } catch {
            throw RivetWorkbenchError.gitOperationFailed(stage: "git-init", reason: error.localizedDescription)
        }
    }

    /// Stages a working-tree file addition, modification, or deletion into the local index.
    public func stageFile(relativePath: String) throws {
        try requireInitialized()
        let normalized = try normalizeWorkingRelativePath(relativePath)
        let resolvedURL = try SafePath.resolve(relativePath: normalized, inside: rootURL)
        try ensureRivetStoreDirectories()

        var index = loadIndex()
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) {
            guard !isDir.boolValue else {
                throw RivetWorkbenchError.gitOperationFailed(
                    stage: "git-stage",
                    reason: "Cannot stage directory '\(normalized)'; stage individual files instead."
                )
            }
            let sha = try storeBlob(from: resolvedURL)
            index[normalized] = .present(blobSHA256: sha)
        } else {
            let headManifest = try loadHeadManifest()
            if headManifest[normalized] != nil {
                index[normalized] = .deleted
            } else {
                index.removeValue(forKey: normalized)
            }
        }
        try saveIndex(index)
    }

    /// Computes staged and unstaged changes against HEAD and the working tree.
    public func status() throws -> GitStatusReport {
        try requireInitialized()
        let head = try readHeadState()
        let headManifest = try loadManifest(forCommitID: head.commitID)
        let index = loadIndex()
        let workingTree = try scanWorkingTreeHashes()

        var stagedEntries: [GitStatusEntry] = []
        for (path, staged) in index {
            switch staged {
            case .present(let blobSHA):
                if let headSHA = headManifest[path] {
                    if headSHA != blobSHA {
                        stagedEntries.append(GitStatusEntry(relativePath: path, kind: .modified, staged: true))
                    }
                } else {
                    stagedEntries.append(GitStatusEntry(relativePath: path, kind: .added, staged: true))
                }
            case .deleted:
                if headManifest[path] != nil {
                    stagedEntries.append(GitStatusEntry(relativePath: path, kind: .deleted, staged: true))
                }
            }
        }

        var baseline = headManifest
        for (path, staged) in index {
            switch staged {
            case .present(let blobSHA): baseline[path] = blobSHA
            case .deleted: baseline.removeValue(forKey: path)
            }
        }

        var unstagedEntries: [GitStatusEntry] = []
        for (path, workingSHA) in workingTree {
            if let baseSHA = baseline[path] {
                if baseSHA != workingSHA {
                    unstagedEntries.append(GitStatusEntry(relativePath: path, kind: .modified, staged: false))
                }
            } else {
                unstagedEntries.append(GitStatusEntry(relativePath: path, kind: .untracked, staged: false))
            }
        }
        for path in baseline.keys where workingTree[path] == nil {
            unstagedEntries.append(GitStatusEntry(relativePath: path, kind: .deleted, staged: false))
        }

        stagedEntries.sort { $0.relativePath < $1.relativePath }
        unstagedEntries.sort { $0.relativePath < $1.relativePath }

        return GitStatusReport(
            currentBranch: head.branchName ?? "HEAD",
            headCommitID: head.commitID,
            stagedEntries: stagedEntries,
            unstagedEntries: unstagedEntries,
            isLocalOnly: true
        )
    }

    /// Records a strictly local commit snapshot from staged index entries.
    public func commit(message: String, author: String = "Rivet Developer") throws -> GitCommitRecord {
        try requireInitialized()
        try ensureRivetStoreDirectories()

        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            throw RivetWorkbenchError.gitOperationFailed(
                stage: "git-commit",
                reason: "Commit message cannot be empty."
            )
        }

        let head = try readHeadState()
        let headManifest = try loadManifest(forCommitID: head.commitID)
        let index = loadIndex()
        guard !index.isEmpty else {
            throw RivetWorkbenchError.gitNothingToCommit
        }

        var newManifest = headManifest
        for (path, staged) in index {
            switch staged {
            case .present(let blobSHA):
                let blobURL = try SafePath.resolve(relativePath: blobSHA, inside: blobsDirURL)
                guard FileManager.default.fileExists(atPath: blobURL.path) else {
                    throw RivetWorkbenchError.gitOperationFailed(
                        stage: "git-commit",
                        reason: "Missing staged blob \(blobSHA) for '\(path)'."
                    )
                }
                newManifest[path] = blobSHA
            case .deleted:
                newManifest.removeValue(forKey: path)
            }
        }

        if head.commitID != nil && newManifest == headManifest {
            throw RivetWorkbenchError.gitNothingToCommit
        }

        let now = Date()
        let storedTimestamp = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        let commitID = makeCommitID(
            parentID: head.commitID,
            branch: head.branchName ?? "HEAD",
            author: author,
            message: trimmedMessage,
            preciseTime: now.timeIntervalSince1970,
            manifest: newManifest
        )

        let record = GitCommitRecord(
            id: commitID,
            parentID: head.commitID,
            branch: head.branchName ?? "HEAD",
            message: trimmedMessage,
            author: author,
            timestamp: storedTimestamp,
            fileManifest: newManifest
        )

        let commitURL = try SafePath.resolve(relativePath: "\(commitID).json", inside: commitsDirURL)
        try writeJSON(record, to: commitURL, stage: "git-commit")

        if let branchName = head.branchName {
            let refURL = try SafePath.resolve(relativePath: branchName, inside: headsDirURL)
            try FileManager.default.createDirectory(
                at: refURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("\(commitID)\n".utf8).write(to: refURL, options: [.atomic])
        } else {
            try Data("\(commitID)\n".utf8).write(to: headFileURL, options: [.atomic])
        }

        try saveIndex([:])
        return record
    }

    /// Returns up to `limit` local commits walking backward from HEAD.
    public func log(limit: Int = 50) throws -> [GitCommitRecord] {
        try requireInitialized()
        let cap = max(0, limit)
        guard cap > 0 else { return [] }

        let head = try readHeadState()
        var cursor = head.commitID
        var visited = Set<String>()
        var results: [GitCommitRecord] = []

        while let commitID = cursor, results.count < cap, !visited.contains(commitID) {
            visited.insert(commitID)
            guard let record = loadCommit(id: commitID) else { break }
            results.append(record)
            cursor = record.parentID
        }
        return results
    }

    /// Lists all local branches read from `.git/HEAD` and `.git/refs/heads/*`.
    public func branches() throws -> [GitBranchInfo] {
        try requireInitialized()
        let head = try readHeadState()
        var discovered: [String: String?] = [:]

        if FileManager.default.fileExists(atPath: headsDirURL.path) {
            collectBranchRefs(in: headsDirURL, prefix: "", into: &discovered)
        }
        if let currentBranch = head.branchName, discovered[currentBranch] == nil {
            discovered[currentBranch] = head.commitID
        }

        return discovered.keys.sorted().map { name in
            GitBranchInfo(
                name: name,
                commitID: discovered[name] ?? nil,
                isCurrent: head.branchName == name
            )
        }
    }

    /// Computes a unified diff of `relativePath` in the working tree against HEAD.
    public func diffAgainstHEAD(relativePath: String) throws -> FileDiffSummary {
        try requireInitialized()
        let normalized = try normalizeWorkingRelativePath(relativePath)
        let workingURL = try SafePath.resolve(relativePath: normalized, inside: rootURL)
        let headManifest = try loadHeadManifest()

        let oldText: String
        if let blobSHA = headManifest[normalized] {
            let blobURL = try SafePath.resolve(relativePath: blobSHA, inside: blobsDirURL)
            oldText = try readBoundedUTF8(at: blobURL)
        } else {
            oldText = ""
        }

        let newText: String
        if FileManager.default.fileExists(atPath: workingURL.path) {
            newText = try readBoundedUTF8(at: workingURL)
        } else {
            newText = ""
        }

        return UnifiedDiffEngine.computeDiff(
            oldText: oldText,
            newText: newText,
            filePath: normalized
        )
    }

    /// Creates a new local branch pointer at the current HEAD commit without switching HEAD.
    public func createBranch(_ name: String) throws -> GitBranchInfo {
        try requireInitialized()
        guard Self.isValidBranchName(name) else {
            throw RivetWorkbenchError.gitInvalidReference(name: name)
        }
        let head = try readHeadState()
        guard let commitID = head.commitID else {
            throw RivetWorkbenchError.gitCommitNotFound(id: "HEAD")
        }

        let refURL = try SafePath.resolve(relativePath: name, inside: headsDirURL)
        if FileManager.default.fileExists(atPath: refURL.path) {
            throw RivetWorkbenchError.gitInvalidReference(name: name)
        }

        do {
            try FileManager.default.createDirectory(
                at: refURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("\(commitID)\n".utf8).write(to: refURL, options: [.atomic])
        } catch {
            throw RivetWorkbenchError.gitOperationFailed(stage: "git-branch", reason: error.localizedDescription)
        }
        return GitBranchInfo(name: name, commitID: commitID, isCurrent: false)
    }

    /// Restores the working tree to the exact verified file snapshot recorded by `commitID`.
    public func checkoutSnapshot(commitID: String) throws -> GitCommitRecord {
        try requireInitialized()
        guard SafePath.isSafeSingleComponent(commitID),
              let commit = loadCommit(id: commitID) else {
            throw RivetWorkbenchError.gitCommitNotFound(id: commitID)
        }

        // Pre-verify all paths and content-addressed blobs before modifying the working tree.
        var verifiedBlobs: [(relativePath: String, destinationURL: URL, blobURL: URL)] = []
        verifiedBlobs.reserveCapacity(commit.fileManifest.count)

        for (relativePath, blobSHA) in commit.fileManifest.sorted(by: { $0.key < $1.key }) {
            let normalized = try normalizeWorkingRelativePath(relativePath)
            let destURL = try SafePath.resolve(relativePath: normalized, inside: rootURL)
            let blobURL = try SafePath.resolve(relativePath: blobSHA, inside: blobsDirURL)
            guard FileManager.default.fileExists(atPath: blobURL.path) else {
                throw RivetWorkbenchError.gitOperationFailed(
                    stage: "git-checkout",
                    reason: "Missing blob \(blobSHA) for '\(normalized)'."
                )
            }
            let actualSHA = try StreamingHasher.sha256Hex(ofFileAt: blobURL)
            guard actualSHA == blobSHA else {
                throw RivetWorkbenchError.checkpointIntegrityMismatch(expected: blobSHA, actual: actualSHA)
            }
            verifiedBlobs.append((normalized, destURL, blobURL))
        }

        let existingWorking = try scanWorkingTreeHashes()
        let targetPaths = Set(verifiedBlobs.map(\.relativePath))

        for entry in verifiedBlobs {
            let parent = entry.destinationURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let tempURL = parent.appendingPathComponent(".git-checkout-\(UUID().uuidString.prefix(8))")
            defer {
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try? FileManager.default.removeItem(at: tempURL)
                }
            }
            _ = try APFSStorageHelper.cloneOrCopy(from: entry.blobURL, to: tempURL)
            if FileManager.default.fileExists(atPath: entry.destinationURL.path) {
                _ = try FileManager.default.replaceItemAt(entry.destinationURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: entry.destinationURL)
            }
        }

        for existingPath in existingWorking.keys where !targetPaths.contains(existingPath) {
            if let staleURL = try? SafePath.resolve(relativePath: existingPath, inside: rootURL) {
                try? FileManager.default.removeItem(at: staleURL)
            }
        }

        try Data("\(commit.id)\n".utf8).write(to: headFileURL, options: [.atomic])
        try saveIndex([:])
        return commit
    }
}
