import Foundation
import RivetWorkbench
import Testing

@Suite("UnifiedDiffEngine and RivetLocalGitRepository")
struct UnifiedDiffAndGitTests {
    private func makeTempDirectory(prefix: String = "rivet-git-tests") throws -> URL {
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

    @Test("Computes accurate unified diff hunks and handles unchanged text")
    func computesUnifiedDiffHunks() {
        let identical = UnifiedDiffEngine.computeDiff(
            oldText: "line1\nline2\n",
            newText: "line1\nline2\n",
            filePath: "Sources/App.swift"
        )
        #expect(identical.addedLines == 0)
        #expect(identical.removedLines == 0)
        #expect(identical.hunkLines.isEmpty)
        #expect(identical.unifiedText.isEmpty)
        #expect(!identical.isTruncated)

        let oldText = """
        import Foundation
        let name = "Atlas"
        let build = 48
        let flags = 0
        print(name)
        """
        let newText = """
        import Foundation
        let name = "Atlas"
        let build = 49
        let telemetryEnabled = false
        let flags = 0
        print(name)
        """

        let diff = UnifiedDiffEngine.computeDiff(
            oldText: oldText,
            newText: newText,
            filePath: "Sources/Config.swift",
            contextLines: 1
        )
        #expect(diff.filePath == "Sources/Config.swift")
        #expect(diff.addedLines == 2)
        #expect(diff.removedLines == 1)
        #expect(!diff.isTruncated)
        #expect(diff.unifiedText.contains("--- a/Sources/Config.swift"))
        #expect(diff.unifiedText.contains("+++ b/Sources/Config.swift"))
        #expect(diff.unifiedText.contains("-let build = 48"))
        #expect(diff.unifiedText.contains("+let build = 49"))
        #expect(diff.unifiedText.contains("+let telemetryEnabled = false"))

        let deletedLine = diff.hunkLines.first { $0.kind == .deletion }
        #expect(deletedLine?.oldLineNumber == 3)
        #expect(deletedLine?.newLineNumber == nil)
    }

    @Test("Enforces maxPreviewLines truncation cap while preserving total counts")
    func enforcesPreviewTruncationCap() {
        let oldLines = (1...80).map { "old line \($0)" }.joined(separator: "\n")
        let newLines = (1...80).map { "new line \($0)" }.joined(separator: "\n")

        let diff = UnifiedDiffEngine.computeDiff(
            oldText: oldLines,
            newText: newLines,
            filePath: "Large.txt",
            contextLines: 2,
            maxPreviewLines: 15
        )
        #expect(diff.isTruncated)
        #expect(diff.hunkLines.count == 15)
        #expect(diff.addedLines == 80)
        #expect(diff.removedLines == 80)
        #expect(diff.unifiedText.contains("truncated"))
    }

    @Test("Local Git init, status, stage, commit, log, branch, diff, and snapshot checkout")
    func localGitEndToEndWorkflow() throws {
        let repoRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: repoRoot) }

        let repo = RivetLocalGitRepository(rootURL: repoRoot)
        try repo.initRepository(defaultBranch: "main")

        // Empty commit should be rejected.
        #expect(throws: RivetWorkbenchError.gitNothingToCommit) {
            _ = try repo.commit(message: "Empty commit")
        }

        let appFile = repoRoot.appendingPathComponent("Sources/Atlas.swift")
        try writeText("let build = 48\n", to: appFile)

        let untrackedStatus = try repo.status()
        #expect(untrackedStatus.currentBranch == "main")
        #expect(untrackedStatus.isLocalOnly)
        #expect(!untrackedStatus.isClean)
        #expect(untrackedStatus.unstagedEntries.contains { $0.relativePath == "Sources/Atlas.swift" && $0.kind == .untracked })

        try repo.stageFile(relativePath: "Sources/Atlas.swift")
        let stagedStatus = try repo.status()
        #expect(stagedStatus.stagedEntries.contains { $0.relativePath == "Sources/Atlas.swift" && $0.kind == .added })

        let commit1 = try repo.commit(message: "Initial Atlas import", author: "Rivet Test")
        #expect(commit1.parentID == nil)
        #expect(commit1.branch == "main")
        #expect(try repo.status().isClean)

        // Modify file and verify unified diff against HEAD before staging.
        try writeText("let build = 49\nlet stripDebug = true\n", to: appFile)
        let extraFile = repoRoot.appendingPathComponent("Notes.md")
        try writeText("Experiment note\n", to: extraFile)

        let headDiff = try repo.diffAgainstHEAD(relativePath: "Sources/Atlas.swift")
        #expect(headDiff.removedLines == 1)
        #expect(headDiff.addedLines == 2)
        #expect(headDiff.unifiedText.contains("-let build = 48"))
        #expect(headDiff.unifiedText.contains("+let build = 49"))

        try repo.stageFile(relativePath: "Sources/Atlas.swift")
        try repo.stageFile(relativePath: "Notes.md")
        let commit2 = try repo.commit(message: "Update build number", author: "Rivet Test")
        #expect(commit2.parentID == commit1.id)

        let history = try repo.log(limit: 10)
        #expect(history.map(\.id) == [commit2.id, commit1.id])

        // Create local branch and inspect branch list.
        let featureBranch = try repo.createBranch("feature/size-fix")
        #expect(featureBranch.name == "feature/size-fix")
        #expect(featureBranch.commitID == commit2.id)

        #expect(throws: RivetWorkbenchError.self) {
            _ = try repo.createBranch("../invalid-branch")
        }

        let branches = try repo.branches()
        #expect(branches.contains { $0.name == "main" && $0.isCurrent && $0.commitID == commit2.id })
        #expect(branches.contains { $0.name == "feature/size-fix" && !$0.isCurrent && $0.commitID == commit2.id })

        // Checkout commit1 snapshot and verify working tree reverts and removes Notes.md.
        let checkedOut = try repo.checkoutSnapshot(commitID: commit1.id)
        #expect(checkedOut.id == commit1.id)
        let revertedText = try String(contentsOf: appFile, encoding: .utf8)
        #expect(revertedText == "let build = 48\n")
        #expect(!FileManager.default.fileExists(atPath: extraFile.path))
    }

    @Test("Reads pre-existing .git/HEAD and .git/refs/heads/* without overwriting")
    func readsExistingGitMetadata() throws {
        let repoRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: repoRoot) }

        let gitDir = repoRoot.appendingPathComponent(".git", isDirectory: true)
        try writeText("ref: refs/heads/release/2.0\n", to: gitDir.appendingPathComponent("HEAD"))
        try writeText(
            "0123456789abcdef0123456789abcdef01234567\n",
            to: gitDir.appendingPathComponent("refs/heads/release/2.0")
        )
        try writeText(
            "fedcba9876543210fedcba9876543210fedcba98\n",
            to: gitDir.appendingPathComponent("refs/heads/main")
        )

        let repo = RivetLocalGitRepository(rootURL: repoRoot)
        let status = try repo.status()
        #expect(status.currentBranch == "release/2.0")
        #expect(status.headCommitID == "0123456789abcdef0123456789abcdef01234567")

        let branches = try repo.branches()
        #expect(branches.count == 2)
        #expect(branches.contains { $0.name == "release/2.0" && $0.isCurrent })
        #expect(branches.contains { $0.name == "main" && !$0.isCurrent })
    }
}
