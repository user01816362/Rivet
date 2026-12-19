import Foundation

extension SDKTBDNormalizer {
    private struct TargetsKeyMatch {
        let isListItem: Bool
        let prefix: String
        let remainder: String
    }

    internal static func transformYAMLTBD(_ text: String) -> (output: String, changed: Bool) {
        let usesCRLF = text.contains("\r\n")
        let normalized = usesCRLF ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        let lines = normalized.components(separatedBy: "\n")

        var outLines: [String] = []
        outLines.reserveCapacity(lines.count)
        var changed = false
        var idx = 0

        while idx < lines.count {
            let line = lines[idx]
            let indent = leadingSpaces(line)
            let afterIndent = line.dropFirst(indent)

            if let singleTarget = parseSingleTargetListItem(afterIndent), isUnsupportedArm64eX1(singleTarget) {
                changed = true
                idx = skipIndentedBlock(lines: lines, startAfter: idx, baseIndent: indent)
                continue
            }

            if let match = parseTargetsKey(line: line, indent: indent) {
                if match.remainder.hasPrefix("[") {
                    var endIdx = idx
                    var combined = match.remainder
                    while !combined.contains("]"), endIdx + 1 < lines.count {
                        endIdx += 1
                        combined += " " + lines[endIdx].trimmingCharacters(in: .whitespaces)
                    }
                    if let openIdx = combined.firstIndex(of: "["),
                       let closeIdx = combined.firstIndex(of: "]"),
                       openIdx < closeIdx {
                        let inner = String(combined[combined.index(after: openIdx)..<closeIdx])
                        let trailing = String(combined[combined.index(after: closeIdx)...])
                        let rawItems = inner.split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        let (norm, didChange) = normalizeTargetsArray(rawItems)
                        if didChange {
                            changed = true
                            if norm.isEmpty && match.isListItem && !rawItems.isEmpty {
                                idx = skipIndentedBlock(lines: lines, startAfter: endIdx, baseIndent: indent)
                            } else {
                                let formatted = norm.isEmpty ? "[]" : "[ \(norm.joined(separator: ", ")) ]"
                                outLines.append(match.prefix + formatted + trailing)
                                idx = endIdx + 1
                            }
                            continue
                        } else {
                            outLines.append(contentsOf: lines[idx...endIdx])
                            idx = endIdx + 1
                            continue
                        }
                    }
                } else if match.remainder.isEmpty || match.remainder.hasPrefix("#") {
                    let minChildIndent = match.isListItem ? (indent + 1) : indent
                    var childIdx = idx + 1
                    var childIndent: Int?
                    var rawItems: [String] = []
                    while childIdx < lines.count {
                        let candidate = lines[childIdx]
                        let trimmed = candidate.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty || trimmed == "---" || trimmed == "..." { break }
                        let cIndent = leadingSpaces(candidate)
                        let cRest = candidate.dropFirst(cIndent)
                        guard cIndent >= minChildIndent, cRest.hasPrefix("- ") else { break }
                        if let expected = childIndent, cIndent != expected { break }
                        childIndent = cIndent
                        rawItems.append(String(cRest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                        childIdx += 1
                    }
                    if !rawItems.isEmpty, let itemIndent = childIndent {
                        let (norm, didChange) = normalizeTargetsArray(rawItems)
                        if didChange {
                            changed = true
                            if norm.isEmpty && match.isListItem {
                                idx = skipIndentedBlock(lines: lines, startAfter: childIdx - 1, baseIndent: indent)
                            } else {
                                outLines.append(line)
                                let itemPrefix = String(repeating: " ", count: itemIndent) + "- "
                                for item in norm { outLines.append(itemPrefix + item) }
                                idx = childIdx
                            }
                            continue
                        } else {
                            outLines.append(contentsOf: lines[idx..<childIdx])
                            idx = childIdx
                            continue
                        }
                    }
                }
            }
            outLines.append(line)
            idx += 1
        }

        guard changed else { return (text, false) }
        return (outLines.joined(separator: usesCRLF ? "\r\n" : "\n"), true)
    }

    private static func leadingSpaces(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 } else { break }
        }
        return count
    }

    private static func parseSingleTargetListItem(_ afterIndent: Substring) -> String? {
        guard afterIndent.hasPrefix("- ") else { return nil }
        let afterDash = afterIndent.dropFirst(2).drop(while: { $0 == " " })
        guard afterDash.hasPrefix("target:") else { return nil }
        let val = afterDash.dropFirst("target:".count)
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return val.isEmpty ? nil : val
    }

    private static func parseTargetsKey(line: String, indent: Int) -> TargetsKeyMatch? {
        var cursor = line.index(line.startIndex, offsetBy: indent)
        var isListItem = false
        if line[cursor...].hasPrefix("- ") {
            isListItem = true
            cursor = line.index(cursor, offsetBy: 2)
            while cursor < line.endIndex && line[cursor] == " " {
                cursor = line.index(after: cursor)
            }
        }
        guard line[cursor...].hasPrefix("targets:") else { return nil }
        let afterKey = line.index(cursor, offsetBy: "targets:".count)
        var valueStart = afterKey
        while valueStart < line.endIndex && (line[valueStart] == " " || line[valueStart] == "\t") {
            valueStart = line.index(after: valueStart)
        }
        let rawPrefix = String(line[..<valueStart])
        let prefix = (valueStart == afterKey) ? (rawPrefix + " ") : rawPrefix
        return TargetsKeyMatch(isListItem: isListItem, prefix: prefix, remainder: String(line[valueStart...]))
    }

    private static func skipIndentedBlock(lines: [String], startAfter: Int, baseIndent: Int) -> Int {
        var next = startAfter + 1
        while next < lines.count {
            let candidate = lines[next]
            let trimmed = candidate.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("---") || trimmed == "..." { break }
            if leadingSpaces(candidate) <= baseIndent { break }
            next += 1
        }
        return next
    }
}
