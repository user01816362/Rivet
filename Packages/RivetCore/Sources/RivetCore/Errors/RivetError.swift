import Foundation

/// Structured, user- and agent-readable error record with a failed stage and concrete next action.
public struct RivetStructuredError: Error, LocalizedError, Codable, Hashable, Sendable {
    public let code: String
    public let stage: String
    public let message: String
    public let nextAction: String?

    public init(
        code: String,
        stage: String,
        message: String,
        nextAction: String? = nil
    ) {
        self.code = code
        self.stage = stage
        self.message = message
        self.nextAction = nextAction
    }

    public var errorDescription: String? {
        message
    }

    public var recoverySuggestion: String? {
        nextAction
    }
}

/// Core low-level errors thrown by `RivetCore` path validation, bounded I/O, hashing,
/// APFS storage, workspace layout, compression, and Keychain operations.
public enum RivetCoreError: Error, LocalizedError, Equatable, Hashable, Sendable {
    // Path & symlink validation
    case pathTraversal(path: String)
    case invalidPathComponent(component: String)
    case symlinkEscape(path: String, resolvedPath: String, rootPath: String)

    // Bounded file reading
    case fileOpenFailed(path: String, errnoCode: Int32)
    case notRegularFile(path: String)
    case readLimitExceeded(requested: Int, limit: Int)
    case offsetOutOfBounds(offset: UInt64, requested: Int, fileSize: UInt64)
    case arithmeticOverflow(context: String)
    case readFailed(path: String, errnoCode: Int32)
    case shortRead(path: String, expected: Int, actual: Int)

    // Hashing
    case hashFailed(path: String, reason: String)

    // APFS & storage
    case cloneOrCopyFailed(source: String, destination: String, errnoCode: Int32, message: String)
    case backupExclusionFailed(path: String, reason: String)

    // Keychain
    case keychainError(operation: String, status: Int32)
    case keychainEncodingError(account: String)

    // Workspace layout & fixtures
    case workspaceLayoutError(path: String, reason: String)
    case immutableOriginalConflict(digest: String, existingPath: String)
    case compressionFailed(reason: String)

    /// Converts this error into a `RivetStructuredError` suitable for task logs and chat cards.
    public var structured: RivetStructuredError {
        switch self {
        case .pathTraversal(let path):
            return RivetStructuredError(
                code: "core.path.traversal",
                stage: "path-validation",
                message: "Rejected unsafe path '\(path)' that attempts to escape the allowed root.",
                nextAction: "Use a clean relative path without '..', leading '/', backslashes, or NUL bytes."
            )
        case .invalidPathComponent(let component):
            return RivetStructuredError(
                code: "core.path.invalid-component",
                stage: "path-validation",
                message: "Rejected invalid path component '\(component)'.",
                nextAction: "Provide a single filename component without separators or control characters."
            )
        case .symlinkEscape(let path, let resolvedPath, let rootPath):
            return RivetStructuredError(
                code: "core.path.symlink-escape",
                stage: "path-validation",
                message: "Symbolic link '\(path)' resolves to '\(resolvedPath)', outside root '\(rootPath)'.",
                nextAction: "Remove or replace the escaping symbolic link before continuing."
            )
        case .fileOpenFailed(let path, let errnoCode):
            return RivetStructuredError(
                code: "core.io.open-failed",
                stage: "bounded-read",
                message: "Unable to open '\(path)' (errno \(errnoCode)).",
                nextAction: "Verify the file exists and is readable inside the workspace."
            )
        case .notRegularFile(let path):
            return RivetStructuredError(
                code: "core.io.not-regular-file",
                stage: "bounded-read",
                message: "Path '\(path)' is not a regular file.",
                nextAction: "Select a regular file rather than a directory, FIFO, or special device."
            )
        case .readLimitExceeded(let requested, let limit):
            return RivetStructuredError(
                code: "core.io.read-limit-exceeded",
                stage: "bounded-read",
                message: "Requested read of \(requested) bytes exceeds the single-read limit of \(limit) bytes.",
                nextAction: "Stream the file in smaller bounded chunks."
            )
        case .offsetOutOfBounds(let offset, let requested, let fileSize):
            return RivetStructuredError(
                code: "core.io.offset-out-of-bounds",
                stage: "bounded-read",
                message: "Read of \(requested) bytes at offset \(offset) exceeds file size \(fileSize).",
                nextAction: "Check binary header offsets against the verified file size."
            )
        case .arithmeticOverflow(let context):
            return RivetStructuredError(
                code: "core.io.arithmetic-overflow",
                stage: "bounded-read",
                message: "Integer overflow while computing bounds for \(context).",
                nextAction: "Treat the file header or offset table as malformed."
            )
        case .readFailed(let path, let errnoCode):
            return RivetStructuredError(
                code: "core.io.read-failed",
                stage: "bounded-read",
                message: "Read failed on '\(path)' (errno \(errnoCode)).",
                nextAction: "Verify disk integrity and retry the read."
            )
        case .shortRead(let path, let expected, let actual):
            return RivetStructuredError(
                code: "core.io.short-read",
                stage: "bounded-read",
                message: "Short read on '\(path)': expected \(expected) bytes, received \(actual).",
                nextAction: "Re-import or verify that the file was not truncated."
            )
        case .hashFailed(let path, let reason):
            return RivetStructuredError(
                code: "core.hash.failed",
                stage: "hashing",
                message: "Failed to hash '\(path)': \(reason).",
                nextAction: "Confirm the path is accessible and contains readable files."
            )
        case .cloneOrCopyFailed(let source, let destination, let errnoCode, let message):
            return RivetStructuredError(
                code: "core.storage.clone-or-copy-failed",
                stage: "storage",
                message: "Failed to clone or copy '\(source)' to '\(destination)' (errno \(errnoCode)): \(message).",
                nextAction: "Check available disk space, destination existence, and filesystem permissions."
            )
        case .backupExclusionFailed(let path, let reason):
            return RivetStructuredError(
                code: "core.storage.backup-exclusion-failed",
                stage: "storage",
                message: "Failed to update backup exclusion for '\(path)': \(reason).",
                nextAction: "Ensure the target directory exists before setting backup attributes."
            )
        case .keychainError(let operation, let status):
            return RivetStructuredError(
                code: "core.security.keychain-error",
                stage: "keychain",
                message: "Keychain \(operation) operation failed with OSStatus \(status).",
                nextAction: "Unlock the device and retry credential access."
            )
        case .keychainEncodingError(let account):
            return RivetStructuredError(
                code: "core.security.keychain-encoding",
                stage: "keychain",
                message: "Unable to encode or decode credential payload for account '\(account)'.",
                nextAction: "Re-enter the credential using valid UTF-8 text."
            )
        case .workspaceLayoutError(let path, let reason):
            return RivetStructuredError(
                code: "core.workspace.layout-error",
                stage: "workspace",
                message: "Workspace layout error at '\(path)': \(reason).",
                nextAction: "Verify workspace directory permissions and retry."
            )
        case .immutableOriginalConflict(let digest, let existingPath):
            return RivetStructuredError(
                code: "core.workspace.original-conflict",
                stage: "workspace",
                message: "Original artifact conflict for digest \(digest) at '\(existingPath)'.",
                nextAction: "Inspect the existing immutable original before re-importing."
            )
        case .compressionFailed(let reason):
            return RivetStructuredError(
                code: "core.compression.failed",
                stage: "compression",
                message: "Compression failed: \(reason).",
                nextAction: "Retry with valid uncompressed input or store the entry uncompressed."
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
