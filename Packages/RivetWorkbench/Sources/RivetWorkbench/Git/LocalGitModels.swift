import Foundation

/// Kind of change detected for a file in a local Rivet Git repository.
public enum GitFileChangeKind: String, Codable, Hashable, Sendable {
    case added
    case modified
    case deleted
    case untracked
}

/// A single staged or unstaged entry in `GitStatusReport`.
public struct GitStatusEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let relativePath: String
    public let kind: GitFileChangeKind
    public let staged: Bool

    public init(
        relativePath: String,
        kind: GitFileChangeKind,
        staged: Bool
    ) {
        self.id = "\(staged ? "S" : "W"):\(relativePath)"
        self.relativePath = relativePath
        self.kind = kind
        self.staged = staged
    }
}

/// Snapshot of branch, HEAD, and working-tree status for a strictly local Git workspace.
public struct GitStatusReport: Codable, Hashable, Sendable {
    public let currentBranch: String
    public let headCommitID: String?
    public let stagedEntries: [GitStatusEntry]
    public let unstagedEntries: [GitStatusEntry]
    public let isClean: Bool
    public let isLocalOnly: Bool

    public init(
        currentBranch: String,
        headCommitID: String?,
        stagedEntries: [GitStatusEntry],
        unstagedEntries: [GitStatusEntry],
        isLocalOnly: Bool = true
    ) {
        self.currentBranch = currentBranch
        self.headCommitID = headCommitID
        self.stagedEntries = stagedEntries
        self.unstagedEntries = unstagedEntries
        self.isClean = stagedEntries.isEmpty && unstagedEntries.isEmpty
        self.isLocalOnly = isLocalOnly
    }
}

/// An immutable local commit snapshot stored inside `.git/rivet/commits/`.
public struct GitCommitRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let parentID: String?
    public let branch: String
    public let message: String
    public let author: String
    public let timestamp: Date
    public let fileManifest: [String: String]

    public init(
        id: String,
        parentID: String?,
        branch: String,
        message: String,
        author: String,
        timestamp: Date,
        fileManifest: [String: String]
    ) {
        self.id = id
        self.parentID = parentID
        self.branch = branch
        self.message = message
        self.author = author
        self.timestamp = timestamp
        self.fileManifest = fileManifest
    }
}

/// Summary of a local Git branch read from `.git/HEAD` and `.git/refs/heads/*`.
public struct GitBranchInfo: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let commitID: String?
    public let isCurrent: Bool

    public init(
        name: String,
        commitID: String?,
        isCurrent: Bool
    ) {
        self.id = name
        self.name = name
        self.commitID = commitID
        self.isCurrent = isCurrent
    }
}

/// Internal representation of a staged index entry.
enum GitStagedEntry: Codable, Hashable, Sendable {
    case present(blobSHA256: String)
    case deleted
}
