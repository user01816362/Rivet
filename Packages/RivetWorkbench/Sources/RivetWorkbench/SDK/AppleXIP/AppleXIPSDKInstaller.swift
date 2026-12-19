import Foundation
import RivetCore

/// Lifecycle phases reported during SDK acquisition, extraction, verification, and installation.
public enum SDKInstallPhase: String, Codable, Equatable, Hashable, Sendable {
    case idle
    case preparing
    case downloading
    case extracting
    case normalizingTBDs
    case verifying
    case installing
    case paused
    case cancelled
    case installed
    case failed
}

/// Progress snapshot emitted during SDK download, extraction, or installation.
public struct SDKInstallProgress: Equatable, Sendable {
    public let phase: SDKInstallPhase
    public let completedBytes: Int64
    public let totalBytes: Int64
    public let completedFiles: Int
    public let totalFiles: Int
    public let detail: String

    public var fractionCompleted: Double {
        if totalBytes > 0 {
            let ratio = Double(completedBytes) / Double(totalBytes)
            guard ratio.isFinite else { return 0 }
            return min(max(ratio, 0), 1)
        }
        if totalFiles > 0 {
            let ratio = Double(completedFiles) / Double(totalFiles)
            guard ratio.isFinite else { return 0 }
            return min(max(ratio, 0), 1)
        }
        return phase == .installed ? 1.0 : 0.0
    }

    public init(
        phase: SDKInstallPhase,
        completedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        completedFiles: Int = 0,
        totalFiles: Int = 0,
        detail: String = ""
    ) {
        self.phase = phase
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.detail = detail
    }
}

/// Persisted resumable journal stored inside an active `.xip` staging directory.
public struct AppleXIPInstallJournal: Codable, Equatable, Sendable {
    public var indexSHA256: String
    public var completedPaths: Set<String>
    public var updatedAt: Date

    public init(indexSHA256: String, completedPaths: Set<String> = [], updatedAt: Date = Date()) {
        self.indexSHA256 = indexSHA256
        self.completedPaths = completedPaths
        self.updatedAt = updatedAt
    }
}

/// Actor orchestrating official Apple Sign-In `.xip` HTTP byte-range SDK downloads with
/// resumable journaling, up to 4 concurrent range fetches, per-file SHA-256 verification
/// after `.tbd` normalization, free-space enforcement, Pause/Resume/Cancel, and atomic swap.
public actor AppleXIPSDKInstaller {
    private let sdkManager: SDKManager
    private let transport: any AppleRangeTransport
    private let maxConcurrency: Int
    private let freeSpaceProvider: @Sendable (URL) -> Int64?

    private var activeTask: Task<InstalledSDKRecord, Error>?
    private var activeStagingDir: URL?
    private var pauseRequested = false
    private var cancelRequested = false
    public private(set) var currentPhase: SDKInstallPhase = .idle

    public init(
        sdkManager: SDKManager,
        transport: (any AppleRangeTransport)? = nil,
        maxConcurrency: Int = 4,
        freeSpaceProvider: (@Sendable (URL) -> Int64?)? = nil
    ) {
        self.sdkManager = sdkManager
        self.transport = transport ?? EphemeralAppleRangeTransport()
        self.maxConcurrency = max(1, min(maxConcurrency, 4))
        self.freeSpaceProvider = freeSpaceProvider ?? Self.defaultFreeSpaceBytes
    }

    /// Pauses an active install while preserving the staging directory and journal for resume.
    public func pause() {
        pauseRequested = true
        activeTask?.cancel()
        currentPhase = .paused
    }

    /// Cancels an active install and deletes the staging directory and journal.
    public func cancel() async {
        cancelRequested = true
        pauseRequested = false
        let task = activeTask
        task?.cancel()
        _ = try? await task?.value
        if let dir = activeStagingDir {
            try? FileManager.default.removeItem(at: dir)
        }
        activeStagingDir = nil
        currentPhase = .cancelled
    }

    /// Downloads, decodes, transforms `.tbd` files, SHA-256 verifies every file, and atomically
    /// installs the SDK into `sdkManager`. Resumes cleanly from any persisted staging journal.
    public func install(
        index: AppleXIPSDKIndex,
        pin: AppleSDKPin? = nil,
        session: any AppleSessionProvider,
        networkOptOut: Bool = false,
        onProgress: (@Sendable (SDKInstallProgress) -> Void)? = nil
    ) async throws -> InstalledSDKRecord {
        guard !networkOptOut else {
            currentPhase = .failed
            throw AppleXIPInstallError.networkOptOutEnabled
        }
        pauseRequested = false
        cancelRequested = false

        let task = Task<InstalledSDKRecord, Error> {
            try await runInstall(index: index, pin: pin, session: session, onProgress: onProgress)
        }
        activeTask = task
        defer { activeTask = nil }

        do {
            let record = try await task.value
            currentPhase = .installed
            return record
        } catch {
            if pauseRequested {
                currentPhase = .paused
                onProgress?(SDKInstallProgress(phase: .paused, detail: "Download paused; progress saved."))
                throw AppleXIPInstallError.paused
            }
            if cancelRequested || error is CancellationError {
                if let dir = activeStagingDir {
                    try? FileManager.default.removeItem(at: dir)
                }
                activeStagingDir = nil
                currentPhase = .cancelled
                onProgress?(SDKInstallProgress(phase: .cancelled, detail: "Download cancelled."))
                throw AppleXIPInstallError.cancelled
            }
            currentPhase = .failed
            throw error
        }
    }

    // MARK: - Core Orchestration

    private func runInstall(
        index: AppleXIPSDKIndex,
        pin: AppleSDKPin?,
        session: any AppleSessionProvider,
        onProgress: (@Sendable (SDKInstallProgress) -> Void)?
    ) async throws -> InstalledSDKRecord {
        try index.validate()
        let fm = FileManager.default
        try fm.createDirectory(at: sdkManager.sdksRootURL, withIntermediateDirectories: true)

        let slug = SafePath.sanitizedSlug("\(index.sdkName)-\(index.sdkVersion)", fallback: "iphoneos")
        let stagingDir = try SafePath.resolve(relativePath: ".xip-staging-\(slug)", inside: sdkManager.sdksRootURL)
        let payloadDir = stagingDir.appendingPathComponent("sdk", isDirectory: true)
        let journalURL = stagingDir.appendingPathComponent(".journal.json", isDirectory: false)
        activeStagingDir = stagingDir

        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)

        let indexKey = pin?.expectedIndexSHA256 ?? "\(index.sdkName)-\(index.sdkVersion)-\(index.xcodeBuild)"
        var journal = loadJournal(at: journalURL, expectedKey: indexKey)
        if journal.indexSHA256 != indexKey {
            try? fm.removeItem(at: payloadDir)
            try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
            journal = AppleXIPInstallJournal(indexSHA256: indexKey)
        }

        let runs = index.groupedChunkRuns(excludingCompletedPaths: journal.completedPaths)
        let totalDownload = Int64(max(index.totals.downloadBytes, runs.reduce(0) { $0 + $1.byteCount }))
        let remainingDownload = Int64(runs.reduce(0) { $0 + $1.byteCount })
        let initialCompletedBytes = max(0, totalDownload - remainingDownload)
        let totalFiles = index.fileEntries.count

        currentPhase = .preparing
        onProgress?(SDKInstallProgress(
            phase: .preparing,
            completedBytes: initialCompletedBytes,
            totalBytes: totalDownload,
            completedFiles: journal.completedPaths.count,
            totalFiles: totalFiles,
            detail: "Checking available storage and session."
        ))

        try ensureFreeSpace(forDownloadBytes: remainingDownload)

        let journalState = LockedJournalRecorder(journal: journal, journalURL: journalURL)
        let writer = try XIPStagingEntryWriter(root: payloadDir) { committedPath in
            journalState.record(path: committedPath)
        }
        try writer.createDirectoriesAndSymlinks(index.entries)

        if !runs.isEmpty {
            let cookie = try await session.downloadCookie()
            currentPhase = .downloading
            let tracker = LockedProgressTracker(
                completedBytes: initialCompletedBytes,
                totalBytes: totalDownload,
                completedFiles: journal.completedPaths.count,
                totalFiles: totalFiles,
                emit: onProgress
            )
            tracker.emitNow(phase: .downloading, detail: "Fetching \(runs.count) byte-range runs.")

            let downloadURL = pin?.xipDownloadURL ?? index.xip.url
            let transport = self.transport
            let limit = self.maxConcurrency

            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    var nextIndex = 0
                    func enqueueNext() {
                        guard nextIndex < runs.count else { return }
                        let run = runs[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            try await Self.fetchAndDecodeRun(
                                run,
                                url: downloadURL,
                                index: index,
                                cookie: cookie,
                                transport: transport,
                                writer: writer,
                                tracker: tracker
                            )
                            journalState.persist()
                        }
                    }
                    for _ in 0..<limit { enqueueNext() }
                    while try await group.next() != nil {
                        try Task.checkCancellation()
                        enqueueNext()
                    }
                }
            } catch {
                journalState.persist()
                throw error
            }
            journalState.persist()
        }

        let completedSnapshot = journalState.snapshot().completedPaths
        let expectedPaths = Set(index.fileEntries.map(\.path))
        guard expectedPaths.isSubset(of: completedSnapshot) else {
            throw AppleXIPInstallError.corruptDownload("One or more indexed SDK files were not verified.")
        }

        currentPhase = .installing
        onProgress?(SDKInstallProgress(
            phase: .installing,
            completedBytes: totalDownload,
            totalBytes: totalDownload,
            completedFiles: totalFiles,
            totalFiles: totalFiles,
            detail: "Committing verified Apple SDK atomically."
        ))

        let metadata = try SDKSettingsParser.locateAndParseSDK(in: payloadDir)
        let record = try sdkManager.installPreparedSDKDirectory(
            from: metadata.sdkRootURL,
            metadata: metadata,
            provenance: "Official Apple Xcode \(pin?.xcodeVersion ?? index.xcodeBuild) XIP (byte-range verified)",
            sourceKind: .appleOfficialXIP,
            sourceArchiveSHA256: pin?.expectedIndexSHA256,
            tbdNormalizedForArm64: index.entries.contains { $0.transform == .tbdArm64 }
        )

        try? fm.removeItem(at: stagingDir)
        activeStagingDir = nil
        onProgress?(SDKInstallProgress(
            phase: .installed,
            completedBytes: totalDownload,
            totalBytes: totalDownload,
            completedFiles: totalFiles,
            totalFiles: totalFiles,
            detail: "Installed \(record.name)."
        ))
        return record
    }

    private func ensureFreeSpace(forDownloadBytes downloadBytes: Int64) throws {
        guard downloadBytes > 0 else { return }
        let (needed, overflow) = downloadBytes.addingReportingOverflow(downloadBytes / 2)
        let requiredBytes = overflow ? Int64.max : needed
        if let available = freeSpaceProvider(sdkManager.sdksRootURL), available < requiredBytes {
            throw AppleXIPInstallError.insufficientStorage(neededBytes: requiredBytes, availableBytes: available)
        }
    }

    private static func fetchAndDecodeRun(
        _ run: AppleXIPSDKIndex.ChunkRun,
        url: URL,
        index: AppleXIPSDKIndex,
        cookie: AppleDownloadCookie,
        transport: any AppleRangeTransport,
        writer: XIPStagingEntryWriter,
        tracker: LockedProgressTracker
    ) async throws {
        let retryDelaysNS: [UInt64] = [500_000_000, 1_500_000_000]
        for attempt in 0...retryDelaysNS.count {
            let decoder = PBZXRunDecoder(chunks: run.chunks)
            let extractor = CPIOODCExtractor(index: index, files: run.files, sink: writer)
            var receivedThisAttempt: Int64 = 0
            do {
                try Task.checkCancellation()
                let response: AppleRangeStreamResponse
                do {
                    response = try await transport.fetchRange(url: url, range: run.byteRange, cookie: cookie)
                } catch {
                    throw AppleHTTPResponseClassifier.classifyError(error)
                }
                if let failure = AppleHTTPResponseClassifier.classify(response.info, requested: run.byteRange) {
                    response.cancel()
                    throw failure
                }
                do {
                    for try await chunk in response.body {
                        try Task.checkCancellation()
                        try chunk.withUnsafeBytes { raw in
                            try decoder.feed(raw) { event in
                                if case .data(let offset, let bytes) = event {
                                    try extractor.consume(offset: offset, bytes: bytes)
                                }
                            }
                        }
                        receivedThisAttempt += Int64(chunk.count)
                        tracker.addBytes(Int64(chunk.count))
                    }
                    try decoder.finish()
                    try extractor.finish()
                    tracker.addFiles(run.files.count)
                    return
                } catch {
                    response.cancel()
                    extractor.abort()
                    throw mapDecodeError(error)
                }
            } catch let installErr as AppleXIPInstallError where installErr.isTransient && attempt < retryDelaysNS.count {
                tracker.addBytes(-receivedThisAttempt)
                try await Task.sleep(nanoseconds: retryDelaysNS[attempt])
            }
        }
    }

    private static func mapDecodeError(_ error: Error) -> AppleXIPInstallError {
        if let err = error as? AppleXIPInstallError { return err }
        if error is PBZXRunDecoder.Failure || error is CPIOODCExtractor.Failure {
            return .corruptDownload("\(error)")
        }
        return AppleHTTPResponseClassifier.classifyError(error)
    }

    private func loadJournal(at url: URL, expectedKey: String) -> AppleXIPInstallJournal {
        guard let data = try? Data(contentsOf: url) else {
            return AppleXIPInstallJournal(indexSHA256: expectedKey)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(AppleXIPInstallJournal.self, from: data))
            ?? AppleXIPInstallJournal(indexSHA256: expectedKey)
    }

    private static func defaultFreeSpaceBytes(near url: URL) -> Int64? {
        APFSStorageHelper.measureDirectory(at: url).volumeAvailableBytes
    }
}
