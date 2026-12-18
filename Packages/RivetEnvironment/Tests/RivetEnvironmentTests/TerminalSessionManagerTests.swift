import Foundation
import RivetCore
import Testing
@testable import RivetEnvironment

@Suite("Terminal Session Manager Tests")
struct TerminalSessionManagerTests {
    private func makeTempWorkspace() throws -> (container: URL, workspace: URL, outsideSecret: URL) {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetEnv-Term-\(UUID().uuidString)", isDirectory: true)
        let workspace = container.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("src/nested"), withIntermediateDirectories: true)

        let outsideSecret = container.appendingPathComponent("host-secret.txt")
        try Data("DO-NOT-READ-HOST-SECRET".utf8).write(to: outsideSecret)

        let sampleLog = """
        INFO boot complete
        WARN disk pressure rising
        ERROR failed to verify digest
        debug internal trace
        Error retrying download
        """
        try Data((sampleLog + "\n").utf8).write(to: workspace.appendingPathComponent("src/app.log"))
        try Data("hello world\n".utf8).write(to: workspace.appendingPathComponent("src/nested/readme.txt"))
        return (container, workspace, outsideSecret)
    }

    @Test("Interactive user sessions and agent job sessions remain strictly isolated")
    func multiSessionAndRoleIsolation() async throws {
        let (container, workspace, _) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        let manager = TerminalSessionManager()
        let userA = try await manager.createUserSession(
            id: "user-A",
            title: "Shell 1",
            projectID: "proj-1",
            workspaceRoot: workspace
        )
        let userB = try await manager.createUserSession(
            id: "user-B",
            title: "Shell 2",
            projectID: "proj-1",
            workspaceRoot: workspace
        )
        let agent = try await manager.createAgentSession(
            id: "agent-1",
            title: "Agent Job",
            projectID: "proj-1",
            workspaceRoot: workspace,
            activeBackend: .disposableARM64Linux
        )

        #expect(await manager.userSessions().map(\.id) == ["user-A", "user-B"])
        #expect(await manager.agentSessions().map(\.id) == ["agent-1"])

        // Agent cannot execute inside a user's interactive session
        await #expect(throws: RivetEnvironmentError.self) {
            _ = try await manager.execute(command: "pwd", inSession: userA.id, asAgent: true)
        }
        // Interactive user cannot execute directly inside an agent job session
        await #expect(throws: RivetEnvironmentError.self) {
            _ = try await manager.execute(command: "pwd", inSession: agent.id, asAgent: false)
        }

        // Independent persistent CWDs across sessions
        let cdA = try await manager.execute(command: "cd src/nested", inSession: userA.id, asAgent: false)
        #expect(cdA.exitCode == 0)
        #expect(cdA.currentWorkingDirectory == "/src/nested")

        let pwdA = try await manager.execute(command: "pwd", inSession: userA.id, asAgent: false)
        let pwdB = try await manager.execute(command: "pwd", inSession: userB.id, asAgent: false)
        let pwdAgent = try await manager.execute(command: "pwd", inSession: agent.id, asAgent: true)
        #expect(pwdA.stdout == "/src/nested\n")
        #expect(pwdB.stdout == "/\n")
        #expect(pwdAgent.stdout == "/\n")
    }

    @Test("Pipelines, grep flags, head/tail/wc/find/sha256/stat, and workspace redirection work end-to-end")
    func pipelinesAndRedirection() async throws {
        let (container, workspace, _) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "pipe-session",
            title: "Pipes",
            projectID: "proj-1",
            workspaceRoot: workspace
        )

        // Pipeline with grep -in and head -n 1
        let pipeRes = try await manager.execute(
            command: "cat src/app.log | grep -in error | head -n 1",
            inSession: session.id
        )
        #expect(pipeRes.exitCode == 0)
        #expect(pipeRes.stdout == "3:ERROR failed to verify digest\n")

        // grep -v -c count
        let countRes = try await manager.execute(
            command: "cat src/app.log | grep -vc debug",
            inSession: session.id
        )
        #expect(countRes.exitCode == 0)
        #expect(countRes.stdout == "4\n")

        // tail + wc -l
        let tailWC = try await manager.execute(
            command: "tail -n 2 src/app.log | wc -l",
            inSession: session.id
        )
        #expect(tailWC.exitCode == 0)
        #expect(tailWC.stdout == "2\n")

        // Overwrite (>) and append (>>) inside workspace
        let write1 = try await manager.execute(command: "echo alpha > reports/out.txt", inSession: session.id)
        #expect(write1.exitCode == 0)
        let write2 = try await manager.execute(command: "echo beta >> reports/out.txt", inSession: session.id)
        #expect(write2.exitCode == 0)
        let readOut = try await manager.execute(command: "cat reports/out.txt", inSession: session.id)
        #expect(readOut.stdout == "alpha\nbeta\n")

        // sha256 matches StreamingHasher
        let hashRes = try await manager.execute(command: "sha256 reports/out.txt", inSession: session.id)
        let expectedHash = StreamingHasher.sha256Hex(of: Data("alpha\nbeta\n".utf8))
        #expect(hashRes.stdout.hasPrefix(expectedHash))

        // find and stat
        let findRes = try await manager.execute(command: "find /src -name *.txt -type f", inSession: session.id)
        #expect(findRes.stdout.contains("/src/nested/readme.txt"))
        let statRes = try await manager.execute(command: "stat src/nested/readme.txt", inSession: session.id)
        #expect(statRes.stdout.contains("regular file"))
    }

    @Test("Path traversal, escaping symlinks, and escaping redirection are strictly rejected")
    func traversalAndSymlinkRejection() async throws {
        let (container, workspace, outsideSecret) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("escape_link"),
            withDestinationURL: outsideSecret
        )

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "sec-session",
            title: "Security",
            projectID: "proj-sec",
            workspaceRoot: workspace
        )

        // Direct traversal via cat
        let catTraversal = try await manager.execute(command: "cat ../../etc/passwd", inSession: session.id)
        #expect(catTraversal.exitCode != 0)
        #expect(catTraversal.stdout.isEmpty)

        // Traversal via cd
        let cdTraversal = try await manager.execute(command: "cd ../../etc", inSession: session.id)
        #expect(cdTraversal.exitCode != 0)
        #expect(cdTraversal.currentWorkingDirectory == "/")

        // Escaping symlink via cat
        let symlinkRead = try await manager.execute(command: "cat escape_link", inSession: session.id)
        #expect(symlinkRead.exitCode != 0)
        #expect(!symlinkRead.stdout.contains("DO-NOT-READ-HOST-SECRET"))

        // Escaping redirection via >
        let escapeWrite = try await manager.execute(command: "echo pwn > ../../escaped.txt", inSession: session.id)
        #expect(escapeWrite.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: container.deletingLastPathComponent().appendingPathComponent("escaped.txt").path))
    }

    @Test("Environment output is strictly sanitized with zero host secrets")
    func envSecretIsolation() async throws {
        let (container, workspace, _) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "env-session",
            title: "Env",
            projectID: "proj-env",
            workspaceRoot: workspace,
            customEnvironment: [
                "SAFE_FLAG": "enabled",
                "OPENAI_API_KEY": "sk-proj-1234567890abcdefghijklmnop",
                "AWS_SECRET_ACCESS_KEY": "AKIAIOSFODNN7EXAMPLE",
                "NOTE": "token sk-ant-api03-secretvalue1234567890"
            ]
        )

        let envRes = try await manager.execute(command: "env", inSession: session.id)
        #expect(envRes.exitCode == 0)
        #expect(envRes.stdout.contains("PWD=/"))
        #expect(envRes.stdout.contains("RIVET_PROJECT_ID=proj-env"))
        #expect(envRes.stdout.contains("SAFE_FLAG=enabled"))
        #expect(!envRes.stdout.contains("OPENAI_API_KEY"))
        #expect(!envRes.stdout.contains("AWS_SECRET_ACCESS_KEY"))
        #expect(!envRes.stdout.contains("sk-proj-1234567890"))
        #expect(!envRes.stdout.contains("sk-ant-api03-secretvalue"))
        #expect(envRes.stdout.contains("[REDACTED:ANTHROPIC_KEY]"))
    }

    @Test("Bounded scrollback evicts oldest lines at 2,000 cap and supports search & clear")
    func boundedScrollbackAndSearch() async throws {
        let (container, workspace, _) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        // Create a 2,200-line file inside the workspace with fixed-width IDs
        let bigLines = (1...2_200).map { index in
            let padded = String(10_000 + index).dropFirst()
            return "log-entry-\(padded)"
        }.joined(separator: "\n") + "\n"
        try Data(bigLines.utf8).write(to: workspace.appendingPathComponent("big.log"))

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "scroll-session",
            title: "Scroll",
            projectID: "proj-scroll",
            workspaceRoot: workspace
        )

        let catRes = try await manager.execute(command: "cat big.log", inSession: session.id)
        #expect(catRes.exitCode == 0)

        let snapshot = try #require(await manager.session(id: session.id))
        #expect(snapshot.lines.count == TerminalSession.maxScrollbackLines)
        // Oldest entries (input line + 0001..0200) must be evicted; 0201..2200 must remain.
        #expect(snapshot.lines.first?.text == "log-entry-0201")
        #expect(snapshot.lines.last?.text == "log-entry-2200")

        let evictedMatches = await manager.searchScrollback(sessionID: session.id, query: "log-entry-0001")
        #expect(evictedMatches.isEmpty)

        let retainedMatches = await manager.searchScrollback(sessionID: session.id, query: "log-entry-2199")
        #expect(retainedMatches.count == 1)
        #expect(retainedMatches.first?.text == "log-entry-2199")

        // clear wipes scrollback cleanly
        _ = try await manager.execute(command: "clear", inSession: session.id)
        #expect((await manager.session(id: session.id))?.lines.isEmpty == true)
    }

    @Test("2 MiB output cap truncates oversized file reads safely and interrupt cancels active command")
    func outputCapAndInterrupt() async throws {
        let (container, workspace, _) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        // Write a 2.5 MiB file to verify 2 MiB output cap prevents Jetsam OOM
        let oversized = Data(repeating: 0x41, count: (2 * 1_048_576) + 524_288)
        try oversized.write(to: workspace.appendingPathComponent("huge.txt"))

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "cap-session",
            title: "Cap",
            projectID: "proj-cap",
            workspaceRoot: workspace
        )

        let capRes = try await manager.execute(command: "cat huge.txt", inSession: session.id)
        #expect(capRes.exitCode == 0)
        #expect(capRes.wasTruncated == true)
        #expect(capRes.stdout.utf8.count == TerminalSession.maxSingleCommandOutputBytes)

        // Cooperative interruption of a running command
        let runningTask = Task {
            try await manager.execute(
                command: "pwd",
                inSession: session.id,
                beforeExecuteHook: {
                    try await Task.sleep(for: .seconds(5))
                }
            )
        }

        // Wait briefly for the task to register in manager, then interrupt
        var interrupted = false
        for _ in 0..<40 {
            if await manager.interrupt(sessionID: session.id) {
                interrupted = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(interrupted == true)

        let interruptedResult = try await runningTask.value
        #expect(interruptedResult.wasCancelled == true)
        #expect(interruptedResult.exitCode == 130)
        #expect((await manager.session(id: session.id))?.isRunningCommand == false)
    }
}
