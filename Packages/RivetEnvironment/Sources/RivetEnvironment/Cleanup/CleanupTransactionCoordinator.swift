import Foundation
import RivetCore

/// Host-owned coordinator implementing `AGENT-OS.md`'s 6-step crash-recoverable cleanup transaction,
/// idempotent relaunch reconciliation, single-release base refcounting, offline pinning in Application
/// Support, Keep Until expiration, and unknown-directory quarantine.
public actor CleanupTransactionCoordinator {
    public let layout: EnvironmentStorageLayout
    public let registry: EnvironmentRegistryStore

    public init(layout: EnvironmentStorageLayout) throws {
        self.layout = layout
        self.registry = try EnvironmentRegistryStore(layout: layout)
    }

    public init(registry: EnvironmentRegistryStore) {
        self.layout = registry.layout
        self.registry = registry
    }

    // MARK: - Step 1: Host-Owned Registration Before File Creation

    /// Step 1: Persists environment lease, retention policy, base refcount, and expected output paths
    /// BEFORE creating any task files on disk. The host always owns the working directory name;
    /// an agent can never pass an arbitrary working or deletion path.
    public func registerAndProvisionLease(
        leaseID: String = UUID().uuidString,
        taskID: String,
        projectID: String,
        backend: ExecutionBackend,
        baseImageDigest: String? = nil,
        retentionPolicy: RetentionPolicy = .autoDeleteOS,
        expectedOutputPaths: [String] = [],
        recipe: EnvironmentRecipe? = nil,
        stepHook: CleanupStepHook? = nil
    ) async throws -> EnvironmentLeaseRecord {
        let normalizedDigest: String?
        if let rawDigest = baseImageDigest {
            let trimmed = rawDigest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard LinuxImageCatalog.isValidSHA256Hex(trimmed) else {
                throw RivetEnvironmentError.invalidImageDigest(digest: rawDigest)
            }
            normalizedDigest = trimmed
        } else {
            normalizedDigest = nil
        }

        let workingDirName = SafePath.sanitizedSlug(
            "env-\(taskID)-\(SafePath.fnv1a32Hex(leaseID))",
            fallback: "env-\(SafePath.fnv1a32Hex(leaseID))"
        )
        guard SafePath.isSafeSingleComponent(workingDirName) else {
            throw RivetEnvironmentError.invalidWorkingDirectoryName(name: workingDirName)
        }

        if stepHook?(.step1PersistRegistration) == .suspendBeforeStep {
            throw RivetEnvironmentError.cleanupIOFailed(
                stage: "step-1-registration",
                reason: "Suspended before persisting lease registration."
            )
        }

        let now = Date()
        let initialRecord = EnvironmentLeaseRecord(
            id: leaseID,
            taskID: taskID,
            projectID: projectID,
            backend: backend,
            baseImageDigest: normalizedDigest,
            workingDirectoryName: workingDirName,
            retentionPolicy: retentionPolicy,
            state: .planned,
            isPinnedOffline: retentionPolicy.isPinnedOffline,
            offlineRestartVerified: false,
            hasUnexportedChanges: false,
            expectedOutputPaths: expectedOutputPaths,
            isCancelled: false,
            baseReleased: false,
            pendingCleanup: false,
            createdAt: now,
            updatedAt: now
        )

        try await registry.transaction { state in
            if state.leases[leaseID] != nil {
                throw RivetEnvironmentError.duplicateLease(leaseID: leaseID)
            }
            state.leases[leaseID] = initialRecord
            if let digest = normalizedDigest {
                state.baseImageRefCounts[digest, default: 0] += 1
            }
            if let recipe {
                state.savedRecipes[recipe.id] = recipe
            }
        }

        if stepHook?(.step1PersistRegistration) == .suspendAfterStep {
            // Persisted durably BEFORE any task files exist on disk.
            return initialRecord
        }

        let workingURL = try SafePath.resolve(
            relativePath: workingDirName,
            inside: layout.workingRoot
        )
        try FileManager.default.createDirectory(at: workingURL, withIntermediateDirectories: true)
        try? APFSStorageHelper.setExcludedFromBackup(true, at: workingURL)

        return try await registry.transaction { state -> EnvironmentLeaseRecord in
            guard var lease = state.leases[leaseID] else {
                throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
            }
            lease.state = .ready
            lease.updatedAt = Date()
            state.leases[leaseID] = lease
            return lease
        }
    }

    /// Atomically stages, SHA-256 verifies (both regular files AND directories), and installs
    /// a verified base image into evictable Caches keyed by its SHA-256 digest.
    public func installCachedBaseImage(digest: String, from sourceURL: URL) async throws -> URL {
        let normalized = digest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard LinuxImageCatalog.isValidSHA256Hex(normalized) else {
            throw RivetEnvironmentError.invalidImageDigest(digest: digest)
        }

        let fm = FileManager.default
        try fm.createDirectory(at: layout.cachedBasesDirectoryURL, withIntermediateDirectories: true)

        let destination = try SafePath.resolve(
            relativePath: normalized,
            inside: layout.cachedBasesDirectoryURL
        )
        if fm.fileExists(atPath: destination.path) {
            return destination
        }

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw RivetEnvironmentError.imageVerificationFailed(
                reason: "Base image source '\(sourceURL.path)' does not exist."
            )
        }

        let stagingName = ".staging-\(UUID().uuidString.lowercased())"
        let stagingURL = try SafePath.resolve(
            relativePath: stagingName,
            inside: layout.cachedBasesDirectoryURL
        )
        var movedToFinal = false
        defer {
            if !movedToFinal, fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }

        _ = try APFSStorageHelper.cloneOrCopy(from: sourceURL, to: stagingURL)

        let computedDigest: String
        do {
            if isDir.boolValue {
                computedDigest = try StreamingHasher.sha256Hex(ofDirectoryAt: stagingURL)
            } else {
                computedDigest = try StreamingHasher.sha256Hex(ofFileAt: stagingURL)
            }
        } catch {
            throw RivetEnvironmentError.imageVerificationFailed(
                reason: "Unable to hash staged base image '\(sourceURL.lastPathComponent)': \(error.localizedDescription)"
            )
        }

        guard computedDigest == normalized else {
            throw RivetEnvironmentError.imageVerificationFailed(
                reason: "SHA-256 digest mismatch for '\(sourceURL.lastPathComponent)': expected \(normalized), got \(computedDigest)."
            )
        }

        do {
            try fm.moveItem(at: stagingURL, to: destination)
            movedToFinal = true
            return destination
        } catch {
            if fm.fileExists(atPath: destination.path) {
                return destination
            }
            throw RivetEnvironmentError.cleanupIOFailed(
                stage: "base-image-atomic-install",
                reason: error.localizedDescription
            )
        }
    }

    // MARK: - Host-Owned Lease Helpers

    public func workingDirectoryURL(for leaseID: String) async throws -> URL {
        let state = await registry.snapshot()
        guard let lease = state.leases[leaseID] else {
            throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
        }
        return try SafePath.resolve(relativePath: lease.workingDirectoryName, inside: layout.workingRoot)
    }

    public func offlinePinnedDirectoryURL(for leaseID: String) async throws -> URL {
        let state = await registry.snapshot()
        guard let lease = state.leases[leaseID] else {
            throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
        }
        return try SafePath.resolve(
            relativePath: lease.workingDirectoryName,
            inside: layout.offlinePinnedDirectoryURL
        )
    }

    public func transitionState(leaseID: String, to newState: EnvironmentTaskState) async throws {
        try await registry.transaction { state in
            guard var lease = state.leases[leaseID] else {
                throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
            }
            lease.state = newState
            lease.updatedAt = Date()
            state.leases[leaseID] = lease
        }
    }

    public func updateRetentionPolicy(leaseID: String, to policy: RetentionPolicy) async throws {
        try await registry.transaction { state in
            guard var lease = state.leases[leaseID] else {
                throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
            }
            lease.retentionPolicy = policy
            lease.isPinnedOffline = policy.isPinnedOffline
            if !policy.isPinnedOffline {
                lease.offlineRestartVerified = false
            }
            lease.updatedAt = Date()
            state.leases[leaseID] = lease
        }
    }

    public func markCancelled(leaseID: String) async throws {
        try await registry.transaction { state in
            guard var lease = state.leases[leaseID] else {
                throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
            }
            lease.isCancelled = true
            lease.updatedAt = Date()
            state.leases[leaseID] = lease
        }
    }

    /// Marks an offline-pinned environment ready ONLY after a network-disabled restart check passes
    /// against its durable Application Support copy (never against evictable Caches).
    public func markOfflineVerified(
        leaseID: String,
        networkDisabledRestartCheck: @Sendable (URL) async throws -> Bool
    ) async throws -> Bool {
        let snapshot = await registry.snapshot()
        guard let lease = snapshot.leases[leaseID] else {
            throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
        }
        guard lease.isPinnedOffline, lease.state == .retainedOffline else {
            throw RivetEnvironmentError.offlineEnvironmentNotRetained(leaseID: leaseID)
        }

        let pinnedRoot = try SafePath.resolve(
            relativePath: lease.workingDirectoryName,
            inside: layout.offlinePinnedDirectoryURL
        )
        let workingCopy = pinnedRoot.appendingPathComponent("working", isDirectory: true)
        guard FileManager.default.fileExists(atPath: workingCopy.path) else {
            throw RivetEnvironmentError.offlineEnvironmentNotRetained(leaseID: leaseID)
        }

        let passed = try await networkDisabledRestartCheck(pinnedRoot)
        try await registry.transaction { state in
            guard var mutable = state.leases[leaseID] else { return }
            mutable.offlineRestartVerified = passed
            mutable.updatedAt = Date()
            state.leases[leaseID] = mutable
        }
        return passed
    }
}
