import Foundation
import RivetCore

/// Structured concurrency errors thrown by `TerminalSessionManager`.
public enum TerminalExecutionError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case sessionBusy(sessionID: String)

    public var structured: RivetStructuredError {
        switch self {
        case .sessionBusy(let sessionID):
            return RivetStructuredError(
                code: "env.terminal.session-busy",
                stage: "terminal-execute",
                message: "Terminal session '\(sessionID)' is already executing a command.",
                nextAction: "Wait for the active command to finish or interrupt it before starting another."
            )
        }
    }

    public var errorDescription: String? { structured.message }
    public var recoverySuggestion: String? { structured.nextAction }
}

/// Output stream classification for a single terminal scrollback entry.
public enum TerminalLineStream: String, Codable, Hashable, Sendable {
    case input
    case stdout
    case stderr
    case system
}

/// One bounded scrollback line recorded inside a `TerminalSession`.
public struct TerminalLine: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let stream: TerminalLineStream
    public let text: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        stream: TerminalLineStream,
        text: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.stream = stream
        self.text = text
    }
}

/// Structured result of executing a single command line inside a workspace-scoped terminal session.
public struct TerminalCommandResult: Codable, Hashable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let wasTruncated: Bool
    public let wasCancelled: Bool
    public let currentWorkingDirectory: String

    public init(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        wasTruncated: Bool = false,
        wasCancelled: Bool = false,
        currentWorkingDirectory: String
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.wasTruncated = wasTruncated
        self.wasCancelled = wasCancelled
        self.currentWorkingDirectory = currentWorkingDirectory
    }
}

/// Match returned by `TerminalSessionManager.searchScrollback(sessionID:query:)`.
public struct TerminalSearchMatch: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let lineID: UUID
    public let lineIndex: Int
    public let text: String

    public init(
        id: UUID = UUID(),
        lineID: UUID,
        lineIndex: Int,
        text: String
    ) {
        self.id = id
        self.lineID = lineID
        self.lineIndex = lineIndex
        self.text = text
    }
}

/// State snapshot of a single interactive user or isolated agent terminal session.
public struct TerminalSession: Identifiable, Codable, Hashable, Sendable {
    /// Hard scrollback line cap per session to prevent unbounded memory growth.
    public static let maxScrollbackLines: Int = 2_000

    /// Hard command history cap per session to prevent unbounded memory growth.
    public static let maxCommandHistoryCount: Int = 500

    /// Hard single-command output cap (2 MiB) to protect against Jetsam OOM kills on iOS.
    public static let maxSingleCommandOutputBytes: Int = 2 * 1_048_576

    public let id: String
    public var title: String
    public let projectID: String
    public var activeBackend: ExecutionBackend
    public var currentWorkingDirectory: String
    public var lines: [TerminalLine]
    public var commandHistory: [String]
    public var isRunningCommand: Bool
    public let isAgentSession: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        projectID: String,
        activeBackend: ExecutionBackend = .nativeIOSWorkspace,
        currentWorkingDirectory: String = "/",
        lines: [TerminalLine] = [],
        commandHistory: [String] = [],
        isRunningCommand: Bool = false,
        isAgentSession: Bool
    ) {
        self.id = id
        self.title = title
        self.projectID = projectID
        self.activeBackend = activeBackend
        self.currentWorkingDirectory = currentWorkingDirectory
        if lines.count > Self.maxScrollbackLines {
            self.lines = Array(lines.suffix(Self.maxScrollbackLines))
        } else {
            self.lines = lines
        }
        if commandHistory.count > Self.maxCommandHistoryCount {
            self.commandHistory = Array(commandHistory.suffix(Self.maxCommandHistoryCount))
        } else {
            self.commandHistory = commandHistory
        }
        self.isRunningCommand = isRunningCommand
        self.isAgentSession = isAgentSession
    }
}
