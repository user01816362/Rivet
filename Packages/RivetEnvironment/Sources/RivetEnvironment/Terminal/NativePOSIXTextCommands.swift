import Foundation
import RivetCore
import RivetWorkbench

/// Pure-Swift workspace-scoped POSIX text-processing & diff filters
/// (`diff`, `sed`, `sort`, `uniq`, `cut`, `tr`, `base64`).
extension NativePOSIXCommands {
    static func runDiff(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        let positional = arguments.filter { !$0.hasPrefix("-") }
        guard positional.count == 2 else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "diff: usage: diff [-u] <fileA> <fileB>")
        }
        do {
            let left = try WorkspaceCommandEngine.resolveWorkspacePath(positional[0], context: context)
            let right = try WorkspaceCommandEngine.resolveWorkspacePath(positional[1], context: context)
            let leftRead = try WorkspaceCommandEngine.readFileUTF8Bounded(
                at: left.hostURL,
                limitBytes: WorkspaceCommandEngine.maxOutputBytes
            )
            let rightRead = try WorkspaceCommandEngine.readFileUTF8Bounded(
                at: right.hostURL,
                limitBytes: WorkspaceCommandEngine.maxOutputBytes
            )
            let summary = UnifiedDiffEngine.computeDiff(
                oldText: leftRead.text,
                newText: rightRead.text,
                filePath: positional[1],
                maxPreviewLines: 1_000
            )
            if summary.unifiedText.isEmpty {
                return WorkspaceStageOutcome(exitCode: 0, stdout: "")
            }
            return WorkspaceStageOutcome(
                exitCode: 1,
                stdout: summary.unifiedText + "\n",
                wasTruncated: summary.isTruncated || leftRead.truncated || rightRead.truncated
            )
        } catch {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "diff: \(error.localizedDescription)")
        }
    }

    static func runSed(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var expressions: [String] = []
        var filePath: String?
        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-e", idx + 1 < arguments.count {
                expressions.append(arguments[idx + 1])
                idx += 2
            } else if expressions.isEmpty, !arg.hasPrefix("-") {
                expressions.append(arg)
                idx += 1
            } else if !arg.hasPrefix("-") {
                filePath = arg
                idx += 1
            } else {
                idx += 1
            }
        }
        guard !expressions.isEmpty else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "sed: usage: sed 's/pattern/replacement/[g|i]' [file]")
        }

        let rules: [(pattern: String, replacement: String, global: Bool, caseInsensitive: Bool)]
        do {
            rules = try expressions.map(parseSedSubstitution)
        } catch {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "sed: \(error.localizedDescription)")
        }

        let input: (text: String, truncated: Bool)
        do {
            input = try loadTextSource(filePath: filePath, stdin: stdin, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "sed: \(error.localizedDescription)")
        }

        let hadTrailingNewline = input.text.hasSuffix("\n")
        var lines = splitLines(input.text)
        for i in lines.indices {
            try Task.checkCancellation()
            var line = lines[i]
            for rule in rules {
                let options: String.CompareOptions = rule.caseInsensitive ? [.regularExpression, .caseInsensitive] : [.regularExpression]
                if rule.global {
                    line = line.replacingOccurrences(of: rule.pattern, with: rule.replacement, options: options)
                } else if let range = line.range(of: rule.pattern, options: options) {
                    line.replaceSubrange(range, with: rule.replacement)
                }
            }
            lines[i] = line
        }
        let body = lines.joined(separator: "\n") + (hadTrailingNewline && !lines.isEmpty ? "\n" : "")
        return WorkspaceStageOutcome(exitCode: 0, stdout: body, wasTruncated: input.truncated)
    }

    static func runSort(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var unique = false
        var reverse = false
        var numeric = false
        var filePath: String?

        for arg in arguments {
            if arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    switch ch {
                    case "u": unique = true
                    case "r": reverse = true
                    case "n": numeric = true
                    default:
                        return WorkspaceStageOutcome(exitCode: 2, stderr: "sort: unsupported option '-\(ch)'")
                    }
                }
            } else {
                filePath = arg
            }
        }

        let input: (text: String, truncated: Bool)
        do {
            input = try loadTextSource(filePath: filePath, stdin: stdin, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "sort: \(error.localizedDescription)")
        }

        var lines = splitLines(input.text)
        lines.sort { lhs, rhs in
            let ordered: Bool
            if numeric {
                let lVal = leadingNumber(lhs)
                let rVal = leadingNumber(rhs)
                ordered = (lVal != rVal) ? (lVal < rVal) : (lhs < rhs)
            } else {
                ordered = lhs < rhs
            }
            return reverse ? (!ordered && lhs != rhs) : ordered
        }

        if unique {
            var deduped: [String] = []
            for line in lines where deduped.last != line {
                deduped.append(line)
            }
            lines = deduped
        }

        let out = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return WorkspaceStageOutcome(exitCode: 0, stdout: out, wasTruncated: input.truncated)
    }

    static func runUniq(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var showCount = false
        var duplicatesOnly = false
        var uniqueOnly = false
        var filePath: String?

        for arg in arguments {
            if arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    switch ch {
                    case "c": showCount = true
                    case "d": duplicatesOnly = true
                    case "u": uniqueOnly = true
                    default:
                        return WorkspaceStageOutcome(exitCode: 2, stderr: "uniq: unsupported option '-\(ch)'")
                    }
                }
            } else {
                filePath = arg
            }
        }

        let input: (text: String, truncated: Bool)
        do {
            input = try loadTextSource(filePath: filePath, stdin: stdin, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "uniq: \(error.localizedDescription)")
        }

        let lines = splitLines(input.text)
        var runs: [(line: String, count: Int)] = []
        for line in lines {
            if let last = runs.last, last.line == line {
                runs[runs.count - 1].count += 1
            } else {
                runs.append((line, 1))
            }
        }

        var outLines: [String] = []
        for run in runs {
            if duplicatesOnly && run.count < 2 { continue }
            if uniqueOnly && run.count != 1 { continue }
            outLines.append(showCount ? "\(run.count) \(run.line)" : run.line)
        }
        let out = outLines.isEmpty ? "" : outLines.joined(separator: "\n") + "\n"
        return WorkspaceStageOutcome(exitCode: 0, stdout: out, wasTruncated: input.truncated)
    }

    static func runCut(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var delimiter: Character = "\t"
        var fieldsSpec: String?
        var charsSpec: String?
        var filePath: String?

        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-d", idx + 1 < arguments.count, let first = arguments[idx + 1].first {
                delimiter = first
                idx += 2
            } else if arg.hasPrefix("-d"), arg.count > 2, let first = arg.dropFirst(2).first {
                delimiter = first
                idx += 1
            } else if arg == "-f", idx + 1 < arguments.count {
                fieldsSpec = arguments[idx + 1]
                idx += 2
            } else if arg.hasPrefix("-f"), arg.count > 2 {
                fieldsSpec = String(arg.dropFirst(2))
                idx += 1
            } else if arg == "-c", idx + 1 < arguments.count {
                charsSpec = arguments[idx + 1]
                idx += 2
            } else if arg.hasPrefix("-c"), arg.count > 2 {
                charsSpec = String(arg.dropFirst(2))
                idx += 1
            } else if !arg.hasPrefix("-") {
                filePath = arg
                idx += 1
            } else {
                idx += 1
            }
        }

        guard fieldsSpec != nil || charsSpec != nil else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "cut: specify -f <fields> or -c <chars>")
        }

        let input: (text: String, truncated: Bool)
        do {
            input = try loadTextSource(filePath: filePath, stdin: stdin, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "cut: \(error.localizedDescription)")
        }

        let lines = splitLines(input.text)
        let indices = parseCutSpec(fieldsSpec ?? charsSpec ?? "")
        var outLines: [String] = []
        for line in lines {
            if fieldsSpec != nil {
                let parts = line.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
                let picked = indices.compactMap { i -> String? in
                    let zero = i - 1
                    return (zero >= 0 && zero < parts.count) ? parts[zero] : nil
                }
                outLines.append(picked.joined(separator: String(delimiter)))
            } else {
                let chars = Array(line)
                let picked = indices.compactMap { i -> Character? in
                    let zero = i - 1
                    return (zero >= 0 && zero < chars.count) ? chars[zero] : nil
                }
                outLines.append(String(picked))
            }
        }
        let out = outLines.isEmpty ? "" : outLines.joined(separator: "\n") + "\n"
        return WorkspaceStageOutcome(exitCode: 0, stdout: out, wasTruncated: input.truncated)
    }

    static func runTr(
        arguments: [String],
        stdin: String?
    ) -> WorkspaceStageOutcome {
        var deleteMode = false
        var sets: [String] = []
        for arg in arguments {
            if arg == "-d" {
                deleteMode = true
            } else if arg.hasPrefix("-") {
                return WorkspaceStageOutcome(exitCode: 2, stderr: "tr: unsupported option '\(arg)'")
            } else {
                sets.append(arg)
            }
        }

        let source = stdin ?? ""
        if deleteMode {
            guard let set1 = sets.first else {
                return WorkspaceStageOutcome(exitCode: 2, stderr: "tr: missing character set for -d")
            }
            let dropSet = Set(expandCharSet(set1))
            return WorkspaceStageOutcome(exitCode: 0, stdout: String(source.filter { !dropSet.contains($0) }))
        }

        guard sets.count >= 2 else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "tr: usage: tr [-d] <set1> [set2]")
        }
        let fromChars = expandCharSet(sets[0])
        let toChars = expandCharSet(sets[1])
        guard !toChars.isEmpty else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "tr: replacement set cannot be empty")
        }
        var map: [Character: Character] = [:]
        for (idx, ch) in fromChars.enumerated() {
            map[ch] = toChars[min(idx, toChars.count - 1)]
        }
        return WorkspaceStageOutcome(exitCode: 0, stdout: String(source.map { map[$0] ?? $0 }))
    }

    // MARK: - Text Helpers

    private static func loadTextSource(
        filePath: String?,
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> (text: String, truncated: Bool) {
        if let filePath {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(filePath, context: context)
            return try WorkspaceCommandEngine.readFileUTF8Bounded(
                at: resolved.hostURL,
                limitBytes: WorkspaceCommandEngine.maxOutputBytes
            )
        }
        return (stdin ?? "", false)
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var result = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("\n"), result.last == "" {
            result.removeLast()
        }
        return result
    }

    private static func parseSedSubstitution(
        _ expr: String
    ) throws -> (pattern: String, replacement: String, global: Bool, caseInsensitive: Bool) {
        let chars = Array(expr)
        guard chars.count >= 4, chars[0] == "s" else {
            throw RivetEnvironmentError.shellSyntaxError(message: "Unsupported sed expression '\(expr)'; expected s/pat/rep/[g]")
        }
        let delim = chars[1]
        var fields: [String] = []
        var current = ""
        var i = 2
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == delim {
                current.append(delim)
                i += 2
            } else if chars[i] == delim {
                fields.append(current)
                current = ""
                i += 1
            } else {
                current.append(chars[i])
                i += 1
            }
        }
        fields.append(current)
        guard fields.count == 3 else {
            throw RivetEnvironmentError.shellSyntaxError(message: "Malformed sed substitution '\(expr)'")
        }
        let flags = fields[2]
        return (fields[0], fields[1], flags.contains("g"), flags.contains("i") || flags.contains("I"))
    }

    private static func leadingNumber(_ text: String) -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var token = ""
        for ch in trimmed {
            if ch.isNumber || ch == "." || (token.isEmpty && (ch == "-" || ch == "+")) {
                token.append(ch)
            } else {
                break
            }
        }
        return Double(token) ?? 0
    }

    private static func parseCutSpec(_ spec: String) -> [Int] {
        var result: [Int] = []
        for part in spec.split(separator: ",") {
            if let dash = part.firstIndex(of: "-") {
                let start = Int(part[..<dash]) ?? 1
                let end = Int(part[part.index(after: dash)...]) ?? start
                if start <= end && start >= 1 {
                    result.append(contentsOf: start...min(end, start + 256))
                }
            } else if let single = Int(part), single >= 1 {
                result.append(single)
            }
        }
        return result
    }

    private static func expandCharSet(_ raw: String) -> [Character] {
        let chars = Array(raw)
        var out: [Character] = []
        var i = 0
        while i < chars.count {
            if i + 2 < chars.count, chars[i + 1] == "-",
               let startScalar = chars[i].unicodeScalars.first,
               let endScalar = chars[i + 2].unicodeScalars.first,
               startScalar.value <= endScalar.value,
               endScalar.value - startScalar.value <= 256 {
                for v in startScalar.value...endScalar.value {
                    if let scalar = UnicodeScalar(v) {
                        out.append(Character(scalar))
                    }
                }
                i += 3
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }
}
