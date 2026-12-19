import Darwin
import Foundation
import RivetCore

/// Workspace-scoped text stream built-in commands (`head`, `tail`, `wc`, `grep`).
enum WorkspaceCommandBuiltins {
    static func runHead(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        let (lineCount, filePath) = parseLineCountAndPath(arguments: arguments)
        let input: (text: String, truncated: Bool)
        do {
            input = try loadSingleSource(filePath: filePath, stdin: stdin, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "head: \(error.localizedDescription)")
        }

        let lines = splitPreservingLines(input.text)
        return WorkspaceStageOutcome(
            exitCode: 0,
            stdout: lines.prefix(lineCount).joined(),
            wasTruncated: input.truncated
        )
    }

    static func runTail(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        let (lineCount, filePath) = parseLineCountAndPath(arguments: arguments)
        let input: (text: String, truncated: Bool)
        do {
            input = try loadSingleSource(filePath: filePath, stdin: stdin, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "tail: \(error.localizedDescription)")
        }

        let lines = splitPreservingLines(input.text)
        return WorkspaceStageOutcome(
            exitCode: 0,
            stdout: lines.suffix(lineCount).joined(),
            wasTruncated: input.truncated
        )
    }

    static func runWC(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var showLines = false
        var showWords = false
        var showBytes = false
        var filePath: String?

        for arg in arguments {
            if arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    if ch == "l" { showLines = true }
                    if ch == "w" { showWords = true }
                    if ch == "c" { showBytes = true }
                }
            } else {
                filePath = arg
            }
        }
        if !showLines && !showWords && !showBytes {
            showLines = true
            showWords = true
            showBytes = true
        }

        let input: (text: String, truncated: Bool)
        do {
            input = try loadSingleSource(filePath: filePath, stdin: stdin, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "wc: \(error.localizedDescription)")
        }

        let newlineCount = input.text.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        let wordCount = input.text.split(whereSeparator: { $0.isWhitespace }).count
        let byteCount = input.text.utf8.count

        var fields: [String] = []
        if showLines { fields.append("\(newlineCount)") }
        if showWords { fields.append("\(wordCount)") }
        if showBytes { fields.append("\(byteCount)") }
        if let filePath { fields.append(filePath) }

        return WorkspaceStageOutcome(
            exitCode: 0,
            stdout: fields.joined(separator: " ") + "\n",
            wasTruncated: input.truncated
        )
    }

    static func runGrep(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var caseInsensitive = false
        var showLineNumbers = false
        var invertMatch = false
        var countOnly = false
        var recursive = false
        var positional: [String] = []

        for arg in arguments {
            if positional.isEmpty, arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    switch ch {
                    case "i": caseInsensitive = true
                    case "n": showLineNumbers = true
                    case "v": invertMatch = true
                    case "c": countOnly = true
                    case "r", "R": recursive = true
                    default:
                        return WorkspaceStageOutcome(exitCode: 2, stderr: "grep: unsupported flag '-\(ch)'")
                    }
                }
            } else {
                positional.append(arg)
            }
        }

        guard let pattern = positional.first else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "grep: missing search pattern")
        }
        var files = Array(positional.dropFirst())
        if files.isEmpty && recursive {
            files = ["."]
        }

        var sources: [(label: String?, text: String, truncated: Bool)] = []
        if files.isEmpty {
            sources.append((nil, stdin ?? "", false))
        } else {
            for rawPath in files {
                try Task.checkCancellation()
                do {
                    let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(rawPath, context: context)
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: resolved.hostURL.path, isDirectory: &isDir), isDir.boolValue {
                        guard recursive else {
                            return WorkspaceStageOutcome(exitCode: 2, stderr: "grep: \(rawPath): Is a directory (use -r)")
                        }
                        try collectRecursiveFiles(
                            hostURL: resolved.hostURL,
                            virtualPath: resolved.virtualPath,
                            into: &sources
                        )
                    } else {
                        let read = try WorkspaceCommandEngine.readFileUTF8Bounded(
                            at: resolved.hostURL,
                            limitBytes: WorkspaceCommandEngine.maxOutputBytes
                        )
                        sources.append((rawPath, read.text, read.truncated))
                    }
                } catch {
                    return WorkspaceStageOutcome(exitCode: 2, stderr: "grep: \(rawPath): \(error.localizedDescription)")
                }
            }
        }
        let multiFile = sources.count > 1 || recursive

        let needle = caseInsensitive ? pattern.lowercased() : pattern
        var matchedAny = false
        var outputLines: [String] = []
        var anyTruncated = false

        for source in sources {
            if source.truncated { anyTruncated = true }
            let rawLines = splitContentLines(source.text)
            var fileMatchCount = 0

            for (index, line) in rawLines.enumerated() {
                try Task.checkCancellation()
                let haystack = caseInsensitive ? line.lowercased() : line
                let contains = needle.isEmpty ? true : haystack.contains(needle)
                let isMatch = invertMatch ? !contains : contains
                if isMatch {
                    matchedAny = true
                    fileMatchCount += 1
                    if !countOnly {
                        var prefix = ""
                        if multiFile, let label = source.label {
                            prefix += "\(label):"
                        }
                        if showLineNumbers {
                            prefix += "\(index + 1):"
                        }
                        outputLines.append(prefix + line)
                    }
                }
            }

            if countOnly {
                if multiFile, let label = source.label {
                    outputLines.append("\(label):\(fileMatchCount)")
                } else {
                    outputLines.append("\(fileMatchCount)")
                }
            }
        }

        let stdout = outputLines.isEmpty ? "" : outputLines.joined(separator: "\n") + "\n"
        return WorkspaceStageOutcome(
            exitCode: matchedAny ? 0 : 1,
            stdout: stdout,
            wasTruncated: anyTruncated
        )
    }

    // MARK: - Private Helpers

    private static func parseLineCountAndPath(arguments: [String]) -> (count: Int, path: String?) {
        var lineCount = 10
        var filePath: String?
        var idx = 0

        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-n", idx + 1 < arguments.count, let parsed = Int(arguments[idx + 1]), parsed >= 0 {
                lineCount = parsed
                idx += 2
            } else if arg.hasPrefix("-n"), arg.count > 2, let parsed = Int(arg.dropFirst(2)), parsed >= 0 {
                lineCount = parsed
                idx += 1
            } else if arg.hasPrefix("-"), arg.count > 1, let parsed = Int(arg.dropFirst()), parsed >= 0 {
                lineCount = parsed
                idx += 1
            } else {
                filePath = arg
                idx += 1
            }
        }
        return (lineCount, filePath)
    }

    private static func loadSingleSource(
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

    private static func splitPreservingLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines: [String] = []
        var start = text.startIndex
        var idx = start
        while idx < text.endIndex {
            if text[idx] == "\n" {
                let next = text.index(after: idx)
                lines.append(String(text[start..<next]))
                start = next
                idx = next
            } else {
                idx = text.index(after: idx)
            }
        }
        if start < text.endIndex {
            lines.append(String(text[start..<text.endIndex]))
        }
        return lines
    }

    private static func splitContentLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var result = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("\n"), result.last == "" {
            result.removeLast()
        }
        return result
    }

    private static func collectRecursiveFiles(
        hostURL: URL,
        virtualPath: String,
        into sources: inout [(label: String?, text: String, truncated: Bool)]
    ) throws {
        try Task.checkCancellation()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: hostURL.path).sorted()) ?? []
        for name in names where !name.hasPrefix(".") {
            let childURL = hostURL.appendingPathComponent(name)
            let childVirtual = virtualPath == "/" ? "/\(name)" : "\(virtualPath)/\(name)"
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK { continue }
            if kind == S_IFDIR {
                try collectRecursiveFiles(hostURL: childURL, virtualPath: childVirtual, into: &sources)
            } else if kind == S_IFREG {
                if let read = try? WorkspaceCommandEngine.readFileUTF8Bounded(
                    at: childURL,
                    limitBytes: WorkspaceCommandEngine.maxOutputBytes
                ) {
                    sources.append((childVirtual, read.text, read.truncated))
                }
            }
        }
    }
}
