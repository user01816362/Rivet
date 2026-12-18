import Foundation
import RivetCore

/// Memory-bounded unified diff engine combining O(N) common prefix/suffix trimming with
/// a bounded Myers O((N+M)D) core and safe linear fallback for very large divergent files.
public enum UnifiedDiffEngine {
    /// Computes a unified diff between `oldText` and `newText` for `filePath`.
    public static func computeDiff(
        oldText: String,
        newText: String,
        filePath: String,
        contextLines: Int = 3,
        maxPreviewLines: Int = 500
    ) -> FileDiffSummary {
        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)
        let clampedContext = max(0, contextLines)
        let clampedPreview = max(1, maxPreviewLines)

        var prefixCount = 0
        let minCount = min(oldLines.count, newLines.count)
        while prefixCount < minCount && oldLines[prefixCount] == newLines[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        let maxSuffix = min(oldLines.count - prefixCount, newLines.count - prefixCount)
        while suffixCount < maxSuffix
            && oldLines[oldLines.count - 1 - suffixCount] == newLines[newLines.count - 1 - suffixCount] {
            suffixCount += 1
        }

        let oldMidEnd = oldLines.count - suffixCount
        let newMidEnd = newLines.count - suffixCount

        if prefixCount == oldMidEnd && prefixCount == newMidEnd {
            let emptyID = makeSummaryID(filePath: filePath, added: 0, removed: 0, text: "")
            return FileDiffSummary(
                id: emptyID,
                filePath: filePath,
                addedLines: 0,
                removedLines: 0,
                hunkLines: [],
                unifiedText: "",
                isTruncated: false
            )
        }

        let oldMid = Array(oldLines[prefixCount..<oldMidEnd])
        let newMid = Array(newLines[prefixCount..<newMidEnd])
        let midOps = MyersDiffCore.computeMiddleOps(
            oldMid: oldMid,
            newMid: newMid,
            oldStartLine: prefixCount + 1,
            newStartLine: prefixCount + 1
        )

        var fullOps: [MyersDiffCore.EditOp] = []
        fullOps.reserveCapacity(prefixCount + midOps.count + suffixCount)
        for index in 0..<prefixCount {
            fullOps.append(MyersDiffCore.EditOp(
                kind: .context,
                oldLineNumber: index + 1,
                newLineNumber: index + 1,
                text: oldLines[index]
            ))
        }
        fullOps.append(contentsOf: midOps)
        for offset in 0..<suffixCount {
            let oldIdx = oldMidEnd + offset
            let newIdx = newMidEnd + offset
            fullOps.append(MyersDiffCore.EditOp(
                kind: .context,
                oldLineNumber: oldIdx + 1,
                newLineNumber: newIdx + 1,
                text: oldLines[oldIdx]
            ))
        }

        var addedCount = 0
        var removedCount = 0
        for op in fullOps {
            switch op.kind {
            case .addition: addedCount += 1
            case .deletion: removedCount += 1
            case .context: break
            }
        }

        let hunkRanges = buildHunkRanges(ops: fullOps, contextLines: clampedContext)
        let built = materializeHunks(
            ops: fullOps,
            hunkRanges: hunkRanges,
            filePath: filePath,
            maxPreviewLines: clampedPreview
        )

        let summaryID = makeSummaryID(
            filePath: filePath,
            added: addedCount,
            removed: removedCount,
            text: built.unifiedText
        )
        return FileDiffSummary(
            id: summaryID,
            filePath: filePath,
            addedLines: addedCount,
            removedLines: removedCount,
            hunkLines: built.hunkLines,
            unifiedText: built.unifiedText,
            isTruncated: built.isTruncated
        )
    }

    // MARK: - Private Helpers

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if normalized.hasSuffix("\n"), !lines.isEmpty {
            lines.removeLast()
        }
        return lines
    }

    private static func buildHunkRanges(
        ops: [MyersDiffCore.EditOp],
        contextLines: Int
    ) -> [Range<Int>] {
        let changedIndices = ops.indices.filter { ops[$0].kind != .context }
        guard !changedIndices.isEmpty else { return [] }

        var ranges: [Range<Int>] = []
        var currentStart = max(0, changedIndices[0] - contextLines)
        var currentEnd = min(ops.count, changedIndices[0] + contextLines + 1)

        for idx in changedIndices.dropFirst() {
            let candidateStart = max(0, idx - contextLines)
            let candidateEnd = min(ops.count, idx + contextLines + 1)
            if candidateStart <= currentEnd {
                currentEnd = max(currentEnd, candidateEnd)
            } else {
                ranges.append(currentStart..<currentEnd)
                currentStart = candidateStart
                currentEnd = candidateEnd
            }
        }
        ranges.append(currentStart..<currentEnd)
        return ranges
    }

    private static func materializeHunks(
        ops: [MyersDiffCore.EditOp],
        hunkRanges: [Range<Int>],
        filePath: String,
        maxPreviewLines: Int
    ) -> (hunkLines: [DiffHunkLine], unifiedText: String, isTruncated: Bool) {
        var hunkLines: [DiffHunkLine] = []
        var textLines: [String] = ["--- a/\(filePath)", "+++ b/\(filePath)"]
        var isTruncated = false
        var lineCounter = 0

        for range in hunkRanges {
            let slice = ops[range]
            let oldNumbers = slice.compactMap(\.oldLineNumber)
            let newNumbers = slice.compactMap(\.newLineNumber)
            let oldStart = oldNumbers.first ?? 0
            let newStart = newNumbers.first ?? 0

            if hunkLines.count >= maxPreviewLines {
                isTruncated = true
                break
            }

            textLines.append("@@ -\(oldStart),\(oldNumbers.count) +\(newStart),\(newNumbers.count) @@")

            for op in slice {
                if hunkLines.count >= maxPreviewLines {
                    isTruncated = true
                    break
                }
                lineCounter += 1
                let prefix: String
                switch op.kind {
                case .context: prefix = " "
                case .addition: prefix = "+"
                case .deletion: prefix = "-"
                }
                hunkLines.append(DiffHunkLine(
                    id: "L\(lineCounter)-\(op.kind.rawValue)",
                    kind: op.kind,
                    oldLineNumber: op.oldLineNumber,
                    newLineNumber: op.newLineNumber,
                    text: op.text
                ))
                textLines.append("\(prefix)\(op.text)")
            }
            if isTruncated { break }
        }

        if isTruncated {
            textLines.append("... (diff preview truncated at \(maxPreviewLines) lines)")
        }

        return (hunkLines, textLines.joined(separator: "\n"), isTruncated)
    }

    private static func makeSummaryID(
        filePath: String,
        added: Int,
        removed: Int,
        text: String
    ) -> String {
        let seed = "\(filePath)\0\(added)\0\(removed)\0\(text)"
        return String(StreamingHasher.sha256Hex(of: Data(seed.utf8)).prefix(16))
    }
}
