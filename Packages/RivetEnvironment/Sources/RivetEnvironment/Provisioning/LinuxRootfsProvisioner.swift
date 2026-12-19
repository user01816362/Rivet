import Foundation
import RivetCore

/// Live progress phase emitted while provisioning an ARM64 Linux rootfs archive.
public enum LinuxProvisioningPhase: Codable, Hashable, Sendable {
    case downloading(bytesReceived: UInt64, totalBytes: UInt64?)
    case verifyingDigest
    case extractingRootfs
    case completed(rootfsURL: URL, sha256: String, state: LinuxRuntimeSupportState)
    case failed(reason: String)
}

/// Verified outcome of provisioning an ARM64 Linux rootfs into a host-owned lease directory.
public struct LinuxProvisioningResult: Codable, Hashable, Sendable {
    public let leaseID: String
    public let imageID: String
    public let rootfsDirectoryURL: URL
    public let archiveSHA256: String
    public let extractedFileCount: Int
    public let runtimeState: LinuxRuntimeSupportState

    public init(
        leaseID: String,
        imageID: String,
        rootfsDirectoryURL: URL,
        archiveSHA256: String,
        extractedFileCount: Int,
        runtimeState: LinuxRuntimeSupportState
    ) {
        self.leaseID = leaseID
        self.imageID = imageID
        self.rootfsDirectoryURL = rootfsDirectoryURL
        self.archiveSHA256 = archiveSHA256
        self.extractedFileCount = extractedFileCount
        self.runtimeState = runtimeState
    }
}

/// Structured errors thrown during Linux rootfs download, verification, or extraction.
public enum LinuxProvisioningError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case networkOptOutBlocked
    case unsupportedArchiveFormat(String)
    case downloadFailed(String)
    case digestMismatch(expected: String, actual: String)
    case decompressionFailed(String)
    case tarFormatError(String)
    case pathTraversalBlocked(String)

    public var structured: RivetStructuredError {
        switch self {
        case .networkOptOutBlocked:
            return RivetStructuredError(
                code: "env.linux.network-opt-out",
                stage: "linux-download",
                message: "Cannot download ARM64 Linux rootfs because network opt-out mode is enabled.",
                nextAction: "Disable network opt-out or provide a previously cached verified archive."
            )
        case .unsupportedArchiveFormat(let name):
            return RivetStructuredError(
                code: "env.linux.unsupported-format",
                stage: "linux-extract",
                message: "Unsupported archive format '\(name)'. Expected .tar.gz, .tar.xz, or .tar.",
                nextAction: "Select a supported ARM64 rootfs image from LinuxImageCatalog."
            )
        case .downloadFailed(let reason):
            return RivetStructuredError(
                code: "env.linux.download-failed",
                stage: "linux-download",
                message: "Linux rootfs download failed: \(reason)",
                nextAction: "Verify network connectivity and retry provisioning."
            )
        case .digestMismatch(let expected, let actual):
            return RivetStructuredError(
                code: "env.linux.digest-mismatch",
                stage: "linux-verify",
                message: "SHA-256 verification failed: expected \(expected), got \(actual).",
                nextAction: "Delete the corrupted download and re-fetch from the pinned URL."
            )
        case .decompressionFailed(let reason):
            return RivetStructuredError(
                code: "env.linux.decompress-failed",
                stage: "linux-extract",
                message: "Archive decompression failed: \(reason)",
                nextAction: "Verify archive integrity and available disk space."
            )
        case .tarFormatError(let reason):
            return RivetStructuredError(
                code: "env.linux.tar-format-error",
                stage: "linux-extract",
                message: "Tar archive parsing failed: \(reason)",
                nextAction: "Verify the rootfs image is a standard POSIX USTAR/PAX tar archive."
            )
        case .pathTraversalBlocked(let path):
            return RivetStructuredError(
                code: "env.linux.path-traversal",
                stage: "linux-extract",
                message: "Blocked unsafe tar path or escaping symlink '\(path)'.",
                nextAction: "Reject untrusted rootfs archives containing paths outside the root."
            )
        }
    }

    public var errorDescription: String? { structured.message }
    public var recoverySuggestion: String? { structured.nextAction }
}

/// Downloads, SHA-256 verifies, and extracts ARM64 Linux `.tar.gz`/`.tar.xz` rootfs archives
/// into `CleanupTransactionCoordinator`'s host-owned lease directory while honoring `networkOptOut`.
public actor LinuxRootfsProvisioner {
    private let coordinator: CleanupTransactionCoordinator
    private var activeTasks: [String: Task<LinuxProvisioningResult, Error>] = [:]
    private var statesByLeaseID: [String: LinuxRuntimeSupportState] = [:]

    public init(coordinator: CleanupTransactionCoordinator) {
        self.coordinator = coordinator
    }

    public func runtimeState(forLeaseID leaseID: String) -> LinuxRuntimeSupportState {
        statesByLeaseID[leaseID] ?? .rootfsNotDownloaded
    }

    /// Cancels an active provisioning job for `leaseID`.
    public func cancel(leaseID: String) {
        activeTasks[leaseID]?.cancel()
        activeTasks.removeValue(forKey: leaseID)
    }

    /// Downloads (if not provided locally via `localArchiveURL`), verifies SHA-256, and extracts
    /// `image` into the host-owned working directory for `leaseID`, emitting live progress phases.
    public func provision(
        image: VerifiedLinuxImage,
        leaseID: String,
        networkOptOut: Bool,
        localArchiveURL: URL? = nil,
        onPhase: (@Sendable (LinuxProvisioningPhase) -> Void)? = nil
    ) async throws -> LinuxProvisioningResult {
        if localArchiveURL == nil && networkOptOut {
            onPhase?(.failed(reason: LinuxProvisioningError.networkOptOutBlocked.structured.message))
            throw LinuxProvisioningError.networkOptOutBlocked
        }

        let workingDir = try await coordinator.workingDirectoryURL(for: leaseID)
        let rootfsDir = workingDir.appendingPathComponent("rootfs", isDirectory: true)
        statesByLeaseID[leaseID] = .downloading(progress: 0)

        let task = Task<LinuxProvisioningResult, Error> {
            let archiveURL: URL
            var shouldDeleteTempArchive = false

            if let localArchiveURL {
                archiveURL = localArchiveURL
            } else {
                let stagedArchive = workingDir.appendingPathComponent(
                    ".download-\(UUID().uuidString.lowercased())-\(SafePath.sanitizedFilename(image.sourceURL.lastPathComponent, fallback: "rootfs.tar.gz"))"
                )
                try await Self.downloadFile(
                    from: image.sourceURL,
                    to: stagedArchive,
                    expectedBytes: image.downloadBytes,
                    onProgress: { received, total in
                        onPhase?(.downloading(bytesReceived: received, totalBytes: total))
                    }
                )
                archiveURL = stagedArchive
                shouldDeleteTempArchive = true
            }

            defer {
                if shouldDeleteTempArchive {
                    try? FileManager.default.removeItem(at: archiveURL)
                }
            }

            try Task.checkCancellation()
            onPhase?(.verifyingDigest)

            let computedSHA256 = try StreamingHasher.sha256Hex(ofFileAt: archiveURL)
            if image.hasValidExpectedSHA256 {
                let expectedLower = image.expectedSHA256.lowercased()
                guard computedSHA256 == expectedLower else {
                    throw LinuxProvisioningError.digestMismatch(expected: expectedLower, actual: computedSHA256)
                }
            }

            try Task.checkCancellation()
            onPhase?(.extractingRootfs)

            let extractedCount = try TarArchiveExtractor.extractArchive(
                at: archiveURL,
                to: rootfsDir
            )

            let finalState: LinuxRuntimeSupportState = .rootfsExtractedAwaitingRuntime
            onPhase?(.completed(rootfsURL: rootfsDir, sha256: computedSHA256, state: finalState))
            return LinuxProvisioningResult(
                leaseID: leaseID,
                imageID: image.id,
                rootfsDirectoryURL: rootfsDir,
                archiveSHA256: computedSHA256,
                extractedFileCount: extractedCount,
                runtimeState: finalState
            )
        }

        activeTasks[leaseID] = task
        do {
            let result = try await task.value
            activeTasks.removeValue(forKey: leaseID)
            statesByLeaseID[leaseID] = result.runtimeState
            return result
        } catch {
            activeTasks.removeValue(forKey: leaseID)
            statesByLeaseID[leaseID] = .rootfsNotDownloaded
            onPhase?(.failed(reason: error.localizedDescription))
            throw error
        }
    }

    /// Convenience `AsyncStream<LinuxProvisioningPhase>` wrapper around `provision(...)`.
    public func provisionWithProgressStream(
        image: VerifiedLinuxImage,
        leaseID: String,
        networkOptOut: Bool,
        localArchiveURL: URL? = nil
    ) -> AsyncStream<LinuxProvisioningPhase> {
        AsyncStream { continuation in
            let runner = Task {
                do {
                    _ = try await self.provision(
                        image: image,
                        leaseID: leaseID,
                        networkOptOut: networkOptOut,
                        localArchiveURL: localArchiveURL,
                        onPhase: { phase in
                            continuation.yield(phase)
                        }
                    )
                } catch {
                    continuation.yield(.failed(reason: error.localizedDescription))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                runner.cancel()
            }
        }
    }

    /// Direct archive extraction helper for verifying `.tar`, `.tar.gz`, and `.tar.xz` archives
    /// safely inside a confined root directory.
    public static func extractTarArchive(from archiveURL: URL, to destinationRoot: URL) throws -> Int {
        try TarArchiveExtractor.extractArchive(at: archiveURL, to: destinationRoot)
    }

    // MARK: - Real URLSession Download With Progress & Cancellation

    private static func downloadFile(
        from remoteURL: URL,
        to destinationURL: URL,
        expectedBytes: UInt64,
        onProgress: @escaping @Sendable (UInt64, UInt64?) -> Void
    ) async throws {
        let delegate = RootfsDownloadDelegate(
            destinationURL: destinationURL,
            fallbackTotalBytes: expectedBytes > 0 ? expectedBytes : nil,
            onProgress: onProgress
        )
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task = session.downloadTask(with: remoteURL)
        try await withTaskCancellationHandler {
            try await delegate.start(task: task)
        } onCancel: {
            task.cancel()
        }
    }
}

private final class RootfsDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let fallbackTotalBytes: UInt64?
    private let onProgress: @Sendable (UInt64, UInt64?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    init(
        destinationURL: URL,
        fallbackTotalBytes: UInt64?,
        onProgress: @escaping @Sendable (UInt64, UInt64?) -> Void
    ) {
        self.destinationURL = destinationURL
        self.fallbackTotalBytes = fallbackTotalBytes
        self.onProgress = onProgress
    }

    func start(task: URLSessionDownloadTask) async throws {
        try await withCheckedThrowingContinuation { cont in
            lock.withLock { self.continuation = cont }
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let received = totalBytesWritten > 0 ? UInt64(totalBytesWritten) : 0
        let total: UInt64? = totalBytesExpectedToWrite > 0
            ? UInt64(totalBytesExpectedToWrite)
            : fallbackTotalBytes
        onProgress(received, total)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            complete(with: .failure(LinuxProvisioningError.downloadFailed("HTTP status \(http.statusCode)")))
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            complete(with: .success(()))
        } catch {
            complete(with: .failure(LinuxProvisioningError.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            complete(with: .failure(CancellationError()))
        } else {
            complete(with: .failure(LinuxProvisioningError.downloadFailed(error.localizedDescription)))
        }
    }

    private func complete(with result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(with: result)
    }
}
