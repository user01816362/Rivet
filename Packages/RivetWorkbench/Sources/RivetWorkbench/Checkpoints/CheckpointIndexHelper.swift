import Darwin
import Foundation
import RivetCore

/// Internal persistence, ordering, pruning, and tree-counting helpers for `CheckpointStore`.
enum CheckpointIndexHelper {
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
