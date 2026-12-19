import CryptoKit
import Darwin
import Foundation
import RivetCore

/// Writes verified SDK files from a `CPIOODCExtractor` stream into a staging directory.
/// Enforces strict root containment, applies `.tbd` arm64 normalization when indexed,
/// verifies exact SHA-256 per file before atomic rename, and reports committed paths.
internal final class XIPStagingEntryWriter: CPIOEntrySink, @unchecked Sendable {
    static let maxTransformBytes = 16 * 1024 * 1024

    let root: URL
    private let onCommitted: @Sendable (String) -> Void

    init(root: URL, onCommitted: @escaping @Sendable (String) -> Void) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root.resolvingSymlinksInPath()
        self.onCommitted = onCommitted
    }

    func createDirectoriesAndSymlinks(_ entries: [AppleXIPSDKIndex.Entry]) throws {
        let fm = FileManager.default
        for entry in entries where entry.kind == .dir {
            let dest = try SafePath.resolve(relativePath: entry.path, inside: root)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        }
        for entry in entries where entry.kind == .symlink {
            guard let target = entry.target else { continue }
            try AppleXIPSDKIndex.validateContainedSymlink(path: entry.path, target: target)
            let dest = try SafePath.resolve(relativePath: entry.path, inside: root)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) || (try? fm.attributesOfItem(atPath: dest.path)) != nil {
                try fm.removeItem(at: dest)
            }
            try fm.createSymbolicLink(atPath: dest.path, withDestinationPath: target)
        }
    }

    func open(_ entry: AppleXIPSDKIndex.Entry) throws -> any CPIOEntryOutput {
        let dest = try SafePath.resolve(relativePath: entry.path, inside: root)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try XIPStagingFileOutput(entry: entry, destination: dest, onCommitted: onCommitted)
    }
}

private final class XIPStagingFileOutput: CPIOEntryOutput {
    private let entry: AppleXIPSDKIndex.Entry
    private let destination: URL
    private let partURL: URL
    private let onCommitted: @Sendable (String) -> Void
    private var fd: Int32
    private var hasher = SHA256()
    private var transformBuffer: Data?

    init(
        entry: AppleXIPSDKIndex.Entry,
        destination: URL,
        onCommitted: @escaping @Sendable (String) -> Void
    ) throws {
        self.entry = entry
        self.destination = destination
        self.partURL = URL(fileURLWithPath: destination.path + ".part-\(UUID().uuidString.prefix(8))")
        self.onCommitted = onCommitted
        let opened = Darwin.open(partURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard opened >= 0 else {
            throw AppleXIPInstallError.writeFailed("Unable to open staged part file for \(entry.path)")
        }
        self.fd = opened
        if entry.transform == .tbdArm64 {
            self.transformBuffer = Data(capacity: min(entry.size ?? 0, XIPStagingEntryWriter.maxTransformBytes))
        }
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        if transformBuffer != nil {
            transformBuffer?.append(contentsOf: bytes)
            if (transformBuffer?.count ?? 0) > XIPStagingEntryWriter.maxTransformBytes {
                discard()
                throw AppleXIPInstallError.corruptDownload("TBD transform exceeded 16 MiB limit for \(entry.path)")
            }
        } else {
            try writeBytes(bytes)
        }
    }

    func close() throws {
        if let raw = transformBuffer {
            transformBuffer = nil
            guard let fixed = SDKTBDNormalizer.normalizeForXIPIndex(raw) else {
                discard()
                throw AppleXIPInstallError.corruptDownload("Invalid UTF-8 in TBD transform for \(entry.path)")
            }
            try fixed.withUnsafeBytes { try writeBytes($0) }
        }
        let closeResult = Darwin.close(fd)
        fd = -1
        guard closeResult == 0 else {
            discard()
            throw AppleXIPInstallError.writeFailed("Failed to close staged file \(entry.path)")
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let expected = (entry.sha256 ?? "").lowercased()
        guard digest == expected else {
            discard()
            throw AppleXIPInstallError.checksumMismatch(path: entry.path, expected: expected, actual: digest)
        }
        let perms = mode_t((entry.mode ?? 0o644) & 0o755)
        guard Darwin.chmod(partURL.path, perms) == 0, Darwin.rename(partURL.path, destination.path) == 0 else {
            discard()
            throw AppleXIPInstallError.writeFailed("Failed to finalize staged file \(entry.path)")
        }
        onCommitted(entry.path)
    }

    func discard() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        Darwin.unlink(partURL.path)
    }

    private func writeBytes(_ bytes: UnsafeRawBufferPointer) throws {
        hasher.update(bufferPointer: bytes)
        var rest = bytes[...]
        while !rest.isEmpty {
            let written = Darwin.write(fd, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else {
                discard()
                throw AppleXIPInstallError.writeFailed("Write failed for \(entry.path) (errno \(errno))")
            }
            rest = rest.dropFirst(written)
        }
    }
}

/// Thread-safe journal state persisted atomically across concurrent byte-range runs.
internal final class LockedJournalRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var journal: AppleXIPInstallJournal
    private let journalURL: URL

    init(journal: AppleXIPInstallJournal, journalURL: URL) {
        self.journal = journal
        self.journalURL = journalURL
    }

    func record(path: String) {
        lock.lock()
        journal.completedPaths.insert(path)
        journal.updatedAt = Date()
        lock.unlock()
    }

    func snapshot() -> AppleXIPInstallJournal {
        lock.lock()
        defer { lock.unlock() }
        return journal
    }

    func persist() {
        let current = snapshot()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(current) {
            try? data.write(to: journalURL, options: [.atomic])
        }
    }
}

/// Thread-safe byte and file progress aggregator throttled to 256 KiB updates.
internal final class LockedProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var completedBytes: Int64
    private let totalBytes: Int64
    private var completedFiles: Int
    private let totalFiles: Int
    private var lastReportedBytes: Int64
    private let emit: (@Sendable (SDKInstallProgress) -> Void)?

    init(
        completedBytes: Int64,
        totalBytes: Int64,
        completedFiles: Int,
        totalFiles: Int,
        emit: (@Sendable (SDKInstallProgress) -> Void)?
    ) {
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.lastReportedBytes = completedBytes
        self.emit = emit
    }

    func emitNow(phase: SDKInstallPhase, detail: String) {
        lock.lock()
        let snapshot = SDKInstallProgress(
            phase: phase,
            completedBytes: min(max(0, completedBytes), max(totalBytes, completedBytes)),
            totalBytes: totalBytes,
            completedFiles: completedFiles,
            totalFiles: totalFiles,
            detail: detail
        )
        lock.unlock()
        emit?(snapshot)
    }

    func addBytes(_ delta: Int64) {
        lock.lock()
        completedBytes = max(0, completedBytes + delta)
        let shouldEmit = (completedBytes - lastReportedBytes) >= 262_144 || completedBytes >= totalBytes
        var snapshot: SDKInstallProgress?
        if shouldEmit {
            lastReportedBytes = completedBytes
            snapshot = SDKInstallProgress(
                phase: .downloading,
                completedBytes: min(completedBytes, max(totalBytes, completedBytes)),
                totalBytes: totalBytes,
                completedFiles: completedFiles,
                totalFiles: totalFiles,
                detail: "Downloading SDK range chunks."
            )
        }
        lock.unlock()
        if let snapshot { emit?(snapshot) }
    }

    func addFiles(_ count: Int) {
        lock.lock()
        completedFiles += count
        let snapshot = SDKInstallProgress(
            phase: .downloading,
            completedBytes: min(completedBytes, max(totalBytes, completedBytes)),
            totalBytes: totalBytes,
            completedFiles: min(completedFiles, max(totalFiles, completedFiles)),
            totalFiles: totalFiles,
            detail: "Verified \(completedFiles)/\(totalFiles) SDK files."
        )
        lock.unlock()
        emit?(snapshot)
    }
}
