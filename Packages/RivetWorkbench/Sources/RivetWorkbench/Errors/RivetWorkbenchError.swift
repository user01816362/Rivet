import Foundation
import RivetCore

/// Structured domain errors thrown by `RivetWorkbench` checkpointing, reversible binary editing,
/// local Git inspection, staged SDK management, and build pipeline operations.
public enum RivetWorkbenchError: Error, LocalizedError, Equatable, Hashable, Sendable {
    // Checkpoints
    case checkpointNotFound(id: String)
    case checkpointPathInvalid(path: String)
    case checkpointIntegrityMismatch(expected: String, actual: String)
    case checkpointOperationFailed(stage: String, reason: String)

    // Reversible binary editing
    case binaryPageTooLarge(requested: Int, limit: Int)
    case binaryPatchRejected(reason: String)
    case binaryPatchVerificationFailed(expectedSHA256: String, actualSHA256: String)
    case binaryBackupMissing(path: String)
    case binaryIOFailed(stage: String, reason: String)

    // Local Git repository
    case gitRepositoryNotInitialized(path: String)
    case gitCommitNotFound(id: String)
    case gitInvalidReference(name: String)
    case gitNothingToCommit
    case gitOperationFailed(stage: String, reason: String)

    // SDK management
    case sdkProprietaryRedistributionForbidden(reason: String)
    case sdkManifestInvalid(reason: String)
    case sdkDigestMismatch(expected: String, actual: String)
    case sdkInstallFailed(stage: String, reason: String, rolledBack: Bool)

    // Build fixtures
    case buildFixtureGenerationFailed(reason: String)

    /// Converts this error into a `RivetStructuredError` suitable for task logs and chat cards.
    public var structured: RivetStructuredError {
        switch self {
        case .checkpointNotFound(let id):
            return RivetStructuredError(
                code: "workbench.checkpoint.not-found",
                stage: "checkpoint-lookup",
                message: "Checkpoint '\(id)' was not found on disk.",
                nextAction: "Refresh the checkpoint list and select an existing checkpoint."
            )
        case .checkpointPathInvalid(let path):
            return RivetStructuredError(
                code: "workbench.checkpoint.invalid-path",
                stage: "checkpoint-validation",
                message: "Checkpoint path '\(path)' is invalid or escapes the checkpoint store root.",
                nextAction: "Verify the checkpoint metadata and target directory path."
            )
        case .checkpointIntegrityMismatch(let expected, let actual):
            return RivetStructuredError(
                code: "workbench.checkpoint.integrity-mismatch",
                stage: "checkpoint-verification",
                message: "Checkpoint SHA-256 verification failed: expected \(expected), got \(actual).",
                nextAction: "Inspect the safety backup checkpoint and avoid restoring corrupted snapshots."
            )
        case .checkpointOperationFailed(let stage, let reason):
            return RivetStructuredError(
                code: "workbench.checkpoint.operation-failed",
                stage: stage,
                message: "Checkpoint operation failed during \(stage): \(reason).",
                nextAction: "Check available disk space and directory permissions, then retry."
            )
        case .binaryPageTooLarge(let requested, let limit):
            return RivetStructuredError(
                code: "workbench.binary.page-too-large",
                stage: "hex-read",
                message: "Requested hex page of \(requested) bytes exceeds the maximum page size of \(limit) bytes.",
                nextAction: "Request a bounded hex page of \(limit) bytes or fewer."
            )
        case .binaryPatchRejected(let reason):
            return RivetStructuredError(
                code: "workbench.binary.patch-rejected",
                stage: "patch-preview",
                message: "Binary patch rejected: \(reason)",
                nextAction: "Review offsets, expected bytes, file digest, and fixed-size constraints before retrying."
            )
        case .binaryPatchVerificationFailed(let expectedSHA256, let actualSHA256):
            return RivetStructuredError(
                code: "workbench.binary.verification-failed",
                stage: "patch-verify",
                message: "Binary digest verification failed: expected \(expectedSHA256), observed \(actualSHA256).",
                nextAction: "Restore from the immutable backup copy and re-verify the input artifact."
            )
        case .binaryBackupMissing(let path):
            return RivetStructuredError(
                code: "workbench.binary.backup-missing",
                stage: "patch-restore",
                message: "Immutable backup file is missing at '\(path)'.",
                nextAction: "Re-import or copy from the project's immutable Originals folder."
            )
        case .binaryIOFailed(let stage, let reason):
            return RivetStructuredError(
                code: "workbench.binary.io-failed",
                stage: stage,
                message: "Binary I/O failed during \(stage): \(reason).",
                nextAction: "Verify file permissions and scratch storage availability."
            )
        case .gitRepositoryNotInitialized(let path):
            return RivetStructuredError(
                code: "workbench.git.not-initialized",
                stage: "git-open",
                message: "No local Git repository found at '\(path)'.",
                nextAction: "Initialize a local repository before staging or committing files."
            )
        case .gitCommitNotFound(let id):
            return RivetStructuredError(
                code: "workbench.git.commit-not-found",
                stage: "git-lookup",
                message: "Local commit snapshot '\(id)' does not exist.",
                nextAction: "Inspect local commit history and choose a recorded commit identifier."
            )
        case .gitInvalidReference(let name):
            return RivetStructuredError(
                code: "workbench.git.invalid-ref",
                stage: "git-validation",
                message: "Invalid branch or reference name '\(name)'.",
                nextAction: "Use a valid local Git branch name without '..', whitespace, or control characters."
            )
        case .gitNothingToCommit:
            return RivetStructuredError(
                code: "workbench.git.nothing-to-commit",
                stage: "git-commit",
                message: "No staged changes are ready to commit.",
                nextAction: "Stage one or more modified, added, or deleted files before creating a commit."
            )
        case .gitOperationFailed(let stage, let reason):
            return RivetStructuredError(
                code: "workbench.git.operation-failed",
                stage: stage,
                message: "Local Git operation failed during \(stage): \(reason).",
                nextAction: "Verify workspace permissions and repository integrity."
            )
        case .sdkProprietaryRedistributionForbidden(let reason):
            return RivetStructuredError(
                code: "workbench.sdk.proprietary-forbidden",
                stage: "sdk-policy",
                message: "Refused SDK installation: \(reason)",
                nextAction: "Import an authorized user-supplied SDK or open-source toolchain directly."
            )
        case .sdkManifestInvalid(let reason):
            return RivetStructuredError(
                code: "workbench.sdk.manifest-invalid",
                stage: "sdk-manifest",
                message: "Invalid SDK manifest: \(reason)",
                nextAction: "Provide complete SDK metadata with a valid 64-character SHA-256 hex digest."
            )
        case .sdkDigestMismatch(let expected, let actual):
            return RivetStructuredError(
                code: "workbench.sdk.digest-mismatch",
                stage: "sdk-verify",
                message: "SDK SHA-256 verification failed: expected \(expected), computed \(actual). Previous SDK preserved.",
                nextAction: "Re-download or re-export the SDK artifact and verify its published checksum."
            )
        case .sdkInstallFailed(let stage, let reason, let rolledBack):
            let rollbackNote = rolledBack ? " Previous working SDK was preserved." : ""
            return RivetStructuredError(
                code: "workbench.sdk.install-failed",
                stage: stage,
                message: "SDK installation failed during \(stage): \(reason).\(rollbackNote)",
                nextAction: "Verify disk space and source permissions before retrying the import."
            )
        case .buildFixtureGenerationFailed(let reason):
            return RivetStructuredError(
                code: "workbench.build.fixture-failed",
                stage: "fixture-generate",
                message: "Failed to generate build proof fixture: \(reason).",
                nextAction: "Ensure the destination directory is writable and retry."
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
