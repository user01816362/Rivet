import Darwin
import Foundation
import RivetCore

/// Workspace-scoped command & path Tab completion helper for `NativeRECLITransport`.
enum NativeRECLICompletion {
    enum Result {
        case none
        case updatedLine(buffer: [Character], cursorIndex: Int)
        case listCandidates([String])
    }

    static func complete(
        lineBuffer: [Character],
        cursorIndex: Int,
        workspaceRoot: URL,
        cwd: String,
        projectID: String
    ) -> Result {
        let prefixBeforeCursor = String(lineBuffer.prefix(cursorIndex))
        let suffixAfterCursor = String(lineBuffer.dropFirst(cursorIndex))

        let lastSpace = prefixBeforeCursor.lastIndex(where: \.isWhitespace)
        let isFirstToken = lastSpace == nil
        let tokenStart = lastSpace.map { prefixBeforeCursor.index(after: $0) } ?? prefixBeforeCursor.startIndex
        let currentToken = String(prefixBeforeCursor[tokenStart...])

        let candidates: [String]
        if isFirstToken {
            candidates = WorkspaceCommandEngine.supportedCommandNames
                .filter { $0.hasPrefix(currentToken) }
                .sorted()
        } else {
            candidates = workspacePathCandidates(
                matching: currentToken,
                workspaceRoot: workspaceRoot,
                cwd: cwd,
                projectID: projectID
            )
        }

        guard !candidates.isEmpty else {
            return .none
        }

        let common = longestCommonPrefix(candidates)
        let completionSuffix = (candidates.count == 1 && !common.hasSuffix("/")) ? " " : ""
        if common.count > currentToken.count || candidates.count == 1 {
            let head = String(prefixBeforeCursor[..<tokenStart])
            let updatedPrefix = head + common + completionSuffix
            return .updatedLine(
                buffer: Array(updatedPrefix + suffixAfterCursor),
                cursorIndex: updatedPrefix.count
            )
        }
        return .listCandidates(candidates)
    }

    private static func workspacePathCandidates(
        matching token: String,
        workspaceRoot: URL,
        cwd: String,
        projectID: String
    ) -> [String] {
        let dirPart: String
        let leafPrefix: String
        if let slash = token.lastIndex(of: "/") {
            dirPart = String(token[...slash])
            leafPrefix = String(token[token.index(after: slash)...])
        } else {
            dirPart = ""
            leafPrefix = token
        }

        let lookupDir = dirPart.isEmpty ? "." : dirPart
        let context = WorkspaceCommandContext(
            workspaceRoot: workspaceRoot,
            currentWorkingDirectory: cwd,
            projectID: projectID,
            activeBackend: .nativeIOSWorkspace,
            sanitizedCustomEnvironment: [:]
        )
        guard let resolved = try? WorkspaceCommandEngine.resolveWorkspacePath(lookupDir, context: context),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: resolved.hostURL.path).sorted() else {
            return []
        }

        var matches: [String] = []
        for entry in entries {
            if !leafPrefix.hasPrefix(".") && entry.hasPrefix(".") { continue }
            guard entry.hasPrefix(leafPrefix) else { continue }
            let childURL = resolved.hostURL.appendingPathComponent(entry)
            var st = stat()
            let isDir = childURL.path.withCString { Darwin.lstat($0, &st) } == 0
                && (st.st_mode & S_IFMT) == S_IFDIR
            matches.append(dirPart + entry + (isDir ? "/" : ""))
        }
        return matches
    }

    private static func longestCommonPrefix(_ values: [String]) -> String {
        guard var prefix = values.first else { return "" }
        for candidate in values.dropFirst() {
            while !candidate.hasPrefix(prefix), !prefix.isEmpty {
                prefix.removeLast()
            }
        }
        return prefix
    }

    enum EscapeAction {
        case historyUp
        case historyDown
        case cursorRight
        case cursorLeft
        case home
        case end
        case forwardDelete
        case ignored
    }

    static func decodeEscapeSequence(_ seq: String) -> EscapeAction {
        switch seq {
        case "\u{1B}[A", "\u{1B}OA": return .historyUp
        case "\u{1B}[B", "\u{1B}OB": return .historyDown
        case "\u{1B}[C", "\u{1B}OC": return .cursorRight
        case "\u{1B}[D", "\u{1B}OD": return .cursorLeft
        case "\u{1B}[H", "\u{1B}[1~", "\u{1B}OH": return .home
        case "\u{1B}[F", "\u{1B}[4~", "\u{1B}OF": return .end
        case "\u{1B}[3~": return .forwardDelete
        default: return .ignored
        }
    }

    static func welcomeBanner(workspaceName: String) -> String {
        [
            "\u{1B}[1;36mRivet Terminal — Native iOS RE CLI (Built-in Swift Tools)\u{1B}[0m",
            "\u{1B}[90mWorkspace:\u{1B}[0m \(workspaceName)  \u{1B}[90m|\u{1B}[0m  \u{1B}[32m100% offline, SafePath-sandboxed\u{1B}[0m",
            "\u{1B}[90mTip:\u{1B}[0m Type \u{1B}[1mhelp\u{1B}[0m for built-in POSIX & Mach-O/ARM64 commands, or switch to Remote SSH / Linux Rootfs from the backend menu.",
            ""
        ].joined(separator: "\r\n")
    }

    static func normalizeCRLF(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
    }
}
