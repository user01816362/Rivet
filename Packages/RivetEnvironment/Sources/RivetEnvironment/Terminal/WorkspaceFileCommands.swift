import Darwin
import Foundation
import RivetCore

/// Workspace-scoped filesystem built-in commands (`ls`, `cat`, `find`, `sha256`, `stat`)
/// strictly confined to `context.workspaceRoot` via `SafePath` and `BoundedFileReader`.
enum WorkspaceFileCommands {
    static func runLS(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var showHidden = false
        var longFormat = false
        var recursive = false
        var paths: [String] = []

        for arg in arguments {
            if arg.hasPrefix("-"), arg.count > 1 {
                for flag in arg.dropFirst() {
                    if flag == "a" { showHidden = true }
                    if flag == "l" { longFormat = true }
                    if flag == "R" { recursive = true }
                }
            } else {
                paths.append(arg)
            }
        }

        let target = paths.first ?? "."
        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(target, context: context)
            let fm = FileManager.default
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolved.hostURL.path, isDirectory: &isDir) else {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "ls: no such file or directory: \(target)")
            }
            if !isDir.boolValue {
                return WorkspaceStageOutcome(exitCode: 0, stdout: resolved.hostURL.lastPathComponent + "\n")
            }

            if recursive {
                var sections: [String] = []
                collectLSRecursive(
                    hostURL: resolved.hostURL,
                    virtualPath: resolved.virtualPath,
                    showHidden: showHidden,
                    longFormat: longFormat,
                    sections: &sections
                )
                return WorkspaceStageOutcome(exitCode: 0, stdout: sections.joined(separator: "\n"))
            }

            let outputLines = listDirectoryEntries(
                at: resolved.hostURL,
                showHidden: showHidden,
                longFormat: longFormat
            )
            let text = outputLines.isEmpty ? "" : outputLines.joined(separator: "\n") + "\n"
            return WorkspaceStageOutcome(exitCode: 0, stdout: text)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "ls: \(error.localizedDescription)")
        }
    }

    private static func listDirectoryEntries(
        at directoryURL: URL,
        showHidden: Bool,
        longFormat: Bool
    ) -> [String] {
        let rawEntries = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path).sorted()) ?? []
        let filtered = rawEntries.filter { showHidden || !$0.hasPrefix(".") }
        var outputLines: [String] = []
        for name in filtered {
            if longFormat {
                let childURL = directoryURL.appendingPathComponent(name)
                var st = stat()
                let rc = childURL.path.withCString { Darwin.lstat($0, &st) }
                if rc == 0 {
                    let typeChar: String
                    switch st.st_mode & S_IFMT {
                    case S_IFDIR: typeChar = "d"
                    case S_IFLNK: typeChar = "l"
                    default: typeChar = "-"
                    }
                    let modeOctal = String(st.st_mode & 0o777, radix: 8)
                    outputLines.append("\(typeChar)\(modeOctal) \(st.st_size) \(name)")
                } else {
                    outputLines.append("? 0 \(name)")
                }
            } else {
                outputLines.append(name)
            }
        }
        return outputLines
    }

    private static func collectLSRecursive(
        hostURL: URL,
        virtualPath: String,
        showHidden: Bool,
        longFormat: Bool,
        sections: inout [String]
    ) {
        let lines = listDirectoryEntries(at: hostURL, showHidden: showHidden, longFormat: longFormat)
        var section = "\(virtualPath):\n"
        if !lines.isEmpty {
            section += lines.joined(separator: "\n") + "\n"
        }
        sections.append(section)

        let rawEntries = (try? FileManager.default.contentsOfDirectory(atPath: hostURL.path).sorted()) ?? []
        for name in rawEntries where showHidden || !name.hasPrefix(".") {
            let childURL = hostURL.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                let childVirtual = virtualPath == "/" ? "/\(name)" : "\(virtualPath)/\(name)"
                collectLSRecursive(
                    hostURL: childURL,
                    virtualPath: childVirtual,
                    showHidden: showHidden,
                    longFormat: longFormat,
                    sections: &sections
                )
            }
        }
    }

    static func runCat(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        if arguments.isEmpty {
            return WorkspaceStageOutcome(exitCode: 0, stdout: stdin ?? "")
        }

        var output = ""
        var truncated = false
        for rawPath in arguments {
            try Task.checkCancellation()
            do {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(rawPath, context: context)
                let remaining = max(0, WorkspaceCommandEngine.maxOutputBytes - output.utf8.count)
                if remaining == 0 {
                    truncated = true
                    break
                }
                let readResult = try WorkspaceCommandEngine.readFileUTF8Bounded(
                    at: resolved.hostURL,
                    limitBytes: remaining
                )
                output.append(readResult.text)
                if readResult.truncated {
                    truncated = true
                    break
                }
            } catch {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "cat: \(rawPath): \(error.localizedDescription)")
            }
        }
        return WorkspaceStageOutcome(exitCode: 0, stdout: output, wasTruncated: truncated)
    }

    static func runFind(
        arguments: [String],
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var startPath = "."
        var nameGlob: String?
        var typeFilter: String?
        var idx = 0

        if let first = arguments.first, !first.hasPrefix("-") {
            startPath = first
            idx = 1
        }
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-name", idx + 1 < arguments.count {
                nameGlob = arguments[idx + 1]
                idx += 2
            } else if arg == "-type", idx + 1 < arguments.count {
                typeFilter = arguments[idx + 1]
                idx += 2
            } else {
                idx += 1
            }
        }

        let resolved: (virtualPath: String, hostURL: URL)
        do {
            resolved = try WorkspaceCommandEngine.resolveWorkspacePath(startPath, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "find: \(error.localizedDescription)")
        }

        var results: [String] = []
        try walkFind(
            hostURL: resolved.hostURL,
            virtualPath: resolved.virtualPath,
            nameGlob: nameGlob,
            typeFilter: typeFilter,
            results: &results
        )
        let stdout = results.isEmpty ? "" : results.joined(separator: "\n") + "\n"
        return WorkspaceStageOutcome(exitCode: 0, stdout: stdout)
    }

    static func runSHA256(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        if arguments.isEmpty {
            let digest = StreamingHasher.sha256Hex(of: Data((stdin ?? "").utf8))
            return WorkspaceStageOutcome(exitCode: 0, stdout: "\(digest)  -\n")
        }

        var lines: [String] = []
        for rawPath in arguments {
            try Task.checkCancellation()
            do {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(rawPath, context: context)
                let digest = try StreamingHasher.sha256Hex(ofFileAt: resolved.hostURL)
                lines.append("\(digest)  \(rawPath)")
            } catch {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "sha256: \(rawPath): \(error.localizedDescription)")
            }
        }
        return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    static func runStat(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        guard let rawPath = arguments.first else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "stat: missing path operand")
        }
        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(rawPath, context: context)
            var st = stat()
            guard resolved.hostURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "stat: cannot stat '\(rawPath)' (errno \(errno))")
            }
            let kind: String
            switch st.st_mode & S_IFMT {
            case S_IFREG: kind = "regular file"
            case S_IFDIR: kind = "directory"
            case S_IFLNK: kind = "symbolic link"
            default: kind = "special"
            }
            let mode = String(st.st_mode & 0o777, radix: 8)
            let output = "Path: \(resolved.virtualPath)\nType: \(kind)\nSize: \(st.st_size) bytes\nMode: 0\(mode)\n"
            return WorkspaceStageOutcome(exitCode: 0, stdout: output)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "stat: \(error.localizedDescription)")
        }
    }

    // MARK: - Private Helpers

    private static func walkFind(
        hostURL: URL,
        virtualPath: String,
        nameGlob: String?,
        typeFilter: String?,
        results: inout [String]
    ) throws {
        try Task.checkCancellation()
        var st = stat()
        guard hostURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { return }

        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return
        }
        let isDir = fileType == S_IFDIR
        let isFile = fileType == S_IFREG

        let baseName = virtualPath == "/" ? "/" : (virtualPath as NSString).lastPathComponent
        let matchesType = (typeFilter == nil)
            || (typeFilter == "f" && isFile)
            || (typeFilter == "d" && isDir)
        let matchesName = nameGlob.map { matchesGlob(baseName, pattern: $0) } ?? true

        if matchesType && matchesName {
            results.append(virtualPath)
        }

        guard isDir else { return }
        let children = (try? FileManager.default.contentsOfDirectory(atPath: hostURL.path).sorted()) ?? []
        for child in children {
            let childHost = hostURL.appendingPathComponent(child)
            let childVirtual = virtualPath == "/" ? "/\(child)" : "\(virtualPath)/\(child)"
            try walkFind(
                hostURL: childHost,
                virtualPath: childVirtual,
                nameGlob: nameGlob,
                typeFilter: typeFilter,
                results: &results
            )
        }
    }

    private static func matchesGlob(_ text: String, pattern: String) -> Bool {
        let t = Array(text)
        let p = Array(pattern)
        var ti = 0
        var pi = 0
        var starIdx: Int?
        var matchIdx = 0

        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) {
                ti += 1
                pi += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi
                matchIdx = ti
                pi += 1
            } else if let star = starIdx {
                pi = star + 1
                matchIdx += 1
                ti = matchIdx
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" {
            pi += 1
        }
        return pi == p.count
    }
}
