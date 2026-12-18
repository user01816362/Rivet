import Foundation
import RivetCore
import Testing
@testable import RivetEnvironment

@Suite("Wave 2B RivetEnvironment Security & Atomicity Tests")
struct Wave2BEnvironmentTests {
    private struct SimulatedENOSPCError: Error {}

    private func makeTempContainer(prefix: String = "rivet-w2b-env") throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Terminal redirection unconditionally blocks writes and appends into immutable Originals/")
    func terminalRedirectionBlocksImmutableOriginals() async throws {
        let container = try makeTempContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let workspace = container.appendingPathComponent("workspace", isDirectory: true)
        let originalsDir = workspace.appendingPathComponent("Originals", isDirectory: true)
        let sourceDir = workspace.appendingPathComponent("Source", isDirectory: true)
        try FileManager.default.createDirectory(at: originalsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let existingOriginal = originalsDir.appendingPathComponent("Atlas.ipa")
        try Data("IMMUTABLE-ORIGINAL".utf8).write(to: existingOriginal)

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "orig-guard",
            title: "Guard",
            projectID: "proj-orig",
            workspaceRoot: workspace
        )

        // Direct overwrite into Originals/foo
        let blockedCreate = try await manager.execute(command: "echo x > Originals/foo", inSession: session.id)
        #expect(blockedCreate.exitCode != 0)
        #expect(blockedCreate.stderr.contains("Cannot redirect output into immutable Originals/."))
        #expect(!FileManager.default.fileExists(atPath: originalsDir.appendingPathComponent("foo").path))

        // Append into existing Originals/Atlas.ipa
        let blockedAppend = try await manager.execute(command: "echo tamper >> Originals/Atlas.ipa", inSession: session.id)
        #expect(blockedAppend.exitCode != 0)
        #expect(try String(contentsOf: existingOriginal, encoding: .utf8) == "IMMUTABLE-ORIGINAL")

        // Traversal via Source/../Originals/bar
        let blockedDotDot = try await manager.execute(command: "echo x > Source/../Originals/bar", inSession: session.id)
        #expect(blockedDotDot.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: originalsDir.appendingPathComponent("bar").path))

        // Relative write after `cd Originals`
        _ = try await manager.execute(command: "cd Originals", inSession: session.id)
        let blockedInCWD = try await manager.execute(command: "echo x > baz", inSession: session.id)
        #expect(blockedInCWD.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: originalsDir.appendingPathComponent("baz").path))

        // Intra-workspace symlink pointing into Originals/
        try FileManager.default.createSymbolicLink(
            at: sourceDir.appendingPathComponent("sneaky_link"),
            withDestinationURL: existingOriginal
        )
        _ = try await manager.execute(command: "cd /", inSession: session.id)
        let blockedSymlink = try await manager.execute(command: "echo x > Source/sneaky_link", inSession: session.id)
        #expect(blockedSymlink.exitCode != 0)
        #expect(try String(contentsOf: existingOriginal, encoding: .utf8) == "IMMUTABLE-ORIGINAL")
    }

    @Test("Concurrent TerminalSessionManager.execute rejects reentrant race and caps command history at 500")
    func concurrentExecuteGuardAndHistoryCap() async throws {
        let container = try makeTempContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let workspace = container.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "race-session",
            title: "Race",
            projectID: "proj-race",
            workspaceRoot: workspace
        )

        // Launch a long-running command in session
        let firstTask = Task {
            try await manager.execute(
                command: "echo first",
                inSession: session.id,
                beforeExecuteHook: {
                    try await Task.sleep(for: .milliseconds(250))
                }
            )
        }

        // Wait until first command marks session running
        var observedRunning = false
        for _ in 0..<40 {
            if (await manager.session(id: session.id))?.isRunningCommand == true {
                observedRunning = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(observedRunning == true)

        // Concurrent execute on same session must fail cleanly with sessionBusy without clearing running flag
        await #expect(throws: TerminalExecutionError.sessionBusy(sessionID: session.id)) {
            _ = try await manager.execute(command: "echo second", inSession: session.id)
        }
        #expect((await manager.session(id: session.id))?.isRunningCommand == true)

        let firstOutcome = try await firstTask.value
        #expect(firstOutcome.exitCode == 0)
        #expect(firstOutcome.stdout == "first\n")
        #expect((await manager.session(id: session.id))?.isRunningCommand == false)

        // Verify commandHistory cap at 500 entries
        let historySession = try await manager.createUserSession(
            id: "hist-session",
            title: "History",
            projectID: "proj-hist",
            workspaceRoot: workspace
        )
        for i in 1...515 {
            _ = try await manager.execute(command: "echo cmd-\(i)", inSession: historySession.id)
        }
        let finalSession = try #require(await manager.session(id: historySession.id))
        #expect(finalSession.commandHistory.count == TerminalSession.maxCommandHistoryCount)
        #expect(finalSession.commandHistory.first == "echo cmd-16")
        #expect(finalSession.commandHistory.last == "echo cmd-515")
    }

    @Test("installCachedBaseImage verifies directory SHA-256 atomically and leaves zero corrupt entries on mismatch")
    func atomicDirectoryBaseImageInstall() async throws {
        let root = try makeTempContainer()
        defer { try? FileManager.default.removeItem(at: root) }

        let layout = EnvironmentStorageLayout.under(containerRoot: root)
        try layout.ensureDirectoriesExist()
        let coordinator = try CleanupTransactionCoordinator(layout: layout)

        let imageDir = root.appendingPathComponent("alpine-rootfs", isDirectory: true)
        try FileManager.default.createDirectory(at: imageDir.appendingPathComponent("etc"), withIntermediateDirectories: true)
        try Data("3.21.0\n".utf8).write(to: imageDir.appendingPathComponent("etc/alpine-release"))

        let trueDigest = try StreamingHasher.sha256Hex(ofDirectoryAt: imageDir)
        let wrongDigest = String(repeating: "f", count: 64)

        // Mismatched directory digest MUST fail and leave cachedBases clean
        await #expect(throws: RivetEnvironmentError.self) {
            _ = try await coordinator.installCachedBaseImage(digest: wrongDigest, from: imageDir)
        }
        let wrongPath = layout.cachedBasesDirectoryURL.appendingPathComponent(wrongDigest)
        #expect(!FileManager.default.fileExists(atPath: wrongPath.path))

        // Valid directory digest succeeds atomically with zero staging leftovers
        let installed = try await coordinator.installCachedBaseImage(digest: trueDigest, from: imageDir)
        #expect(installed.lastPathComponent == trueDigest)
        #expect(try StreamingHasher.sha256Hex(ofDirectoryAt: installed) == trueDigest)

        let cachedEntries = try FileManager.default.contentsOfDirectory(atPath: layout.cachedBasesDirectoryURL.path)
        #expect(!cachedEntries.contains(where: { $0.hasPrefix(".staging-") }))
    }

    @Test("pinOfflineEnvironment preserves existing pinned working directory on copy failure (ENOSPC)")
    func pinOfflinePreservesExistingPinOnCopyFailure() throws {
        let root = try makeTempContainer()
        defer { try? FileManager.default.removeItem(at: root) }

        let layout = EnvironmentStorageLayout.under(containerRoot: root)
        try layout.ensureDirectoriesExist()

        let lease = EnvironmentLeaseRecord(
            id: "pin-lease-1",
            taskID: "pin-task",
            projectID: "proj-pin",
            backend: .disposableARM64Linux,
            workingDirectoryName: "env-pin-atomic",
            retentionPolicy: .keepOffline,
            state: .ready,
            isPinnedOffline: true
        )

        let workingSrc = layout.workingRoot.appendingPathComponent(lease.workingDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: workingSrc, withIntermediateDirectories: true)
        try Data("v1-durable-offline-state".utf8).write(to: workingSrc.appendingPathComponent("state.bin"))

        // Initial pin succeeds
        let pinRoot = try CleanupFileOperations.pinOfflineEnvironment(lease: lease, layout: layout)
        let pinnedMarker = pinRoot.appendingPathComponent("working/state.bin")
        #expect(try String(contentsOf: pinnedMarker, encoding: .utf8) == "v1-durable-offline-state")

        // Update source and simulate ENOSPC during re-pin
        try Data("v2-partial".utf8).write(to: workingSrc.appendingPathComponent("state.bin"))
        #expect(throws: SimulatedENOSPCError.self) {
            _ = try CleanupFileOperations.pinOfflineEnvironment(
                lease: lease,
                layout: layout,
                copyOperation: { _, dst in
                    try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
                    throw SimulatedENOSPCError()
                }
            )
        }

        // Existing pinned copy must remain 100% intact with zero staging leftovers!
        #expect(try String(contentsOf: pinnedMarker, encoding: .utf8) == "v1-durable-offline-state")
        let pinEntries = try FileManager.default.contentsOfDirectory(atPath: pinRoot.path)
        #expect(!pinEntries.contains(where: { $0.hasPrefix("working.staging-") }))
    }

    @Test("Curated Portable Binary & Script Analysis tooling preset pins Alpine 3.21 and packages honestly")
    func curatedREToolingPresetValidation() {
        let preset = LinuxImageCatalog.portableBinaryAndScriptAnalysisPreset
        #expect(preset.distributionID == "alpine-3.21-minimal-arm64")
        #expect(preset.supportsNativeAppleBuilds == false)
        #expect(preset.scopeBoundaryNote.lowercased().contains("portable linux"))
        #expect(preset.pinnedPackages["python3"] != nil)
        #expect(preset.pinnedPackages["binutils"] != nil)
        #expect(preset.pinnedPackages["llvm-objdump"] != nil)
        #expect(preset.pinnedPackages["file"] != nil)
        #expect(preset.pinnedPackages["jq"] != nil)

        let blockers = LinuxImageCatalog.validatePinnedPackages(
            requestedPackages: Array(preset.pinnedPackages.keys),
            pinnedVersions: preset.pinnedPackages,
            availableVersions: nil,
            requireExplicitPins: true
        )
        #expect(blockers.isEmpty)

        let recipe = preset.makeEnvironmentRecipe(projectID: "atlas")
        #expect(recipe.backend == .disposableARM64Linux)
        #expect(recipe.distributionID == preset.distributionID)
        #expect(recipe.imageDigest == LinuxImageCatalog.curatedImages.first?.expectedSHA256)
    }
}
