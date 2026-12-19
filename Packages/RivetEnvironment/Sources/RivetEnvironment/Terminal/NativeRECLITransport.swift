import Foundation
import RivetCore

/// Interactive VT100/ANSI line-discipline transport backed by Rivet's pure-Swift
/// Native iOS RE & POSIX CLI (`WorkspaceCommandEngine`), 100% offline and workspace-sandboxed.
public actor NativeRECLITransport: TerminalBackendTransport {
    public let workspaceRoot: URL
    public let projectID: String

    private let sanitizedCustomEnvironment: [String: String]
    private var cwd: String = "/"
    private var history: [String] = []
    private var historyCursor: Int?
    private var savedDraftBeforeHistory: String = ""

    private var lineBuffer: [Character] = []
    private var cursorIndex: Int = 0
    private var escapeBuffer: [UInt8] = []
    private var pendingUTF8: [UInt8] = []

    private var columns: UInt16 = 80
    private var rows: UInt16 = 24
    private var isStarted = false
    private var isClosed = false
    private var continuation: AsyncStream<Data>.Continuation?
    private var runningCommandTask: Task<Void, Never>?

    public init(
        workspaceRoot: URL,
        projectID: String,
        customEnvironment: [String: String] = [:]
    ) {
        self.workspaceRoot = workspaceRoot
        self.projectID = projectID
        var clean: [String: String] = [:]
        for (key, value) in customEnvironment where !WorkspaceCommandEngine.isBlockedSecretKey(key) {
            clean[key] = SecretRedactor.redact(value).redacted
        }
        self.sanitizedCustomEnvironment = clean
    }

    nonisolated public var method: TerminalExecutionMethod {
        .nativeRECLI
    }

    nonisolated public var capabilities: TerminalBackendCapabilities {
        [.interactivePTY, .ansiColor, .tabCompletion, .liveStreaming]
    }

    public var statusDescription: String {
        if isClosed { return "Closed" }
        if runningCommandTask != nil { return "Running built-in Swift command (\(cwd))" }
        return isStarted ? "Ready — Native iOS RE CLI (\(cwd))" : "Idle"
    }

    public func currentWorkingDirectory() -> String { cwd }
    public func commandHistory() -> [String] { history }
    public func currentLineBuffer() -> String { String(lineBuffer) }

    // MARK: - TerminalBackendTransport

    public func start(columns: UInt16, rows: UInt16) async throws -> AsyncStream<Data> {
        self.columns = max(20, columns)
        self.rows = max(5, rows)
        self.isClosed = false
        self.isStarted = true

        _ = try SafePath.validateInsideRoot(workspaceRoot, root: workspaceRoot)

        let (stream, captured) = AsyncStream<Data>.makeStream(
            bufferingPolicy: .bufferingNewest(512)
        )
        self.continuation = captured

        emitBanner()
        emitPrompt()
        return stream
    }

    public func sendInput(_ data: Data) async throws {
        guard isStarted, !isClosed else { return }
        let bytes = Array(data)
        var idx = 0
        while idx < bytes.count {
            let byte = bytes[idx]
            idx += 1

            // Handle in-progress ANSI CSI escape sequences (e.g., \x1B[A / \x1B[3~)
            if !escapeBuffer.isEmpty {
                handleEscapeByte(byte)
                continue
            }

            if byte == 0x1B { // ESC
                flushPendingUTF8()
                escapeBuffer = [0x1B]
                continue
            }

            // While a command is running, only Ctrl+C interrupts it.
            if runningCommandTask != nil {
                if byte == 0x03 {
                    await cancelRunningCommand()
                }
                continue
            }

            switch byte {
            case 0x0D, 0x0A: // CR / LF
                flushPendingUTF8()
                if byte == 0x0D, idx < bytes.count, bytes[idx] == 0x0A { idx += 1 }
                await commitLine()
            case 0x7F, 0x08: flushPendingUTF8(); handleBackspace()
            case 0x09: flushPendingUTF8(); handleTabCompletion()
            case 0x03: flushPendingUTF8(); handleCtrlC()
            case 0x0C: flushPendingUTF8(); handleClearScreen()
            case 0x01: flushPendingUTF8(); moveCursorTo(0)
            case 0x05: flushPendingUTF8(); moveCursorTo(lineBuffer.count)
            case 0x15: // Ctrl+U (kill to start)
                flushPendingUTF8()
                if cursorIndex > 0 {
                    lineBuffer.removeSubrange(0..<cursorIndex)
                    cursorIndex = 0
                    redrawCurrentLine()
                }
            case 0x0B: // Ctrl+K (kill to end)
                flushPendingUTF8()
                if cursorIndex < lineBuffer.count {
                    lineBuffer.removeSubrange(cursorIndex..<lineBuffer.count)
                    redrawCurrentLine()
                }
            case 0x04: // Ctrl+D (EOF on empty line)
                flushPendingUTF8()
                if lineBuffer.isEmpty {
                    emit("\r\n\u{1B}[33m[EOF — Native iOS RE CLI session remains active; switch backends from the menu]\u{1B}[0m\r\n")
                    emitPrompt()
                } else if cursorIndex < lineBuffer.count {
                    lineBuffer.remove(at: cursorIndex)
                    redrawCurrentLine()
                }
            default:
                if byte >= 0x20 {
                    pendingUTF8.append(byte)
                    if let decoded = String(bytes: pendingUTF8, encoding: .utf8) {
                        pendingUTF8.removeAll(keepingCapacity: true)
                        for ch in decoded { insertCharacter(ch) }
                    } else if pendingUTF8.count >= 4 {
                        pendingUTF8.removeAll(keepingCapacity: true)
                    }
                }
            }
        }
        flushPendingUTF8()
    }

    public func resize(columns: UInt16, rows: UInt16) async throws {
        self.columns = max(20, columns)
        self.rows = max(5, rows)
    }

    public func sendSignal(_ signal: TerminalSignal) async throws {
        guard isStarted, !isClosed else { return }
        switch signal {
        case .sigint:
            if runningCommandTask != nil {
                await cancelRunningCommand()
            } else {
                handleCtrlC()
            }
        case .eof:
            try await sendInput(Data([0x04]))
        case .sigterm:
            await close()
        case .clearScreen:
            handleClearScreen()
        }
    }

    public func close() async {
        isClosed = true
        runningCommandTask?.cancel()
        runningCommandTask = nil
        continuation?.finish()
        continuation = nil
    }

    // MARK: - Command Execution

    private func commitLine() async {
        let commandLine = String(lineBuffer)
        lineBuffer.removeAll(keepingCapacity: true)
        cursorIndex = 0
        historyCursor = nil
        savedDraftBeforeHistory = ""
        emit("\r\n")

        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            emitPrompt()
            return
        }

        history.append(trimmed)
        if history.count > TerminalSession.maxCommandHistoryCount {
            history.removeFirst(history.count - TerminalSession.maxCommandHistoryCount)
        }

        let context = WorkspaceCommandContext(
            workspaceRoot: workspaceRoot,
            currentWorkingDirectory: cwd,
            projectID: projectID,
            activeBackend: .nativeIOSWorkspace,
            sanitizedCustomEnvironment: sanitizedCustomEnvironment,
            commandHistory: history
        )

        let task = Task<Void, Never> {
            do {
                let outcome = try await WorkspaceCommandEngine.execute(
                    commandLine: trimmed,
                    context: context
                )
                await self.finishCommand(outcome: outcome)
            } catch is CancellationError {
                await self.finishCancelled()
            } catch {
                await self.finishError(message: error.localizedDescription)
            }
        }
        runningCommandTask = task
        await task.value
    }

    private func finishCommand(outcome: WorkspaceStageOutcome) {
        runningCommandTask = nil
        if let nextCWD = outcome.newWorkingDirectory {
            cwd = nextCWD
        }
        if outcome.shouldClearScrollback {
            emit("\u{1B}[2J\u{1B}[H")
        } else {
            if !outcome.stdout.isEmpty {
                emit(NativeRECLICompletion.normalizeCRLF(outcome.stdout))
            }
            if !outcome.stderr.isEmpty {
                emit("\u{1B}[31m\(NativeRECLICompletion.normalizeCRLF(outcome.stderr))\u{1B}[0m")
                if !outcome.stderr.hasSuffix("\n") {
                    emit("\r\n")
                }
            }
            if outcome.wasTruncated {
                emit("\u{1B}[33m[output truncated at 2 MiB limit]\u{1B}[0m\r\n")
            }
        }
        emitPrompt()
    }

    private func finishCancelled() {
        runningCommandTask = nil
        emit("\r\n\u{1B}[33m^C [interrupted]\u{1B}[0m\r\n")
        emitPrompt()
    }

    private func finishError(message: String) {
        runningCommandTask = nil
        emit("\u{1B}[31m\(NativeRECLICompletion.normalizeCRLF(message))\u{1B}[0m\r\n")
        emitPrompt()
    }

    private func cancelRunningCommand() async {
        runningCommandTask?.cancel()
    }

    // MARK: - VT100 Line Discipline & Escape Handling

    private func handleEscapeByte(_ byte: UInt8) {
        escapeBuffer.append(byte)
        if escapeBuffer.count == 2 {
            if byte != 0x5B && byte != 0x4F { // Not '[' (CSI) or 'O' (SS3)
                escapeBuffer.removeAll(keepingCapacity: true)
            }
            return
        }

        // CSI terminator is in 0x40...0x7E
        if byte >= 0x40 && byte <= 0x7E {
            let seq = String(decoding: escapeBuffer, as: UTF8.self)
            escapeBuffer.removeAll(keepingCapacity: true)
            dispatchEscapeSequence(seq)
        } else if escapeBuffer.count > 12 {
            escapeBuffer.removeAll(keepingCapacity: true)
        }
    }

    private func dispatchEscapeSequence(_ seq: String) {
        switch NativeRECLICompletion.decodeEscapeSequence(seq) {
        case .historyUp: navigateHistory(delta: -1)
        case .historyDown: navigateHistory(delta: 1)
        case .cursorRight: if cursorIndex < lineBuffer.count { moveCursorTo(cursorIndex + 1) }
        case .cursorLeft: if cursorIndex > 0 { moveCursorTo(cursorIndex - 1) }
        case .home: moveCursorTo(0)
        case .end: moveCursorTo(lineBuffer.count)
        case .forwardDelete:
            if cursorIndex < lineBuffer.count {
                lineBuffer.remove(at: cursorIndex)
                redrawCurrentLine()
            }
        case .ignored: break
        }
    }

    private func navigateHistory(delta: Int) {
        guard !history.isEmpty else { return }
        if delta < 0 {
            if let current = historyCursor {
                if current > 0 {
                    historyCursor = current - 1
                    replaceLineBuffer(with: history[current - 1])
                }
            } else {
                savedDraftBeforeHistory = String(lineBuffer)
                let lastIdx = history.count - 1
                historyCursor = lastIdx
                replaceLineBuffer(with: history[lastIdx])
            }
        } else if let current = historyCursor {
            if current + 1 < history.count {
                historyCursor = current + 1
                replaceLineBuffer(with: history[current + 1])
            } else {
                historyCursor = nil
                replaceLineBuffer(with: savedDraftBeforeHistory)
            }
        }
    }

    private func insertCharacter(_ ch: Character) {
        if cursorIndex == lineBuffer.count {
            lineBuffer.append(ch)
            cursorIndex += 1
            emit(String(ch))
        } else {
            lineBuffer.insert(ch, at: cursorIndex)
            cursorIndex += 1
            redrawCurrentLine()
        }
    }

    private func handleBackspace() {
        guard cursorIndex > 0 else { return }
        cursorIndex -= 1
        lineBuffer.remove(at: cursorIndex)
        if cursorIndex == lineBuffer.count {
            emit("\u{08} \u{08}")
        } else {
            redrawCurrentLine()
        }
    }

    private func handleCtrlC() {
        lineBuffer.removeAll(keepingCapacity: true)
        cursorIndex = 0
        historyCursor = nil
        emit("^C\r\n")
        emitPrompt()
    }

    private func handleClearScreen() {
        emit("\u{1B}[2J\u{1B}[H")
        redrawCurrentLine()
    }

    private func replaceLineBuffer(with text: String) {
        lineBuffer = Array(text)
        cursorIndex = lineBuffer.count
        redrawCurrentLine()
    }

    private func moveCursorTo(_ target: Int) {
        let clamped = max(0, min(target, lineBuffer.count))
        let delta = clamped - cursorIndex
        cursorIndex = clamped
        if delta > 0 {
            emit("\u{1B}[\(delta)C")
        } else if delta < 0 {
            emit("\u{1B}[\(-delta)D")
        }
    }

    private func redrawCurrentLine() {
        emit("\r\u{1B}[2K")
        emitPrompt()
        let content = String(lineBuffer)
        if !content.isEmpty {
            emit(content)
        }
        let trailing = lineBuffer.count - cursorIndex
        if trailing > 0 {
            emit("\u{1B}[\(trailing)D")
        }
    }

    // MARK: - Tab Completion (Commands & Workspace Paths)

    private func handleTabCompletion() {
        switch NativeRECLICompletion.complete(
            lineBuffer: lineBuffer,
            cursorIndex: cursorIndex,
            workspaceRoot: workspaceRoot,
            cwd: cwd,
            projectID: projectID
        ) {
        case .none:
            emit("\u{07}") // BEL
        case .updatedLine(let updatedBuffer, let updatedCursor):
            lineBuffer = updatedBuffer
            cursorIndex = updatedCursor
            redrawCurrentLine()
        case .listCandidates(let candidates):
            emit("\r\n" + candidates.joined(separator: "  ") + "\r\n")
            redrawCurrentLine()
        }
    }

    // MARK: - Output Helpers

    private func emitBanner() {
        emit(NativeRECLICompletion.welcomeBanner(workspaceName: workspaceRoot.lastPathComponent))
    }

    private func emitPrompt() {
        emit("\u{1B}[1;36mrivet\u{1B}[0m:\u{1B}[34m\(cwd)\u{1B}[0m$ ")
    }

    private func emit(_ text: String) {
        guard !text.isEmpty else { return }
        continuation?.yield(Data(text.utf8))
    }

    private func flushPendingUTF8() {
        guard !pendingUTF8.isEmpty else { return }
        let decoded = String(decoding: pendingUTF8, as: UTF8.self)
        pendingUTF8.removeAll(keepingCapacity: true)
        for ch in decoded { insertCharacter(ch) }
    }
}
