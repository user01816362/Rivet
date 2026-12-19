import Darwin
import Foundation
import RivetCore

/// Pure-Swift workspace-sandboxed POSIX file & text stream commands.
/// Enforces `SafePath` confinement and unconditionally blocks mutations to immutable `Originals/`.
enum NativePOSIXCommands {
    // MARK: - Directory & File Mutation Commands (Originals/ Strictly Protected)

    static func runTree(
        arguments: [String],
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var maxDepth = 6
        var target = "."
        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-L", idx + 1 < arguments.count, let parsed = Int(arguments[idx + 1]), parsed > 0 {
                maxDepth = min(parsed, 16)
                idx += 2
            } else if !arg.hasPrefix("-") {
                target = arg
                idx += 1
            } else {
                idx += 1
            }
        }

        let resolved: (virtualPath: String, hostURL: URL)
        do {
            resolved = try WorkspaceCommandEngine.resolveWorkspacePath(target, context: context)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "tree: \(error.localizedDescription)")
        }

        var lines: [String] = [resolved.virtualPath]
        var dirCount = 0
        var fileCount = 0
        try walkTree(
            url: resolved.hostURL,
            prefix: "",
            depth: 0,
            maxDepth: maxDepth,
            lines: &lines,
            dirCount: &dirCount,
            fileCount: &fileCount
        )
        lines.append("")
        lines.append("\(dirCount) directories, \(fileCount) files")
        return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    static func runMkdir(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var createParents = false
        var paths: [String] = []
        for arg in arguments {
            if arg == "-p" {
                createParents = true
            } else if arg.hasPrefix("-") {
                return WorkspaceStageOutcome(exitCode: 2, stderr: "mkdir: unsupported option '\(arg)'")
            } else {
                paths.append(arg)
            }
        }
        guard !paths.isEmpty else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "mkdir: missing operand")
        }

        for raw in paths {
            do {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(raw, context: context)
                if WorkspaceCommandEngine.isInsideImmutableOriginals(
                    virtualPath: resolved.virtualPath,
                    hostURL: resolved.hostURL,
                    workspaceRoot: context.workspaceRoot
                ) {
                    return WorkspaceStageOutcome(
                        exitCode: 1,
                        stderr: "mkdir: cannot modify immutable Originals/ ('\(resolved.virtualPath)')."
                    )
                }
                try FileManager.default.createDirectory(
                    at: resolved.hostURL,
                    withIntermediateDirectories: createParents
                )
            } catch {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "mkdir: \(raw): \(error.localizedDescription)")
            }
        }
        return WorkspaceStageOutcome(exitCode: 0)
    }

    static func runTouch(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        let paths = arguments.filter { !$0.hasPrefix("-") }
        guard !paths.isEmpty else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "touch: missing file operand")
        }

        let fm = FileManager.default
        let now = Date()
        for raw in paths {
            do {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(raw, context: context)
                if WorkspaceCommandEngine.isInsideImmutableOriginals(
                    virtualPath: resolved.virtualPath,
                    hostURL: resolved.hostURL,
                    workspaceRoot: context.workspaceRoot
                ) {
                    return WorkspaceStageOutcome(
                        exitCode: 1,
                        stderr: "touch: cannot modify immutable Originals/ ('\(resolved.virtualPath)')."
                    )
                }
                if fm.fileExists(atPath: resolved.hostURL.path) {
                    try fm.setAttributes([.modificationDate: now], ofItemAtPath: resolved.hostURL.path)
                } else {
                    let parent = resolved.hostURL.deletingLastPathComponent()
                    guard fm.fileExists(atPath: parent.path) else {
                        return WorkspaceStageOutcome(exitCode: 1, stderr: "touch: parent directory does not exist for '\(raw)'")
                    }
                    try Data().write(to: resolved.hostURL, options: .atomic)
                }
            } catch {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "touch: \(raw): \(error.localizedDescription)")
            }
        }
        return WorkspaceStageOutcome(exitCode: 0)
    }

    static func runCP(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var recursive = false
        var positional: [String] = []
        for arg in arguments {
            if arg == "-r" || arg == "-R" || arg == "-a" {
                recursive = true
            } else if arg.hasPrefix("-") {
                return WorkspaceStageOutcome(exitCode: 2, stderr: "cp: unsupported option '\(arg)'")
            } else {
                positional.append(arg)
            }
        }
        guard positional.count == 2 else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "cp: usage: cp [-r] <source> <destination>")
        }

        do {
            let src = try WorkspaceCommandEngine.resolveWorkspacePath(positional[0], context: context)
            let dst = try WorkspaceCommandEngine.resolveWorkspacePath(positional[1], context: context)
            if WorkspaceCommandEngine.isInsideImmutableOriginals(
                virtualPath: dst.virtualPath,
                hostURL: dst.hostURL,
                workspaceRoot: context.workspaceRoot
            ) {
                return WorkspaceStageOutcome(
                    exitCode: 1,
                    stderr: "cp: cannot write into immutable Originals/ ('\(dst.virtualPath)')."
                )
            }

            let fm = FileManager.default
            var srcIsDir: ObjCBool = false
            guard fm.fileExists(atPath: src.hostURL.path, isDirectory: &srcIsDir) else {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "cp: no such file or directory: \(positional[0])")
            }
            if srcIsDir.boolValue && !recursive {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "cp: \(positional[0]) is a directory (use -r)")
            }

            var dstIsDir: ObjCBool = false
            let finalDstURL: URL
            if fm.fileExists(atPath: dst.hostURL.path, isDirectory: &dstIsDir), dstIsDir.boolValue {
                finalDstURL = dst.hostURL.appendingPathComponent(src.hostURL.lastPathComponent)
            } else {
                finalDstURL = dst.hostURL
            }
            _ = try SafePath.validateInsideRoot(finalDstURL, root: context.workspaceRoot)
            if fm.fileExists(atPath: finalDstURL.path) {
                try fm.removeItem(at: finalDstURL)
            }
            try fm.copyItem(at: src.hostURL, to: finalDstURL)
            return WorkspaceStageOutcome(exitCode: 0)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "cp: \(error.localizedDescription)")
        }
    }

    static func runMV(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        let positional = arguments.filter { !$0.hasPrefix("-") }
        guard positional.count == 2 else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "mv: usage: mv <source> <destination>")
        }

        do {
            let src = try WorkspaceCommandEngine.resolveWorkspacePath(positional[0], context: context)
            let dst = try WorkspaceCommandEngine.resolveWorkspacePath(positional[1], context: context)
            if WorkspaceCommandEngine.isInsideImmutableOriginals(
                virtualPath: src.virtualPath,
                hostURL: src.hostURL,
                workspaceRoot: context.workspaceRoot
            ) || WorkspaceCommandEngine.isInsideImmutableOriginals(
                virtualPath: dst.virtualPath,
                hostURL: dst.hostURL,
                workspaceRoot: context.workspaceRoot
            ) {
                return WorkspaceStageOutcome(
                    exitCode: 1,
                    stderr: "mv: cannot move into or out of immutable Originals/."
                )
            }

            let fm = FileManager.default
            guard fm.fileExists(atPath: src.hostURL.path) else {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "mv: no such file or directory: \(positional[0])")
            }

            var dstIsDir: ObjCBool = false
            let finalDstURL: URL
            if fm.fileExists(atPath: dst.hostURL.path, isDirectory: &dstIsDir), dstIsDir.boolValue {
                finalDstURL = dst.hostURL.appendingPathComponent(src.hostURL.lastPathComponent)
            } else {
                finalDstURL = dst.hostURL
            }
            _ = try SafePath.validateInsideRoot(finalDstURL, root: context.workspaceRoot)
            if fm.fileExists(atPath: finalDstURL.path) {
                try fm.removeItem(at: finalDstURL)
            }
            try fm.moveItem(at: src.hostURL, to: finalDstURL)
            return WorkspaceStageOutcome(exitCode: 0)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "mv: \(error.localizedDescription)")
        }
    }

    static func runRM(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var recursive = false
        var force = false
        var targets: [String] = []

        for arg in arguments {
            if arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    switch ch {
                    case "r", "R": recursive = true
                    case "f": force = true
                    default:
                        return WorkspaceStageOutcome(exitCode: 2, stderr: "rm: unsupported option '-\(ch)'")
                    }
                }
            } else {
                targets.append(arg)
            }
        }
        guard !targets.isEmpty else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "rm: missing operand")
        }

        let fm = FileManager.default
        for raw in targets {
            do {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(raw, context: context)
                if resolved.virtualPath == "/" {
                    return WorkspaceStageOutcome(exitCode: 1, stderr: "rm: refusing to remove workspace root '/'")
                }
                if WorkspaceCommandEngine.isInsideImmutableOriginals(
                    virtualPath: resolved.virtualPath,
                    hostURL: resolved.hostURL,
                    workspaceRoot: context.workspaceRoot
                ) {
                    return WorkspaceStageOutcome(
                        exitCode: 1,
                        stderr: "rm: cannot remove immutable Originals/ ('\(resolved.virtualPath)'). Originals are read-only."
                    )
                }

                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: resolved.hostURL.path, isDirectory: &isDir) else {
                    if force { continue }
                    return WorkspaceStageOutcome(exitCode: 1, stderr: "rm: cannot remove '\(raw)': No such file or directory")
                }
                if isDir.boolValue && !recursive {
                    return WorkspaceStageOutcome(exitCode: 1, stderr: "rm: cannot remove '\(raw)': Is a directory (use -r)")
                }
                try fm.removeItem(at: resolved.hostURL)
            } catch {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "rm: \(raw): \(error.localizedDescription)")
            }
        }
        return WorkspaceStageOutcome(exitCode: 0)
    }

    static func runBase64(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var decode = false
        var filePath: String?
        for arg in arguments {
            if arg == "-d" || arg == "-D" || arg == "--decode" {
                decode = true
            } else if !arg.hasPrefix("-") {
                filePath = arg
            }
        }

        let rawData: Data
        do {
            if let filePath {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(filePath, context: context)
                let reader = try BoundedFileReader(url: resolved.hostURL)
                let count = Int(min(reader.fileSize, UInt64(WorkspaceCommandEngine.maxOutputBytes)))
                rawData = try reader.readUpTo(offset: 0, maxCount: count)
            } else {
                rawData = Data((stdin ?? "").utf8)
            }
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "base64: \(error.localizedDescription)")
        }

        if decode {
            let cleaned = String(decoding: rawData, as: UTF8.self).filter { !$0.isWhitespace }
            guard let decoded = Data(base64Encoded: cleaned) else {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "base64: invalid base64 input")
            }
            return WorkspaceStageOutcome(exitCode: 0, stdout: String(decoding: decoded, as: UTF8.self))
        }
        return WorkspaceStageOutcome(exitCode: 0, stdout: rawData.base64EncodedString() + "\n")
    }

    // MARK: - Private Helpers

    private static func walkTree(
        url: URL,
        prefix: String,
        depth: Int,
        maxDepth: Int,
        lines: inout [String],
        dirCount: inout Int,
        fileCount: inout Int
    ) throws {
        try Task.checkCancellation()
        guard depth < maxDepth else { return }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.sorted() ?? []
        let visible = entries.filter { !$0.hasPrefix(".") }

        for (index, name) in visible.enumerated() {
            let isLast = index == visible.count - 1
            let connector = isLast ? "└── " : "├── "
            let childURL = url.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK {
                lines.append("\(prefix)\(connector)\(name) -> [symlink]")
                fileCount += 1
                continue
            }
            if kind == S_IFDIR {
                dirCount += 1
                lines.append("\(prefix)\(connector)\(name)/")
                let childPrefix = prefix + (isLast ? "    " : "│   ")
                try walkTree(
                    url: childURL,
                    prefix: childPrefix,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    lines: &lines,
                    dirCount: &dirCount,
                    fileCount: &fileCount
                )
            } else {
                fileCount += 1
                lines.append("\(prefix)\(connector)\(name)")
            }
        }
    }
}
