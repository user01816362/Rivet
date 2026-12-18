import Darwin
import Foundation
import RivetCore

/// Process-wide per-project lock and sequence coordinator preventing concurrent `index.json`
/// read-modify-write races or colliding sequence numbers across `CheckpointStore` instances.
private final class CheckpointLockCoordinator: @unchecked Sendable {
    static let shared = CheckpointLockCoordinator()

    private let tableLock = NSLock()
    private var locksByProjectPath: [String: NSLock] = [:]
    private var lastIssuedSequenceByProjectPath: [String: Int] = [:]

    func projectLock(for projectDir: URL) -> NSLock {
        let key = projectDir.standardizedFileURL.path
        tableLock.lock()
        defer { tableLock.unlock() }
        if let existing = locksByProjectPath[key] {
            return existing
        }
        let created = NSLock()
        locksByProjectPath[key] = created
        return created
    }

    func reserveNextSequence(for projectDir: URL, highestOnDisk: Int) -> Int {
        let key = projectDir.standardizedFileURL.path
        tableLock.lock()
        defer { tableLock.unlock() }
        let baseline = max(highestOnDisk, lastIssuedSequenceByProjectPath[key] ?? 0)
        let next = baseline + 1
        lastIssuedSequenceByProjectPath[key] = next
        return next
    }
}

/// Internal persistence, lock coordination, ordering, pruning, and tree-counting helpers for `CheckpointStore`.
enum CheckpointIndexHelper {
    /// Serializes `index.json` reads and read-modify-write transactions for `projectDir`
    /// using both an in-process per-directory `NSLock` and an advisory POSIX `flock(2)`.
    static func withProjectIndexLock<T>(
        in projectDir: URL,
        _ body: () throws -> T
    ) throws -> T {
        let lock = CheckpointLockCoordinator.shared.projectLock(for: projectDir)
        lock.lock()
        defer { lock.unlock() }

        let lockFileURL = projectDir.appendingPathComponent(".index.lock", isDirectory: false)
        let fd = lockFileURL.path.withCString { cPath in
            Darwin.open(cPath, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        }
        if fd >= 0 {
            var writeLock = Darwin.flock(
                l_start: 0,
                l_len: 0,
                l_pid: 0,
                l_type: Int16(F_WRLCK),
                l_whence: Int16(SEEK_SET)
            )
            _ = Darwin.fcntl(fd, F_SETLKW, &writeLock)
        }
        defer {
            if fd >= 0 {
                var unlock = Darwin.flock(
                    l_start: 0,
                    l_len: 0,
                    l_pid: 0,
                    l_type: Int16(F_UNLCK),
                    l_whence: Int16(SEEK_SET)
                )
                _ = Darwin.fcntl(fd, F_SETLK, &unlock)
                Darwin.close(fd)
            }
        }
        return try body()
    }

    /// Reserves a strictly increasing sequence number for `projectDir` while holding the project lock.
    static func reserveSequenceNumber(in projectDir: URL) throws -> Int {
        try withProjectIndexLock(in: projectDir) {
            let records = loadIndex(in: projectDir)
            let highest = records.compactMap { parseSequenceNumber(from: $0.snapshotFolderName) }.max() ?? 0
            return CheckpointLockCoordinator.shared.reserveNextSequence(
                for: projectDir,
                highestOnDisk: highest
            )
        }
    }

    static func countRegularFiles(at directory: URL) -> Int {
        var count = 0
        countFilesRecursive(at: directory, count: &count)
        return count
    }

    static func nextSequenceNumber(from records: [CheckpointRecord]) -> Int {
        let highest = records.compactMap { parseSequenceNumber(from: $0.snapshotFolderName) }.max() ?? 0
        return highest + 1
    }

    static func parseSequenceNumber(from snapshotFolderName: String) -> Int? {
        guard snapshotFolderName.hasPrefix("cp-") else { return nil }
        let remainder = snapshotFolderName.dropFirst(3)
        guard let dashIndex = remainder.firstIndex(of: "-") else { return nil }
        return Int(remainder[..<dashIndex])
    }

    static func zeroPaddedSequence(_ value: Int) -> String {
        let raw = String(max(0, value))
        if raw.count >= 6 { return raw }
        return String(repeating: "0", count: 6 - raw.count) + raw
    }

    static func sortNewestFirst(_ records: [CheckpointRecord]) -> [CheckpointRecord] {
        records.sorted { lhs, rhs in
            if let lhsSeq = parseSequenceNumber(from: lhs.snapshotFolderName),
               let rhsSeq = parseSequenceNumber(from: rhs.snapshotFolderName),
               lhsSeq != rhsSeq {
                return lhsSeq > rhsSeq
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            if lhs.snapshotFolderName != rhs.snapshotFolderName {
                return lhs.snapshotFolderName > rhs.snapshotFolderName
            }
            return lhs.id > rhs.id
        }
    }

    static func pruneRecords(
        _ records: [CheckpointRecord],
        in projectDir: URL,
        maxCount: Int,
        newestSnapshotName: String,
        protectedSnapshotName: String?
    ) -> [CheckpointRecord] {
        var ordered = sortNewestFirst(records)
        while ordered.count > maxCount {
            guard let evictIndex = ordered.lastIndex(where: { record in
                record.snapshotFolderName != newestSnapshotName
                    && record.snapshotFolderName != protectedSnapshotName
            }) else {
                break
            }
            let evicted = ordered.remove(at: evictIndex)
            if SafePath.isSafeSingleComponent(evicted.snapshotFolderName),
               let evictedURL = try? SafePath.resolve(
                relativePath: evicted.snapshotFolderName,
                inside: projectDir
               ) {
                try? FileManager.default.removeItem(at: evictedURL)
            }
        }
        return ordered
    }

    static func loadIndex(in projectDir: URL) -> [CheckpointRecord] {
        let url = projectDir.appendingPathComponent("index.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CheckpointRecord].self, from: data)) ?? []
    }

    static func saveIndex(_ records: [CheckpointRecord], in projectDir: URL) throws {
        let url = projectDir.appendingPathComponent("index.json", isDirectory: false)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(records)
            try data.write(to: url, options: [.atomic])
        } catch {
            throw RivetWorkbenchError.checkpointOperationFailed(
                stage: "checkpoint-index",
                reason: error.localizedDescription
            )
        }
    }

    private static func countFilesRecursive(at directory: URL, count: inout Int) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for name in names where name != ".DS_Store" {
            let childURL = directory.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else {
                continue
            }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                countFilesRecursive(at: childURL, count: &count)
            } else if fileType == S_IFREG {
                count += 1
            }
        }
    }
}
