import Foundation
import RivetCore

/// Multi-session terminal manager that keeps interactive user sessions strictly isolated from
/// agent job sessions, persists working directories per session, bounds scrollback at 2,000 lines,
/// supports scrollback search, and supports cooperative command interruption.
public actor TerminalSessionManager {
    private struct ManagedSession {
        var session: TerminalSession
        let workspaceRoot: URL
        let sanitizedCustomEnvironment: [String: String]
    }

    private var managedSessions: [String: ManagedSession] = [:]
    private var activeTasks: [String: Task<WorkspaceStageOutcome, Error>] = [:]
    private var interruptedSessions: Set<String> = []

    public init() {}

    // MARK: - Session Lifecycle (Strict User vs. Agent Separation)

    /// Creates an interactive user terminal session (`isAgentSession == false`).
    @discardableResult
    public func createUserSession(
        id: String = UUID().uuidString,
        title: String,
        projectID: String,
        workspaceRoot: URL,
        activeBackend: ExecutionBackend = .nativeIOSWorkspace,
        customEnvironment: [String: String] = [:]
    ) throws -> TerminalSession {
        try createSession(
            id: id,
            title: title,
            projectID: projectID,
            workspaceRoot: workspaceRoot,
            activeBackend: activeBackend,
            isAgentSession: false,
            customEnvironment: customEnvironment
        )
    }

    /// Creates an isolated agent job terminal session (`isAgentSession == true`).
    @discardableResult
    public func createAgentSession(
        id: String = UUID().uuidString,
        title: String,
        projectID: String,
        workspaceRoot: URL,
        activeBackend: ExecutionBackend = .nativeIOSWorkspace,
        customEnvironment: [String: String] = [:]
    ) throws -> TerminalSession {
        try createSession(
            id: id,
            title: title,
            projectID: projectID,
            workspaceRoot: workspaceRoot,
            activeBackend: activeBackend,
            isAgentSession: true,
            customEnvironment: customEnvironment
        )
    }

    /// Returns all interactive user sessions only (never includes agent sessions).
    public func userSessions() -> [TerminalSession] {
        managedSessions.values
            .map(\.session)
            .filter { !$0.isAgentSession }
            .sorted { $0.id < $1.id }
    }

    /// Returns all agent job sessions only (never includes interactive user sessions).
    public func agentSessions() -> [TerminalSession] {
        managedSessions.values
            .map(\.session)
            .filter { $0.isAgentSession }
            .sorted { $0.id < $1.id }
    }

    public func session(id: String) -> TerminalSession? {
        managedSessions[id]?.session
    }

    public func closeSession(id: String) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        interruptedSessions.remove(id)
        managedSessions.removeValue(forKey: id)
    }

    // MARK: - Command Execution, Cancellation & Scrollback Search

    /// Executes a workspace-scoped command in `sessionID`.
    /// Enforces strict separation: `asAgent` MUST match the session's `isAgentSession` role.
    public func execute(
        command: String,
        inSession sessionID: String,
        asAgent: Bool = false,
        beforeExecuteHook: (@Sendable () async throws -> Void)? = nil
    ) async throws -> TerminalCommandResult {
        guard var managed = managedSessions[sessionID] else {
            throw RivetEnvironmentError.terminalSessionNotFound(sessionID: sessionID)
        }
        guard managed.session.isAgentSession == asAgent else {
            throw RivetEnvironmentError.sessionIsolationViolation(
                sessionID: sessionID,
                requestedAgentRole: asAgent,
                sessionIsAgent: managed.session.isAgentSession
            )
        }

        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let cwdBefore = managed.session.currentWorkingDirectory
        if !trimmedCommand.isEmpty {
            managed.session.commandHistory.append(trimmedCommand)
        }
        appendLines(
            [TerminalLine(stream: .input, text: "\(cwdBefore)$ \(command)")],
            to: &managed.session
        )
        managed.session.isRunningCommand = true
        managedSessions[sessionID] = managed
        interruptedSessions.remove(sessionID)

        let context = WorkspaceCommandContext(
            workspaceRoot: managed.workspaceRoot,
            currentWorkingDirectory: cwdBefore,
            projectID: managed.session.projectID,
            activeBackend: managed.session.activeBackend,
            sanitizedCustomEnvironment: managed.sanitizedCustomEnvironment
        )

        let task = Task<WorkspaceStageOutcome, Error> {
            if let beforeExecuteHook {
                try await beforeExecuteHook()
            }
            try Task.checkCancellation()
            return try await WorkspaceCommandEngine.execute(commandLine: command, context: context)
        }
        activeTasks[sessionID] = task

        let outcomeResult = await task.result
        activeTasks.removeValue(forKey: sessionID)
        let wasInterrupted = interruptedSessions.remove(sessionID) != nil

        guard var updated = managedSessions[sessionID] else {
            return TerminalCommandResult(
                exitCode: 130,
                stdout: "",
                stderr: "Session closed during execution.",
                wasCancelled: true,
                currentWorkingDirectory: cwdBefore
            )
        }
        updated.session.isRunningCommand = false

        switch outcomeResult {
        case .success(let stageOutcome):
            if wasInterrupted {
                appendLines([TerminalLine(stream: .system, text: "[interrupted]")], to: &updated.session)
                managedSessions[sessionID] = updated
                return TerminalCommandResult(
                    exitCode: 130,
                    stdout: "",
                    stderr: "Command interrupted",
                    wasCancelled: true,
                    currentWorkingDirectory: updated.session.currentWorkingDirectory
                )
            }

            if let newCWD = stageOutcome.newWorkingDirectory {
                updated.session.currentWorkingDirectory = newCWD
            }

            if stageOutcome.shouldClearScrollback {
                updated.session.lines.removeAll(keepingCapacity: true)
            } else {
                var newLines: [TerminalLine] = []
                if !stageOutcome.stdout.isEmpty {
                    newLines.append(contentsOf: makeOutputLines(from: stageOutcome.stdout, stream: .stdout))
                }
                if !stageOutcome.stderr.isEmpty {
                    newLines.append(contentsOf: makeOutputLines(from: stageOutcome.stderr, stream: .stderr))
                }
                if stageOutcome.wasTruncated {
                    newLines.append(
                        TerminalLine(stream: .system, text: "[output truncated at 2 MiB limit]")
                    )
                }
                appendLines(newLines, to: &updated.session)
            }

            managedSessions[sessionID] = updated
            return TerminalCommandResult(
                exitCode: stageOutcome.exitCode,
                stdout: stageOutcome.stdout,
                stderr: stageOutcome.stderr,
                wasTruncated: stageOutcome.wasTruncated,
                wasCancelled: false,
                currentWorkingDirectory: updated.session.currentWorkingDirectory
            )

        case .failure(let error):
            let isCancellation = (error is CancellationError) || wasInterrupted
            let message = isCancellation ? "Command interrupted" : error.localizedDescription
            let stream: TerminalLineStream = isCancellation ? .system : .stderr
            appendLines([TerminalLine(stream: stream, text: isCancellation ? "[interrupted]" : message)], to: &updated.session)
            managedSessions[sessionID] = updated
            return TerminalCommandResult(
                exitCode: isCancellation ? 130 : 1,
                stdout: "",
                stderr: message,
                wasCancelled: isCancellation,
                currentWorkingDirectory: updated.session.currentWorkingDirectory
            )
        }
    }

    /// Cooperatively interrupts any currently running command in `sessionID`.
    @discardableResult
    public func interrupt(sessionID: String) -> Bool {
        guard let task = activeTasks[sessionID] else {
            return false
        }
        interruptedSessions.insert(sessionID)
        task.cancel()
        return true
    }

    /// Searches a session's bounded scrollback buffer for `query`.
    public func searchScrollback(
        sessionID: String,
        query: String,
        caseSensitive: Bool = false
    ) -> [TerminalSearchMatch] {
        guard !query.isEmpty, let session = managedSessions[sessionID]?.session else {
            return []
        }
        let needle = caseSensitive ? query : query.lowercased()
        var matches: [TerminalSearchMatch] = []

        for (index, line) in session.lines.enumerated() {
            let haystack = caseSensitive ? line.text : line.text.lowercased()
            if haystack.contains(needle) {
                matches.append(
                    TerminalSearchMatch(
                        lineID: line.id,
                        lineIndex: index,
                        text: line.text
                    )
                )
            }
        }
        return matches
    }

    // MARK: - Private Helpers

    private func createSession(
        id: String,
        title: String,
        projectID: String,
        workspaceRoot: URL,
        activeBackend: ExecutionBackend,
        isAgentSession: Bool,
        customEnvironment: [String: String]
    ) throws -> TerminalSession {
        if managedSessions[id] != nil {
            throw RivetEnvironmentError.duplicateTerminalSession(sessionID: id)
        }
        let validatedRoot = try SafePath.validateInsideRoot(workspaceRoot, root: workspaceRoot)
        var sanitizedEnv: [String: String] = [:]
        for (key, value) in customEnvironment where !WorkspaceCommandEngine.isBlockedSecretKey(key) {
            sanitizedEnv[key] = SecretRedactor.redact(value).redacted
        }
        let session = TerminalSession(
            id: id,
            title: title,
            projectID: projectID,
            activeBackend: activeBackend,
            currentWorkingDirectory: "/",
            isAgentSession: isAgentSession
        )
        managedSessions[id] = ManagedSession(
            session: session,
            workspaceRoot: validatedRoot,
            sanitizedCustomEnvironment: sanitizedEnv
        )
        return session
    }

    private func appendLines(_ newLines: [TerminalLine], to session: inout TerminalSession) {
        guard !newLines.isEmpty else { return }
        session.lines.append(contentsOf: newLines)
        let overflow = session.lines.count - TerminalSession.maxScrollbackLines
        if overflow > 0 {
            session.lines.removeFirst(overflow)
        }
    }

    private func makeOutputLines(from text: String, stream: TerminalLineStream) -> [TerminalLine] {
        var split = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("\n"), split.last == "" {
            split.removeLast()
        }
        return split.map { TerminalLine(stream: stream, text: $0) }
    }
}
