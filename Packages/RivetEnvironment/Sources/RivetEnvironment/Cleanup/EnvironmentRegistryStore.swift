import Foundation
import RivetCore

/// App-owned filesystem roots for Rivet's environment lifecycle.
/// Keeps durable metadata and offline pins in Application Support (outside the guest),
/// evictable bases in Caches, active writable guests + `.deletion-queue` + `.quarantine`
/// on the same working volume, and approved outputs in durable project exports storage.
public struct EnvironmentStorageLayout: Codable, Hashable, Sendable {
    public let applicationSupportRoot: URL
    public let cachesRoot: URL
    public let workingRoot: URL
    public let exportsRoot: URL

    public init(
        applicationSupportRoot: URL,
        cachesRoot: URL,
        workingRoot: URL,
        exportsRoot: URL
    ) {
        self.applicationSupportRoot = applicationSupportRoot
        self.cachesRoot = cachesRoot
        self.workingRoot = workingRoot
        self.exportsRoot = exportsRoot
    }

    /// Convenience layout rooted under a single container directory (useful for tests and isolated sandboxes).
    public static func under(containerRoot: URL) -> EnvironmentStorageLayout {
        EnvironmentStorageLayout(
            applicationSupportRoot: containerRoot.appendingPathComponent("ApplicationSupport", isDirectory: true),
            cachesRoot: containerRoot.appendingPathComponent("Caches", isDirectory: true),
            workingRoot: containerRoot.appendingPathComponent("Working", isDirectory: true),
            exportsRoot: containerRoot.appendingPathComponent("Exports", isDirectory: true)
        )
    }

    public var registryFileURL: URL {
        applicationSupportRoot.appendingPathComponent("environment-registry.json", isDirectory: false)
    }

    public var recipesDirectoryURL: URL {
        applicationSupportRoot.appendingPathComponent("recipes", isDirectory: true)
    }

    public var offlinePinnedDirectoryURL: URL {
        applicationSupportRoot.appendingPathComponent("offline-pinned", isDirectory: true)
    }

    public var cachedBasesDirectoryURL: URL {
        cachesRoot.appendingPathComponent("bases", isDirectory: true)
    }

    public var deletionQueueDirectoryURL: URL {
        workingRoot.appendingPathComponent(".deletion-queue", isDirectory: true)
    }

    public var quarantineDirectoryURL: URL {
        workingRoot.appendingPathComponent(".quarantine", isDirectory: true)
    }

    /// Creates all required root directories and excludes rebuildable working/cache trees from backups.
    public func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        let directories = [
            applicationSupportRoot,
            recipesDirectoryURL,
            offlinePinnedDirectoryURL,
            cachesRoot,
            cachedBasesDirectoryURL,
            workingRoot,
            deletionQueueDirectoryURL,
            quarantineDirectoryURL,
            exportsRoot
        ]
        for dir in directories {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // Exclude reproducible bulk data from iCloud/device backups; keep Application Support and Exports durable.
        try? APFSStorageHelper.setExcludedFromBackup(true, at: workingRoot)
        try? APFSStorageHelper.setExcludedFromBackup(true, at: cachesRoot)
    }
}

/// Durable entry tracking a host-owned task directory staged into `.deletion-queue/` for crash-safe removal.
public struct DeletionQueueEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let leaseID: String
    public let taskID: String
    public let projectID: String
    public let workingDirectoryName: String
    public let queuedDirectoryName: String
    public let baseImageDigest: String?
    public var movedToQueue: Bool
    public var dataDeleted: Bool
    public var baseReleased: Bool
    public let enqueuedAt: Date

    public init(
        id: String? = nil,
        leaseID: String,
        taskID: String,
        projectID: String,
        workingDirectoryName: String,
        queuedDirectoryName: String,
        baseImageDigest: String?,
        movedToQueue: Bool = false,
        dataDeleted: Bool = false,
        baseReleased: Bool = false,
        enqueuedAt: Date = Date()
    ) {
        self.id = id ?? leaseID
        self.leaseID = leaseID
        self.taskID = taskID
        self.projectID = projectID
        self.workingDirectoryName = workingDirectoryName
        self.queuedDirectoryName = queuedDirectoryName
        self.baseImageDigest = baseImageDigest
        self.movedToQueue = movedToQueue
        self.dataDeleted = dataDeleted
        self.baseReleased = baseReleased
        self.enqueuedAt = enqueuedAt
    }
}

/// Verified SHA-256 receipt for one exported output artifact committed outside the guest.
public struct ExportedArtifactRecord: Codable, Hashable, Sendable {
    public let relativePath: String
    public let sha256: String
    public let byteCount: UInt64
    public let exportedAt: Date

    public init(
        relativePath: String,
        sha256: String,
        byteCount: UInt64,
        exportedAt: Date = Date()
    ) {
        self.relativePath = relativePath
        self.sha256 = sha256
        self.byteCount = byteCount
        self.exportedAt = exportedAt
    }
}

/// Committed manifest written outside the guest only after every output passes SHA-256 and reopen checks.
public struct ExportCommitManifest: Codable, Hashable, Sendable {
    public let leaseID: String
    public let taskID: String
    public let projectID: String
    public let artifacts: [ExportedArtifactRecord]
    public let committedAt: Date

    public init(
        leaseID: String,
        taskID: String,
        projectID: String,
        artifacts: [ExportedArtifactRecord],
        committedAt: Date = Date()
    ) {
        self.leaseID = leaseID
        self.taskID = taskID
        self.projectID = projectID
        self.artifacts = artifacts
        self.committedAt = committedAt
    }
}

/// Complete durable host registry persisted as atomic JSON under Application Support.
public struct EnvironmentRegistryState: Codable, Hashable, Sendable {
    public var schemaVersion: Int
    public var baseImageRefCounts: [String: Int]
    public var leases: [String: EnvironmentLeaseRecord]
    public var deletionQueue: [DeletionQueueEntry]
    public var quarantinedDirectories: [String]
    public var savedRecipes: [String: EnvironmentRecipe]
    public var committedManifests: [String: ExportCommitManifest]

    public init(
        schemaVersion: Int = 1,
        baseImageRefCounts: [String: Int] = [:],
        leases: [String: EnvironmentLeaseRecord] = [:],
        deletionQueue: [DeletionQueueEntry] = [],
        quarantinedDirectories: [String] = [],
        savedRecipes: [String: EnvironmentRecipe] = [:],
        committedManifests: [String: ExportCommitManifest] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.baseImageRefCounts = baseImageRefCounts
        self.leases = leases
        self.deletionQueue = deletionQueue
        self.quarantinedDirectories = quarantinedDirectories
        self.savedRecipes = savedRecipes
        self.committedManifests = committedManifests
    }
}

/// Actor-isolated durable JSON registry persisted in Application Support outside any guest filesystem.
public actor EnvironmentRegistryStore {
    public let layout: EnvironmentStorageLayout
    private var state: EnvironmentRegistryState

    public init(layout: EnvironmentStorageLayout) throws {
        self.layout = layout
        try layout.ensureDirectoriesExist()
        self.state = try Self.readFromDisk(at: layout.registryFileURL)
    }

    /// Returns a snapshot of the current durable registry state.
    public func snapshot() -> EnvironmentRegistryState {
        state
    }

    /// Reloads the registry from disk (useful after external inspection or simulated restart).
    public func reload() throws -> EnvironmentRegistryState {
        let loaded = try Self.readFromDisk(at: layout.registryFileURL)
        self.state = loaded
        return loaded
    }

    /// Executes an atomic in-memory + on-disk JSON transaction under actor isolation.
    /// If `body` throws, neither in-memory state nor the on-disk registry file is modified.
    public func transaction<T: Sendable>(
        _ body: @Sendable (inout EnvironmentRegistryState) throws -> T
    ) throws -> T {
        var draft = state
        let result = try body(&draft)
        try Self.writeToDisk(draft, at: layout.registryFileURL)
        state = draft
        return result
    }

    // MARK: - Private JSON I/O

    private static func readFromDisk(at url: URL) throws -> EnvironmentRegistryState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return EnvironmentRegistryState()
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(EnvironmentRegistryState.self, from: data)
        } catch {
            throw RivetEnvironmentError.registryPersistenceFailed(
                path: url.path,
                reason: error.localizedDescription
            )
        }
    }

    private static func writeToDisk(_ state: EnvironmentRegistryState, at url: URL) throws {
        do {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            throw RivetEnvironmentError.registryPersistenceFailed(
                path: url.path,
                reason: error.localizedDescription
            )
        }
    }
}
