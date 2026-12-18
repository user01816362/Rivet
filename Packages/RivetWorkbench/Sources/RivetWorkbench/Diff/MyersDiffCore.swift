import Foundation

/// Internal Myers O((N+M)D) edit-script solver with strict edit-distance and size bounds
/// plus a safe linear-space fallback for massive divergent files.
enum MyersDiffCore {
    struct EditOp: Sendable {
        let kind: DiffHunkLine.Kind
        let oldLineNumber: Int?
        let newLineNumber: Int?
        let text: String
    }

    /// Maximum Myers edit distance before switching to the linear-space fallback diff.
    private static let maxMyersEditDistance = 512
    /// Maximum combined trimmed line count eligible for Myers trace storage.
    private static let maxMyersCombinedLines = 8_000

    static func computeMiddleOps(
        oldMid: [String],
        newMid: [String],
        oldStartLine: Int,
        newStartLine: Int
    ) -> [EditOp] {
        if oldMid.isEmpty {
            return newMid.enumerated().map { idx, text in
                EditOp(kind: .addition, oldLineNumber: nil, newLineNumber: newStartLine + idx, text: text)
            }
        }
        if newMid.isEmpty {
            return oldMid.enumerated().map { idx, text in
                EditOp(kind: .deletion, oldLineNumber: oldStartLine + idx, newLineNumber: nil, text: text)
            }
        }

        if oldMid.count + newMid.count <= maxMyersCombinedLines,
           let myersOps = boundedMyers(
            oldMid: oldMid,
            newMid: newMid,
            oldStartLine: oldStartLine,
            newStartLine: newStartLine
           ) {
            return myersOps
        }

        var fallback: [EditOp] = []
        fallback.reserveCapacity(oldMid.count + newMid.count)
        for (idx, text) in oldMid.enumerated() {
            fallback.append(
                EditOp(kind: .deletion, oldLineNumber: oldStartLine + idx, newLineNumber: nil, text: text)
            )
        }
        for (idx, text) in newMid.enumerated() {
            fallback.append(
                EditOp(kind: .addition, oldLineNumber: nil, newLineNumber: newStartLine + idx, text: text)
            )
        }
        return fallback
    }

    private static func boundedMyers(
        oldMid: [String],
        newMid: [String],
        oldStartLine: Int,
        newStartLine: Int
    ) -> [EditOp]? {
        let n = oldMid.count
        let m = newMid.count
        let maxD = min(maxMyersEditDistance, n + m)
        let offset = maxD
        var v = [Int](repeating: 0, count: 2 * maxD + 1)
        var trace: [[Int]] = []
        trace.reserveCapacity(min(maxD + 1, 64))

        var foundD: Int?
        for d in 0...maxD {
            var reachedEnd = false
            for k in stride(from: -d, through: d, by: 2) {
                var x: Int
                if d == 0 {
                    x = 0
                } else if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    x = v[offset + k + 1]
                } else {
                    x = v[offset + k - 1] + 1
                }
                var y = x - k
                while x < n && y < m && oldMid[x] == newMid[y] {
                    x += 1
                    y += 1
                }
                v[offset + k] = x
                if x >= n && y >= m {
                    reachedEnd = true
                }
            }
            trace.append(Array(v[(offset - d)...(offset + d)]))
            if reachedEnd {
                foundD = d
                break
            }
        }

        guard let finalD = foundD else {
            return nil
        }

        return backtrackMyers(
            trace: trace,
            finalD: finalD,
            oldMid: oldMid,
            newMid: newMid,
            oldStartLine: oldStartLine,
            newStartLine: newStartLine
        )
    }

    private static func backtrackMyers(
        trace: [[Int]],
        finalD: Int,
        oldMid: [String],
        newMid: [String],
        oldStartLine: Int,
        newStartLine: Int
    ) -> [EditOp] {
        var reversedOps: [EditOp] = []
        reversedOps.reserveCapacity(oldMid.count + newMid.count)
        var x = oldMid.count
        var y = newMid.count

        if finalD > 0 {
            for d in stride(from: finalD, through: 1, by: -1) {
                let prev = trace[d - 1]
                let prevOffset = d - 1
                let k = x - y
                let prevK: Int
                if k == -d || (k != d && prev[(k - 1) + prevOffset] < prev[(k + 1) + prevOffset]) {
                    prevK = k + 1
                } else {
                    prevK = k - 1
                }

                let prevX = prev[prevK + prevOffset]
                let prevY = prevX - prevK

                while x > prevX && y > prevY {
                    reversedOps.append(EditOp(
                        kind: .context,
                        oldLineNumber: oldStartLine + x - 1,
                        newLineNumber: newStartLine + y - 1,
                        text: oldMid[x - 1]
                    ))
                    x -= 1
                    y -= 1
                }

                if x == prevX {
                    reversedOps.append(EditOp(
                        kind: .addition,
                        oldLineNumber: nil,
                        newLineNumber: newStartLine + y - 1,
                        text: newMid[y - 1]
                    ))
                    y -= 1
                } else {
                    reversedOps.append(EditOp(
                        kind: .deletion,
                        oldLineNumber: oldStartLine + x - 1,
                        newLineNumber: nil,
                        text: oldMid[x - 1]
                    ))
                    x -= 1
                }
            }
        }

        while x > 0 && y > 0 {
            reversedOps.append(EditOp(
                kind: .context,
                oldLineNumber: oldStartLine + x - 1,
                newLineNumber: newStartLine + y - 1,
                text: oldMid[x - 1]
            ))
            x -= 1
            y -= 1
        }

        return reversedOps.reversed()
    }
}
