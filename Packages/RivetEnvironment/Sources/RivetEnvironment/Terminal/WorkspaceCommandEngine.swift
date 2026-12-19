import Foundation
import RivetCore

/// Structured permission errors thrown by workspace-scoped shell redirection guards.
public enum WorkspaceRedirectionError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case immutableOriginalsForbidden(path: String)

    public var structured: RivetStructuredError {
        switch self {
        case .immutableOriginalsForbidden(let path):
            return RivetStructuredError(
                code: "env.terminal.immutable-originals",
                stage: "terminal-redirection",
                message: "Cannot redirect output into immutable Originals/. Target '\(path)' is read-only.",
                nextAction: "Redirect output into Source/, Reports/, or a scratch file instead."
            )
        }
    }

    public var errorDescription: String? { structured.message }
    public var recoverySuggestion: String? { structured.nextAction }
}

/// Execution context for a single workspace-scoped command invocation.
struct WorkspaceCommandContext: Sendable {
    let workspaceRoot: URL
    let currentWorkingDirectory: String
    let projectID: String
    let activeBackend: ExecutionBackend
    let sanitizedCustomEnvironment: [String: String]
    let commandHistory: [String]

    init(
        workspaceRoot: URL,
        currentWorkingDirectory: String,
        projectID: String,
        activeBackend: ExecutionBackend,
        sanitizedCustomEnvironment: [String: String],
        commandHistory: [String] = []
    ) {
        self.workspaceRoot = workspaceRoot
        self.currentWorkingDirectory = currentWorkingDirectory
        self.projectID = projectID
        self.activeBackend = activeBackend
        self.sanitizedCustomEnvironment = sanitizedCustomEnvironment
        self.commandHistory = commandHistory
    }
}

/// Output of one stage or full pipeline run inside `WorkspaceCommandEngine`.
struct WorkspaceStageOutcome: Sendable {
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var wasTruncated: Bool
    var newWorkingDirectory: String?
    var shouldClearScrollback: Bool

    init(
        exitCode: Int32 = 0,
        stdout: String = "",
        stderr: String = "",
        wasTruncated: Bool = false,
        newWorkingDirectory: String? = nil,
        shouldClearScrollback: Bool = false
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.wasTruncated = wasTruncated
        self.newWorkingDirectory = newWorkingDirectory
        self.shouldClearScrollback = shouldClearScrollback
    }
}

/// Workspace-scoped safe command engine enforcing `SafePath` root isolation,
/// strictly sanitized environment variables, real shell pipes (`|`), workspace-bounded
/// output redirection (`>`, `>>`), cooperative cancellation, and a 2 MiB output cap.
enum WorkspaceCommandEngine {
    static let maxOutputBytes: Int = TerminalSession.maxSingleCommandOutputBytes

    static func execute(
        commandLine: String,
        context: WorkspaceCommandContext
    ) async throws -> WorkspaceStageOutcome {
        let parsed: ParsedCommandLine
        do {
            parsed = try WorkspaceShellParser.parse(commandLine)
        } catch {
            return WorkspaceStageOutcome(
                exitCode: 2,
                stderr: error.localizedDescription
            )
        }

        guard !parsed.stages.isEmpty else {
            return WorkspaceStageOutcome(exitCode: 0)
        }

        let isSingleStage = parsed.stages.count == 1
        var stdinData: String? = nil
        var combinedStderr = ""
        var truncated = false
        var lastExitCode: Int32 = 0
        var updatedCWD: String? = nil
        var shouldClear = false

        for stage in parsed.stages {
            try Task.checkCancellation()

            let stageResult = try runStage(
                stage,
                stdin: stdinData,
                context: context,
                allowStateMutation: isSingleStage
            )

            let capped = capUTF8(stageResult.stdout, limitBytes: maxOutputBytes)
            stdinData = capped.text
            if stageResult.wasTruncated || capped.truncated {
                truncated = true
            }
            if !stageResult.stderr.isEmpty {
                if !combinedStderr.isEmpty && !combinedStderr.hasSuffix("\n") {
                    combinedStderr.append("\n")
                }
                combinedStderr.append(stageResult.stderr)
            }
            lastExitCode = stageResult.exitCode
            if let nextCWD = stageResult.newWorkingDirectory {
                updatedCWD = nextCWD
            }
            if stageResult.shouldClearScrollback {
                shouldClear = true
            }
        }

        let finalStdout = stdinData ?? ""
        if let redirection = parsed.redirection, lastExitCode == 0 {
            do {
                try writeRedirection(
                    content: finalStdout,
                    redirection: redirection,
                    context: context
                )
                return WorkspaceStageOutcome(
                    exitCode: 0,
                    stdout: "",
                    stderr: combinedStderr,
                    wasTruncated: truncated,
                    newWorkingDirectory: updatedCWD,
                    shouldClearScrollback: shouldClear
                )
            } catch {
                return WorkspaceStageOutcome(
                    exitCode: 1,
                    stdout: "",
                    stderr: error.localizedDescription,
                    wasTruncated: truncated,
                    newWorkingDirectory: updatedCWD
                )
            }
        }

        return WorkspaceStageOutcome(
            exitCode: lastExitCode,
            stdout: finalStdout,
            stderr: combinedStderr,
            wasTruncated: truncated,
            newWorkingDirectory: updatedCWD,
            shouldClearScrollback: shouldClear
        )
    }

    // MARK: - Path Resolution & Output Bounding

    /// Resolves a user-entered shell path strictly within `context.workspaceRoot`,
    /// rejecting any `..` escape above root, backslashes, NUL bytes, or escaping symlinks.
    static func resolveWorkspacePath(
        _ rawPath: String,
        context: WorkspaceCommandContext
    ) throws -> (virtualPath: String, hostURL: URL) {
        guard !rawPath.isEmpty else {
            throw RivetCoreError.pathTraversal(path: rawPath)
        }
        guard !rawPath.utf8.contains(0), !rawPath.contains("\\") else {
            throw RivetCoreError.pathTraversal(path: rawPath)
        }

        var stack: [String]
        if rawPath.hasPrefix("/") {
            stack = []
        } else {
            stack = context.currentWorkingDirectory
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
        }

        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for segment in segments {
            if segment.isEmpty || segment == "." {
                continue
            }
            if segment == ".." {
                guard !stack.isEmpty else {
                    throw RivetCoreError.pathTraversal(path: rawPath)
                }
                stack.removeLast()
                continue
            }
            guard SafePath.isSafeSingleComponent(segment) else {
                throw RivetCoreError.invalidPathComponent(component: segment)
            }
            stack.append(segment)
        }

        if stack.isEmpty {
            let rootValidated = try SafePath.validateInsideRoot(context.workspaceRoot, root: context.workspaceRoot)
            return ("/", rootValidated)
        }

        let relativePath = stack.joined(separator: "/")
        let resolvedURL = try SafePath.resolve(relativePath: relativePath, inside: context.workspaceRoot)
        let validatedURL = try SafePath.validateInsideRoot(resolvedURL, root: context.workspaceRoot)
        return ("/" + relativePath, validatedURL)
    }

    static func capUTF8(_ text: String, limitBytes: Int) -> (text: String, truncated: Bool) {
        guard text.utf8.count > limitBytes else {
            return (text, false)
        }
        let prefixBytes = text.utf8.prefix(limitBytes)
        return (String(decoding: prefixBytes, as: UTF8.self), true)
    }

    static func readFileUTF8Bounded(at url: URL, limitBytes: Int) throws -> (text: String, truncated: Bool) {
        let reader = try BoundedFileReader(url: url)
        let toRead = Int(Swift.min(reader.fileSize, UInt64(limitBytes)))
        let data = try reader.readUpTo(offset: 0, maxCount: toRead)
        let text = String(decoding: data, as: UTF8.self)
        return (text, reader.fileSize > UInt64(limitBytes))
    }

    static func isBlockedSecretKey(_ key: String) -> Bool {
        let upper = key.uppercased()
        let blockedTokens = [
            "SECRET", "TOKEN", "PASSWORD", "PASSWD", "API_KEY", "APIKEY",
            "KEYCHAIN", "PRIVATE", "CREDENTIAL", "AUTH", "AWS_", "GITHUB_",
            "OPENAI_", "ANTHROPIC_", "GOOGLE_", "BEARER"
        ]
        return blockedTokens.contains { upper.contains($0) }
    }

    static let supportedCommandNames: [String] = [
        "base64", "cat", "cd", "clear", "cp", "cut", "diff", "disasm",
        "echo", "env", "evidence", "file", "find", "git", "grep", "head",
        "help", "hexdump", "history", "ls", "macho", "mkdir", "mv", "nm",
        "otool", "plist", "pwd", "rm", "sed", "sha256", "sha256sum",
        "sort", "stat", "strings", "swift-demangle", "tail", "touch",
        "tr", "tree", "uniq", "wc", "xxd"
    ]

    // MARK: - Stage Dispatch

    private static func runStage(
        _ stage: CommandStage,
        stdin: String?,
        context: WorkspaceCommandContext,
        allowStateMutation: Bool
    ) throws -> WorkspaceStageOutcome {
        switch stage.command {
        case "pwd": return WorkspaceStageOutcome(exitCode: 0, stdout: context.currentWorkingDirectory + "\n")
        case "cd": return runCD(arguments: stage.arguments, context: context, allowMutation: allowStateMutation)
        case "ls": return WorkspaceFileCommands.runLS(arguments: stage.arguments, context: context)
        case "tree": return try NativePOSIXCommands.runTree(arguments: stage.arguments, context: context)
        case "mkdir": return NativePOSIXCommands.runMkdir(arguments: stage.arguments, context: context)
        case "touch": return NativePOSIXCommands.runTouch(arguments: stage.arguments, context: context)
        case "cp": return NativePOSIXCommands.runCP(arguments: stage.arguments, context: context)
        case "mv": return NativePOSIXCommands.runMV(arguments: stage.arguments, context: context)
        case "rm": return NativePOSIXCommands.runRM(arguments: stage.arguments, context: context)
        case "cat": return try WorkspaceFileCommands.runCat(arguments: stage.arguments, stdin: stdin, context: context)
        case "head": return try WorkspaceCommandBuiltins.runHead(arguments: stage.arguments, stdin: stdin, context: context)
        case "tail": return try WorkspaceCommandBuiltins.runTail(arguments: stage.arguments, stdin: stdin, context: context)
        case "wc": return try WorkspaceCommandBuiltins.runWC(arguments: stage.arguments, stdin: stdin, context: context)
        case "grep": return try WorkspaceCommandBuiltins.runGrep(arguments: stage.arguments, stdin: stdin, context: context)
        case "find": return try WorkspaceFileCommands.runFind(arguments: stage.arguments, context: context)
        case "stat": return WorkspaceFileCommands.runStat(arguments: stage.arguments, context: context)
        case "diff": return NativePOSIXCommands.runDiff(arguments: stage.arguments, context: context)
        case "sed": return try NativePOSIXCommands.runSed(arguments: stage.arguments, stdin: stdin, context: context)
        case "sort": return try NativePOSIXCommands.runSort(arguments: stage.arguments, stdin: stdin, context: context)
        case "uniq": return try NativePOSIXCommands.runUniq(arguments: stage.arguments, stdin: stdin, context: context)
        case "cut": return try NativePOSIXCommands.runCut(arguments: stage.arguments, stdin: stdin, context: context)
        case "tr": return NativePOSIXCommands.runTr(arguments: stage.arguments, stdin: stdin)
        case "base64": return NativePOSIXCommands.runBase64(arguments: stage.arguments, stdin: stdin, context: context)
        case "echo": return runEcho(arguments: stage.arguments)
        case "env": return runEnv(context: context)
        case "history": return runHistory(context: context)
        case "clear": return WorkspaceStageOutcome(exitCode: 0, shouldClearScrollback: allowStateMutation)
        case "help": return WorkspaceStageOutcome(exitCode: 0, stdout: helpText)
        case "sha256", "sha256sum": return try WorkspaceFileCommands.runSHA256(arguments: stage.arguments, stdin: stdin, context: context)
        case "file": return NativeRECommands.runFile(arguments: stage.arguments, context: context)
        case "macho": return NativeRECommands.runMachO(arguments: stage.arguments, context: context)
        case "otool": return NativeRECommands.runOtool(arguments: stage.arguments, context: context)
        case "nm": return NativeRECommands.runNM(arguments: stage.arguments, context: context)
        case "disasm": return NativeRECommands.runDisasm(arguments: stage.arguments, context: context)
        case "strings": return try NativeRECommands.runStrings(arguments: stage.arguments, stdin: stdin, context: context)
        case "xxd", "hexdump": return NativeRECommands.runXXD(arguments: stage.arguments, stdin: stdin, context: context)
        case "plist": return NativeRECommands.runPlist(arguments: stage.arguments, context: context)
        case "swift-demangle": return NativeRECommands.runSwiftDemangle(arguments: stage.arguments, stdin: stdin)
        case "git": return NativeRECommands.runGit(arguments: stage.arguments, context: context)
        case "evidence": return NativeRECommands.runEvidence(arguments: stage.arguments, context: context)
        default:
            return WorkspaceStageOutcome(
                exitCode: 127,
                stderr: "Unsupported workspace command '\(stage.command)'. Run 'help' to list available built-ins."
            )
        }
    }

    private static func runHistory(context: WorkspaceCommandContext) -> WorkspaceStageOutcome {
        let lines = context.commandHistory.enumerated().map { idx, cmd in
            String(format: "%4d  %@", idx + 1, cmd)
        }
        let out = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return WorkspaceStageOutcome(exitCode: 0, stdout: out)
    }

    // MARK: - Core Shell Built-ins

    private static func runCD(
        arguments: [String],
        context: WorkspaceCommandContext,
        allowMutation: Bool
    ) -> WorkspaceStageOutcome {
        let target = arguments.first ?? "/"
        do {
            let resolved = try resolveWorkspacePath(target, context: context)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved.hostURL.path, isDirectory: &isDir),
                  isDir.boolValue else {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "cd: not a directory: \(target)")
            }
            return WorkspaceStageOutcome(
                exitCode: 0,
                newWorkingDirectory: allowMutation ? resolved.virtualPath : nil
            )
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "cd: \(error.localizedDescription)")
        }
    }

    private static func runEcho(arguments: [String]) -> WorkspaceStageOutcome {
        var suppressNewline = false
        var startIndex = 0
        if arguments.first == "-n" {
            suppressNewline = true
            startIndex = 1
        }
        let body = arguments.dropFirst(startIndex).joined(separator: " ")
        return WorkspaceStageOutcome(exitCode: 0, stdout: suppressNewline ? body : body + "\n")
    }

    private static func runEnv(context: WorkspaceCommandContext) -> WorkspaceStageOutcome {
        // Strictly sanitized workspace variables ONLY — never reads ProcessInfo.processInfo.environment.
        var safeEnv: [String: String] = [
            "LC_ALL": "C.UTF-8",
            "PWD": context.currentWorkingDirectory,
            "RIVET_BACKEND": context.activeBackend.rawValue,
            "RIVET_PROJECT_ID": context.projectID,
            "TERM": "xterm-256color",
            "WORKSPACE_ROOT": "/"
        ]
        for (key, value) in context.sanitizedCustomEnvironment {
            guard !isBlockedSecretKey(key) else { continue }
            safeEnv[key] = SecretRedactor.redact(value).redacted
        }
        let lines = safeEnv.keys.sorted().map { "\($0)=\(safeEnv[$0] ?? "")" }
        return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private static func writeRedirection(
        content: String,
        redirection: OutputRedirection,
        context: WorkspaceCommandContext
    ) throws {
        let resolved = try resolveWorkspacePath(redirection.targetPath, context: context)
        if isInsideImmutableOriginals(
            virtualPath: resolved.virtualPath,
            hostURL: resolved.hostURL,
            workspaceRoot: context.workspaceRoot
        ) {
            throw WorkspaceRedirectionError.immutableOriginalsForbidden(path: resolved.virtualPath)
        }

        let capped = capUTF8(content, limitBytes: maxOutputBytes)
        let data = Data(capped.text.utf8)
        let fm = FileManager.default
        let parent = resolved.hostURL.deletingLastPathComponent()
        _ = try SafePath.validateInsideRoot(parent, root: context.workspaceRoot)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        switch redirection.mode {
        case .overwrite:
            try data.write(to: resolved.hostURL, options: .atomic)
        case .append:
            if fm.fileExists(atPath: resolved.hostURL.path) {
                let handle = try FileHandle(forWritingTo: resolved.hostURL)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: resolved.hostURL, options: .atomic)
            }
        }
    }

    static func isInsideImmutableOriginals(
        virtualPath: String,
        hostURL: URL,
        workspaceRoot: URL
    ) -> Bool {
        let virtualComponents = virtualPath.split(separator: "/", omittingEmptySubsequences: true)
        if let first = virtualComponents.first, first.lowercased() == "originals" {
            return true
        }
        if let canonicalRoot = try? SafePath.validateInsideRoot(workspaceRoot, root: workspaceRoot),
           let canonicalTarget = try? SafePath.validateInsideRoot(hostURL, root: workspaceRoot) {
            let rootPath = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
            if canonicalTarget.path.hasPrefix(rootPath) {
                let rel = String(canonicalTarget.path.dropFirst(rootPath.count))
                if let firstHost = rel.split(separator: "/", omittingEmptySubsequences: true).first,
                   firstHost.lowercased() == "originals" {
                    return true
                }
            }
        }
        return false
    }

    private static let helpText = """
    Native iOS RE CLI (Built-in Swift Tools, root-scoped via SafePath):
      POSIX: pwd, cd, ls [-laR], tree [-L N], mkdir [-p], touch, cp [-r], mv, rm [-rf],
             cat, head, tail, wc, grep [-invcr], find, stat, diff, sed, sort [-urn],
             uniq [-cdu], cut, tr, base64 [-d], echo, env, history, clear, help
      RE:    file, macho, otool [-hlLS], nm [-ugC], disasm, strings [-n N],
             xxd/hexdump [-s off -n len], sha256/sha256sum, plist, swift-demangle,
             git [status|log|diff|branch], evidence <query>
    Supports pipelines (|) and workspace-bounded redirection (> and >>). Originals/ is read-only.
    """
}
