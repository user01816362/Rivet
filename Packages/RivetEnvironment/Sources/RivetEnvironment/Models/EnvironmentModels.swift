import Foundation
import RivetCore

/// Execution backend chosen for a Rivet task.
/// Rivet always prefers the smallest compatible backend and never substitutes Linux for an Apple target.
public enum ExecutionBackend: String, CaseIterable, Codable, Hashable, Sendable {
    case nativeIOSWorkspace
    case disposableARM64Linux
    case optionalRemoteRunner

    public var displayName: String {
        switch self {
        case .nativeIOSWorkspace:
            return "Native iOS Workspace"
        case .disposableARM64Linux:
            return "Disposable ARM64 Linux"
        case .optionalRemoteRunner:
            return "Optional Remote Runner"
        }
    }

    public var summary: String {
        switch self {
        case .nativeIOSWorkspace:
            return "Built-in read-only analyzers and local workspace tooling with zero guest OS overhead."
        case .disposableARM64Linux:
            return "Private ARM64 Linux task environment for Linux packages and scripts, deleted after verified success by default."
        case .optionalRemoteRunner:
            return "Explicitly configured and approved remote build runner for targets unavailable locally."
        }
    }
}

/// User-controlled retention choice for a task environment.
public enum RetentionPolicy: Codable, Hashable, Sendable {
    case autoDeleteOS
    case saveRecipe
    case keepOffline
    case keepUntil(Date)

    public var displayName: String {
        switch self {
        case .autoDeleteOS:
            return "Auto-delete OS"
        case .saveRecipe:
            return "Save Recipe"
        case .keepOffline:
            return "Keep Offline"
        case .keepUntil:
            return "Keep Until"
        }
    }

    public var isPinnedOffline: Bool {
        if case .keepOffline = self {
            return true
        }
        return false
    }
}

/// Durable lifecycle state for a host-owned task environment lease.
public enum EnvironmentTaskState: String, Codable, Hashable, Sendable {
    case planned
    case provisioning
    case ready
    case running
    case shuttingDown
    case exportingOutputs
    case queuedForDeletion
    case deleted
    case retainedOffline
    case recipeSaved
    case recoveryNeeded
    case quarantined
}

/// Reproducible lockfile-style recipe stored in Application Support outside the guest.
public struct EnvironmentRecipe: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let projectID: String
    public let backend: ExecutionBackend
    public let distributionID: String?
    public let imageDigest: String?
    public let pinnedPackages: [String: String]
    public let networkHosts: [String]
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        projectID: String,
        backend: ExecutionBackend,
        distributionID: String? = nil,
        imageDigest: String? = nil,
        pinnedPackages: [String: String] = [:],
        networkHosts: [String] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.backend = backend
        self.distributionID = distributionID
        self.imageDigest = imageDigest
        self.pinnedPackages = pinnedPackages
        self.networkHosts = networkHosts
        self.createdAt = createdAt
    }
}

/// Host-owned durable lease record persisted in Application Support before creating task files.
public struct EnvironmentLeaseRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let taskID: String
    public let projectID: String
    public let backend: ExecutionBackend
    public var baseImageDigest: String?
    public let workingDirectoryName: String
    public var retentionPolicy: RetentionPolicy
    public var state: EnvironmentTaskState
    public var isPinnedOffline: Bool
    public var offlineRestartVerified: Bool
    public var hasUnexportedChanges: Bool
    public var expectedOutputPaths: [String]
    public var isCancelled: Bool
    public var baseReleased: Bool
    public var pendingCleanup: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        taskID: String,
        projectID: String,
        backend: ExecutionBackend,
        baseImageDigest: String? = nil,
        workingDirectoryName: String,
        retentionPolicy: RetentionPolicy = .autoDeleteOS,
        state: EnvironmentTaskState = .planned,
        isPinnedOffline: Bool = false,
        offlineRestartVerified: Bool = false,
        hasUnexportedChanges: Bool = false,
        expectedOutputPaths: [String] = [],
        isCancelled: Bool = false,
        baseReleased: Bool = false,
        pendingCleanup: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.taskID = taskID
        self.projectID = projectID
        self.backend = backend
        self.baseImageDigest = baseImageDigest
        self.workingDirectoryName = workingDirectoryName
        self.retentionPolicy = retentionPolicy
        self.state = state
        self.isPinnedOffline = isPinnedOffline
        self.offlineRestartVerified = offlineRestartVerified
        self.hasUnexportedChanges = hasUnexportedChanges
        self.expectedOutputPaths = expectedOutputPaths
        self.isCancelled = isCancelled
        self.baseReleased = baseReleased
        self.pendingCleanup = pendingCleanup
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Output of `EnvironmentPlanner` surfaced in the task preview card before provisioning.
public struct EnvironmentPlanDecision: Codable, Hashable, Sendable {
    public let selectedBackend: ExecutionBackend
    public let oneSentenceRationale: String
    public let requiresNetwork: Bool
    public let requiredDownloadBytes: UInt64?
    public let estimatedPeakBytes: UInt64
    public let pinnedImage: VerifiedLinuxImage?
    public let blockers: [String]
    public let retentionPolicy: RetentionPolicy

    public init(
        selectedBackend: ExecutionBackend,
        oneSentenceRationale: String,
        requiresNetwork: Bool,
        requiredDownloadBytes: UInt64?,
        estimatedPeakBytes: UInt64,
        pinnedImage: VerifiedLinuxImage?,
        blockers: [String],
        retentionPolicy: RetentionPolicy
    ) {
        self.selectedBackend = selectedBackend
        self.oneSentenceRationale = oneSentenceRationale
        self.requiresNetwork = requiresNetwork
        self.requiredDownloadBytes = requiredDownloadBytes
        self.estimatedPeakBytes = estimatedPeakBytes
        self.pinnedImage = pinnedImage
        self.blockers = blockers
        self.retentionPolicy = retentionPolicy
    }

    public var canProceed: Bool {
        blockers.isEmpty
    }
}

/// Structured errors thrown by `RivetEnvironment` storage, registry, cleanup, and terminal components.
public enum RivetEnvironmentError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case leaseNotFound(leaseID: String)
    case duplicateLease(leaseID: String)
    case invalidWorkingDirectoryName(name: String)
    case invalidImageDigest(digest: String)
    case imageVerificationFailed(reason: String)
    case offlineEnvironmentNotRetained(leaseID: String)
    case registryPersistenceFailed(path: String, reason: String)
    case cleanupIOFailed(stage: String, reason: String)
    case exportVerificationFailed(path: String, reason: String)
    case terminalSessionNotFound(sessionID: String)
    case duplicateTerminalSession(sessionID: String)
    case sessionIsolationViolation(sessionID: String, requestedAgentRole: Bool, sessionIsAgent: Bool)
    case shellSyntaxError(message: String)

    public var structured: RivetStructuredError {
        switch self {
        case .leaseNotFound(let leaseID):
            return RivetStructuredError(
                code: "env.registry.lease-not-found",
                stage: "registry",
                message: "Environment lease '\(leaseID)' was not found in the host registry.",
                nextAction: "Reload environment state and select an existing task lease."
            )
        case .duplicateLease(let leaseID):
            return RivetStructuredError(
                code: "env.registry.duplicate-lease",
                stage: "registration",
                message: "Environment lease '\(leaseID)' already exists.",
                nextAction: "Use a unique lease identifier per task run."
            )
        case .invalidWorkingDirectoryName(let name):
            return RivetStructuredError(
                code: "env.path.invalid-working-dir",
                stage: "registration",
                message: "Working directory name '\(name)' is not a safe single path component.",
                nextAction: "Allow the host coordinator to generate a sanitized working directory name."
            )
        case .invalidImageDigest(let digest):
            return RivetStructuredError(
                code: "env.catalog.invalid-digest",
                stage: "verification",
                message: "Image digest '\(digest)' is not a valid 64-character SHA-256 hex string.",
                nextAction: "Provide a verified SHA-256 checksum from the image catalog."
            )
        case .imageVerificationFailed(let reason):
            return RivetStructuredError(
                code: "env.catalog.verification-failed",
                stage: "verification",
                message: "Linux image verification failed: \(reason)",
                nextAction: "Re-download from the pinned source URL and verify its SHA-256 checksum."
            )
        case .offlineEnvironmentNotRetained(let leaseID):
            return RivetStructuredError(
                code: "env.offline.not-retained",
                stage: "offline-verification",
                message: "Lease '\(leaseID)' is not retained in Application Support for offline reuse.",
                nextAction: "Set the retention policy to Keep Offline and complete retention before verifying."
            )
        case .registryPersistenceFailed(let path, let reason):
            return RivetStructuredError(
                code: "env.registry.persistence-failed",
                stage: "registry",
                message: "Failed to persist environment registry at '\(path)': \(reason).",
                nextAction: "Verify Application Support permissions and available disk space."
            )
        case .cleanupIOFailed(let stage, let reason):
            return RivetStructuredError(
                code: "env.cleanup.io-failed",
                stage: stage,
                message: "Cleanup I/O failure during \(stage): \(reason).",
                nextAction: "Retry reconciliation on the next launch once storage is healthy."
            )
        case .exportVerificationFailed(let path, let reason):
            return RivetStructuredError(
                code: "env.cleanup.export-failed",
                stage: "export-outputs",
                message: "Output export failed for '\(path)': \(reason).",
                nextAction: "Inspect the retained guest copy and fix invalid or unreadable output paths."
            )
        case .terminalSessionNotFound(let sessionID):
            return RivetStructuredError(
                code: "env.terminal.session-not-found",
                stage: "terminal",
                message: "Terminal session '\(sessionID)' does not exist.",
                nextAction: "Create or select an active terminal session."
            )
        case .duplicateTerminalSession(let sessionID):
            return RivetStructuredError(
                code: "env.terminal.duplicate-session",
                stage: "terminal",
                message: "Terminal session '\(sessionID)' already exists.",
                nextAction: "Use a unique session identifier."
            )
        case .sessionIsolationViolation(let sessionID, let requestedAgentRole, let sessionIsAgent):
            return RivetStructuredError(
                code: "env.terminal.isolation-violation",
                stage: "terminal",
                message: "Blocked cross-role execution on session '\(sessionID)' (requested agent=\(requestedAgentRole), session agent=\(sessionIsAgent)).",
                nextAction: "Keep interactive user terminals separate from agent job sessions."
            )
        case .shellSyntaxError(let message):
            return RivetStructuredError(
                code: "env.terminal.syntax-error",
                stage: "terminal-parser",
                message: "Shell syntax error: \(message)",
                nextAction: "Check quotes, pipeline stages, and redirection targets."
            )
        }
    }

    public var errorDescription: String? {
        structured.message
    }

    public var recoverySuggestion: String? {
        structured.nextAction
    }
}
