import Foundation
import RivetCore
import RivetWorkbench
import Testing

@Suite("CheckpointStore")
struct CheckpointStoreTests {
    private func makeTempDirectory(prefix: String = "rivet-cp-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url, options: [.atomic])
    }

    @Test("Creates checkpoint with deterministic tree SHA-256 and restores byte-identically")
    func createAndByteIdenticalRestore() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let checkpointsDir = tempRoot.appendingPathComponent("Checkpoints", isDirectory: true)
        let workspaceDir = tempRoot.appendingPathComponent("Source", isDirectory: true)
        try writeText("let version = \"1.0.0\"\n", to: workspaceDir.appendingPathComponent("Sources/App.swift"))
        try writeText("# Atlas\n", to: workspaceDir.appendingPathComponent("README.md"))

        let store = CheckpointStore(checkpointsRootURL: checkpointsDir, maxCheckpointsPerProject: 10)
        let originalHash = try StreamingHasher.sha256Hex(ofDirectoryAt: workspaceDir)

        let baseline = try store.createCheckpoint(
            projectID: "atlas",
            sourceDir: workspaceDir,
            label: "Baseline v1"
        )

        #expect(baseline.projectID == "atlas")
        #expect(baseline.label == "Baseline v1")
        #expect(baseline.treeSHA256 == originalHash)
        #expect(baseline.fileCount == 2)
        #expect(baseline.logicalBytes > 0)
        #expect(baseline.cloneOutcome == .clonedAPFS || baseline.cloneOutcome == .copiedFallback)

        // Mutate workspace: modify one file, delete one file, add an extra file.
        try writeText("let version = \"2.0.0-broken\"\n", to: workspaceDir.appendingPathComponent("Sources/App.swift"))
        try FileManager.default.removeItem(at: workspaceDir.appendingPathComponent("README.md"))
        try writeText("temporary scratch\n", to: workspaceDir.appendingPathComponent("Scratch.txt"))

        let mutatedHash = try StreamingHasher.sha256Hex(ofDirectoryAt: workspaceDir)
        #expect(mutatedHash != originalHash)

        let receipt = try store.restoreCheckpoint(baseline, to: workspaceDir)
        #expect(receipt.checkpointID == baseline.id)
        #expect(receipt.expectedTreeSHA256 == originalHash)
        #expect(receipt.restoredTreeSHA256 == originalHash)
        #expect(receipt.isByteIdentical)
        #expect(receipt.safetyBackupCheckpointID != nil)

        // Verify workspace contents match original exactly and extra scratch file is gone.
        let restoredText = try String(contentsOf: workspaceDir.appendingPathComponent("Sources/App.swift"), encoding: .utf8)
        #expect(restoredText == "let version = \"1.0.0\"\n")
        #expect(FileManager.default.fileExists(atPath: workspaceDir.appendingPathComponent("README.md").path))
        #expect(!FileManager.default.fileExists(atPath: workspaceDir.appendingPathComponent("Scratch.txt").path))

        // Verify the automatic "Before Restore" safety backup preserved the mutated state.
        let listed = store.listCheckpoints(projectID: "atlas")
        let safetyBackup = try #require(listed.first { $0.id == receipt.safetyBackupCheckpointID })
        #expect(safetyBackup.label == "Before Restore")
        #expect(safetyBackup.treeSHA256 == mutatedHash)
    }

    @Test("Retention pruning evicts oldest checkpoints while never evicting protected snapshot")
    func pruningPreservesProtectedSnapshot() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let checkpointsDir = tempRoot.appendingPathComponent("Checkpoints", isDirectory: true)
        let workspaceDir = tempRoot.appendingPathComponent("Source", isDirectory: true)
        let fileURL = workspaceDir.appendingPathComponent("Main.swift")

        let store = CheckpointStore(checkpointsRootURL: checkpointsDir, maxCheckpointsPerProject: 2)

        try writeText("state 1\n", to: fileURL)
        let cp1 = try store.createCheckpoint(projectID: "proj1", sourceDir: workspaceDir, label: "First")

        try writeText("state 2\n", to: fileURL)
        let cp2 = try store.createCheckpoint(
            projectID: "proj1",
            sourceDir: workspaceDir,
            label: "Second",
            protectedSnapshotName: cp1.snapshotFolderName
        )

        try writeText("state 3\n", to: fileURL)
        let cp3 = try store.createCheckpoint(
            projectID: "proj1",
            sourceDir: workspaceDir,
            label: "Third",
            protectedSnapshotName: cp1.snapshotFolderName
        )

        let listed = store.listCheckpoints(projectID: "proj1")
        #expect(listed.count == 2)
        let listedNames = Set(listed.map(\.snapshotFolderName))
        #expect(listedNames.contains(cp1.snapshotFolderName))
        #expect(listedNames.contains(cp3.snapshotFolderName))
        #expect(!listedNames.contains(cp2.snapshotFolderName))

        // Restoring cp1 while at max capacity creates a "Before Restore" backup
        // and still never evicts cp1 during restore.
        let receipt = try store.restoreCheckpoint(cp1, to: workspaceDir)
        #expect(receipt.isByteIdentical)
        #expect(receipt.safetyBackupCheckpointID != nil)

        let afterRestore = store.listCheckpoints(projectID: "proj1")
        #expect(afterRestore.contains { $0.snapshotFolderName == cp1.snapshotFolderName })
        #expect(afterRestore.contains { $0.id == receipt.safetyBackupCheckpointID })
    }

    @Test("Rejects corrupted snapshot and path traversal attempts without mutating target")
    func rejectsCorruptedSnapshotAndUnsafePaths() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let checkpointsDir = tempRoot.appendingPathComponent("Checkpoints", isDirectory: true)
        let workspaceDir = tempRoot.appendingPathComponent("Source", isDirectory: true)
        let fileURL = workspaceDir.appendingPathComponent("File.txt")
        try writeText("clean\n", to: fileURL)

        let store = CheckpointStore(checkpointsRootURL: checkpointsDir)

        #expect(throws: RivetCoreError.self) {
            _ = try store.createCheckpoint(projectID: "../escape", sourceDir: workspaceDir, label: "Bad")
        }

        let cp = try store.createCheckpoint(projectID: "safeproj", sourceDir: workspaceDir, label: "Good")

        // Tamper with snapshot on disk after checkpoint creation.
        let tamperedFile = checkpointsDir
            .appendingPathComponent("safeproj", isDirectory: true)
            .appendingPathComponent(cp.snapshotFolderName, isDirectory: true)
            .appendingPathComponent("File.txt", isDirectory: false)
        try writeText("corrupted\n", to: tamperedFile)

        try writeText("current-working-state\n", to: fileURL)

        #expect(throws: RivetWorkbenchError.self) {
            _ = try store.restoreCheckpoint(cp, to: workspaceDir)
        }

        // Original working tree must remain intact.
        let workingText = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(workingText == "current-working-state\n")
    }
}
