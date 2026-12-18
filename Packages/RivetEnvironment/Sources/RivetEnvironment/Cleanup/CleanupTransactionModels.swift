import Foundation

/// Explicit 6-step crash-recoverable cleanup transaction stages from `AGENT-OS.md`.
public enum CleanupTransactionStep: Int, CaseIterable, Codable, Hashable, Sendable {
    case step1PersistRegistration = 1
    case step2VerifyShutdownAndChanges = 2
    case step3StageAndVerifyOutputs = 3
    case step4LockRecheckAndQueueMove = 4
    case step5DeleteAndReleaseBase = 5
    case step6ReportAndReconcile = 6
}

/// Deterministic hook directive allowing unit tests to simulate iOS app suspension or crash
/// immediately before or after any transaction step 1..6.
public enum CleanupStepHookOutcome: String, Codable, Hashable, Sendable {
    case proceed
    case suspendBeforeStep
    case suspendAfterStep
}

/// Optional fault-injection callback invoked at each transaction boundary.
public typealias CleanupStepHook = @Sendable (CleanupTransactionStep) -> CleanupStepHookOutcome

/// Per-execution policy inputs for Steps 2–6 of the cleanup transaction.
public struct CleanupExecutionOptions: Codable, Hashable, Sendable {
    public let shutdownVerified: Bool
    public let scratchSubpaths: Set<String>
    public let packageSubpaths: Set<String>
    public let uncertainChangesDetected: Bool
    public let allowCollectingCancelledDisposable: Bool
    public let allowExpiredKeepUntilCollection: Bool
    public let now: Date

    public init(
        shutdownVerified: Bool = true,
        scratchSubpaths: Set<String> = ["tmp", ".scratch"],
        packageSubpaths: Set<String> = ["packages", ".packages"],
        uncertainChangesDetected: Bool = false,
        allowCollectingCancelledDisposable: Bool = false,
        allowExpiredKeepUntilCollection: Bool = false,
        now: Date = Date()
    ) {
        self.shutdownVerified = shutdownVerified
        self.scratchSubpaths = scratchSubpaths
        self.packageSubpaths = packageSubpaths
        self.uncertainChangesDetected = uncertainChangesDetected
        self.allowCollectingCancelledDisposable = allowCollectingCancelledDisposable
        self.allowExpiredKeepUntilCollection = allowExpiredKeepUntilCollection
        self.now = now
    }
}

/// High-level outcome emitted at Step 6 of a cleanup transaction.
public enum CleanupOutcome: Codable, Hashable, Sendable {
    case deleted
    case recipeSaved
    case retainedOffline
    case preservedUntil(Date)
    case preservedForRecovery(reason: String)
    case exportFailedRetained(reason: String)
    case suspended(step: CleanupTransactionStep, afterStep: Bool)
}

/// Structured Step 6 report summarizing exported artifacts, retained dependencies,
/// collected base digests, outcome, and any retry reason.
public struct CleanupTransactionReport: Codable, Hashable, Sendable {
    public let leaseID: String
    public let taskID: String
    public let outcome: CleanupOutcome
    public let savedArtifacts: [ExportedArtifactRecord]
    public let retainedDependencies: [String]
    public let collectedBaseDigests: [String]
    public let retryReason: String?

    public init(
        leaseID: String,
        taskID: String,
        outcome: CleanupOutcome,
        savedArtifacts: [ExportedArtifactRecord] = [],
        retainedDependencies: [String] = [],
        collectedBaseDigests: [String] = [],
        retryReason: String? = nil
    ) {
        self.leaseID = leaseID
        self.taskID = taskID
        self.outcome = outcome
        self.savedArtifacts = savedArtifacts
        self.retainedDependencies = retainedDependencies
        self.collectedBaseDigests = collectedBaseDigests
        self.retryReason = retryReason
    }
}

/// Summary produced by `CleanupTransactionCoordinator.reconcileOnRelaunch()`.
public struct ReconciliationReport: Codable, Hashable, Sendable {
    public let replayedQueueLeaseIDs: [String]
    public let resumedCleanupReports: [CleanupTransactionReport]
    public let recoveredPendingRegistrationLeaseIDs: [String]
    public let preservedOfflineLeaseIDs: [String]
    public let collectedBaseDigests: [String]
    public let quarantinedDirectories: [String]

    public init(
        replayedQueueLeaseIDs: [String] = [],
        resumedCleanupReports: [CleanupTransactionReport] = [],
        recoveredPendingRegistrationLeaseIDs: [String] = [],
        preservedOfflineLeaseIDs: [String] = [],
        collectedBaseDigests: [String] = [],
        quarantinedDirectories: [String] = []
    ) {
        self.replayedQueueLeaseIDs = replayedQueueLeaseIDs
        self.resumedCleanupReports = resumedCleanupReports
        self.recoveredPendingRegistrationLeaseIDs = recoveredPendingRegistrationLeaseIDs
        self.preservedOfflineLeaseIDs = preservedOfflineLeaseIDs
        self.collectedBaseDigests = collectedBaseDigests
        self.quarantinedDirectories = quarantinedDirectories
    }
}
