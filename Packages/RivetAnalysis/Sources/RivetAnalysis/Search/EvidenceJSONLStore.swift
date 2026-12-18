import Foundation
import RivetCore

/// Internal canonical `all.jsonl` writer, bounded chunked line streamer, and streaming fallback search.
enum EvidenceJSONLStore {
    private static let streamChunkSize = 64 * 1024
    private static let maxJSONLLineBytes = 512 * 1024

    static func writeCanonicalJSONL(_ records: [EvidenceRecord], in directoryURL: URL, to jsonlURL: URL) throws {
        let stagingJSONL = directoryURL.appendingPathComponent(
            "\(jsonlURL.lastPathComponent).staging-\(UUID().uuidString)",
            isDirectory: false
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        var buffer = Data()
        buffer.reserveCapacity(min(records.count * 256, 2 * 1024 * 1024))

        try? FileManager.default.removeItem(at: stagingJSONL)
        guard FileManager.default.createFile(atPath: stagingJSONL.path, contents: nil) else {
            throw RivetAnalysisError.indexBuildFailed(reason: "Unable to create \(stagingJSONL.path)")
        }

        do {
            let handle = try FileHandle(forWritingTo: stagingJSONL)
            defer { try? handle.close() }

            for record in records {
                let encoded = try encoder.encode(record)
                buffer.append(encoded)
                buffer.append(0x0A)
                if buffer.count >= 512 * 1024 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
            }
        } catch {
            try? FileManager.default.removeItem(at: stagingJSONL)
            throw RivetAnalysisError.indexBuildFailed(reason: error.localizedDescription)
        }

        try replaceFileAtomically(stagingURL: stagingJSONL, destinationURL: jsonlURL)
    }

    static func searchFallback(jsonlURL: URL, query: EvidenceSearchQuery) throws -> EvidenceSearchPage {
        guard FileManager.default.fileExists(atPath: jsonlURL.path) else {
            return EvidenceSearchPage(records: [], totalMatches: 0, usedJSONLFallback: true)
        }

        let trimmed = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = FTS5QuerySanitizer.extractTokens(from: trimmed).map { $0.lowercased() }
        if !trimmed.isEmpty, tokens.isEmpty {
            return EvidenceSearchPage(records: [], totalMatches: 0, usedJSONLFallback: true)
        }

        let decoder = JSONDecoder()
        var totalMatches = 0
        var pageRecords: [EvidenceRecord] = []
        pageRecords.reserveCapacity(query.limit)

        try streamLines(from: jsonlURL) { lineData in
            guard let record = try? decoder.decode(EvidenceRecord.self, from: lineData) else {
                return
            }
            if let scope = query.scope, record.scope != scope {
                return
            }
            if let arch = query.architecture, record.coordinate.architecture != arch {
                return
            }
            if !tokens.isEmpty {
                let haystack = "\(record.title)\n\(record.body)\n\(record.coordinate.relativePath)".lowercased()
                let haystackTokens = FTS5QuerySanitizer.extractTokens(
                    from: haystack,
                    deduplicate: false,
                    maxTokens: nil
                )
                let allMatch = tokens.allSatisfy { queryTok in
                    haystackTokens.contains { $0.hasPrefix(queryTok) }
                }
                guard allMatch else { return }
            }

            if totalMatches >= query.offset, pageRecords.count < query.limit {
                pageRecords.append(record)
            }
            totalMatches += 1
        }

        return EvidenceSearchPage(records: pageRecords, totalMatches: totalMatches, usedJSONLFallback: true)
    }

    /// Streams newline-delimited JSON records in fixed 64 KiB chunks via `BoundedFileReader`.
    /// Oversized lines exceeding `maxJSONLLineBytes` are skipped cleanly to the next `0x0A`
    /// without emitting corrupt mid-line JSON fragments.
    static func streamLines(from jsonlURL: URL, _ handler: (Data) throws -> Void) throws {
        let reader = try BoundedFileReader(url: jsonlURL)
        var offset: UInt64 = 0
        var lineBuffer = Data()
        var droppingOversizedLine = false

        while offset < reader.fileSize {
            let chunk = try reader.readUpTo(offset: offset, maxCount: streamChunkSize)
            if chunk.isEmpty { break }
            offset += UInt64(chunk.count)

            var sliceStart = chunk.startIndex
            while sliceStart < chunk.endIndex {
                if droppingOversizedLine {
                    if let nl = chunk[sliceStart..<chunk.endIndex].firstIndex(of: 0x0A) {
                        droppingOversizedLine = false
                        lineBuffer.removeAll(keepingCapacity: true)
                        sliceStart = chunk.index(after: nl)
                    } else {
                        break
                    }
                    continue
                }

                if let nl = chunk[sliceStart..<chunk.endIndex].firstIndex(of: 0x0A) {
                    let pieceCount = nl - sliceStart
                    if lineBuffer.count + pieceCount <= maxJSONLLineBytes {
                        lineBuffer.append(chunk[sliceStart..<nl])
                        if !lineBuffer.isEmpty {
                            try handler(lineBuffer)
                        }
                    }
                    lineBuffer.removeAll(keepingCapacity: true)
                    sliceStart = chunk.index(after: nl)
                } else {
                    let remaining = chunk.endIndex - sliceStart
                    if lineBuffer.count + remaining <= maxJSONLLineBytes {
                        lineBuffer.append(chunk[sliceStart..<chunk.endIndex])
                    } else {
                        lineBuffer.removeAll(keepingCapacity: true)
                        droppingOversizedLine = true
                    }
                    break
                }
            }
        }
        if !droppingOversizedLine, !lineBuffer.isEmpty {
            try handler(lineBuffer)
        }
    }

    static func replaceFileAtomically(stagingURL: URL, destinationURL: URL) throws {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: stagingURL)
        } else {
            try FileManager.default.moveItem(at: stagingURL, to: destinationURL)
        }
    }
}
