import Foundation
import RivetCore
import RivetWorkbench

extension InspectorViewModel {
    // MARK: - Source Code Editor, Off-Main Myers Unified Diff & Checkpoints

    /// Opens a workspace-relative UTF-8 source file into the code editor and computes its diff off `@MainActor`.
    func openSourceFile(relativePath: String) async {
        guard let layout = boundLayout else { return }
        activeEditorDiffTask?.cancel()
        editorDiffGeneration &+= 1
        let generation = editorDiffGeneration

        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                let url = try SafePath.resolve(relativePath: relativePath, inside: layout.rootURL)
                let reader = try BoundedFileReader(url: url)
                let cap = min(Int(min(reader.fileSize, UInt64(1_048_576))), 1_048_576)
                let data = try reader.readUpTo(offset: 0, maxCount: cap)
                let text = String(decoding: data, as: UTF8.self)
                let diff = UnifiedDiffEngine.computeDiff(
                    oldText: text,
                    newText: text,
                    filePath: relativePath
                )
                return (text, diff)
            }.value

            guard generation == editorDiffGeneration else { return }
            editorRelativePath = relativePath
            editorOriginalContent = loaded.0
            editorContent = loaded.0
            editorDiff = loaded.1
            lastError = nil
        } catch {
            guard generation == editorDiffGeneration else { return }
            lastError = error.localizedDescription
        }
    }

    /// Recomputes the Myers unified diff off `@MainActor` with cooperative cancellation & monotonic token.
    func updateEditorDiff() {
        activeEditorDiffTask?.cancel()
        editorDiffGeneration &+= 1

        guard !editorRelativePath.isEmpty else {
            editorDiff = nil
            return
        }

        let generation = editorDiffGeneration
        let oldText = editorOriginalContent
        let newText = editorContent
        let filePath = editorRelativePath

        activeEditorDiffTask = Task { @MainActor [weak self] in
            let computed = await Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil as FileDiffSummary? }
                return UnifiedDiffEngine.computeDiff(
                    oldText: oldText,
                    newText: newText,
                    filePath: filePath
                )
            }.value

            guard let self,
                  !Task.isCancelled,
                  self.editorDiffGeneration == generation,
                  let computed else {
                return
            }
            self.editorDiff = computed
        }
    }

    /// Creates a verified APFS-first checkpoint of `Source/`, then atomically writes the edited buffer.
    /// Explicitly refuses mutating immutable `Originals/`.
    func saveSourceFileWithCheckpoint(label: String = "Before Editor Save") async {
        guard let layout = boundLayout, !editorRelativePath.isEmpty else { return }
        if editorRelativePath == WorkspaceFolder.originals.rawValue
            || editorRelativePath.hasPrefix("\(WorkspaceFolder.originals.rawValue)/") {
            lastError = "Originals/ is immutable and cannot be modified."
            return
        }

        let targetRel = editorRelativePath
        let updatedText = editorContent

        do {
            let checkpoint = try await Task.detached(priority: .userInitiated) {
                let store = Self.checkpointStore(for: layout)
                let cp = try store.createCheckpoint(
                    projectID: layout.projectID,
                    sourceDir: layout.url(for: .source),
                    label: label
                )
                let targetURL = try SafePath.resolve(relativePath: targetRel, inside: layout.rootURL)
                try FileManager.default.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(updatedText.utf8).write(to: targetURL, options: [.atomic])
                return cp
            }.value

            editorOriginalContent = updatedText
            updateEditorDiff()
            await refreshCheckpoints()
            await refreshLocalGitIfPresent()
            lastStatusMessage = "Saved '\(targetRel)' after checkpoint '\(checkpoint.label)' (\(checkpoint.id.prefix(8)))."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Creates a manual verified checkpoint snapshot of `Source/`.
    func createCheckpoint(label: String) async {
        guard let layout = boundLayout else { return }
        do {
            let record = try await Task.detached(priority: .userInitiated) {
                let store = Self.checkpointStore(for: layout)
                return try store.createCheckpoint(
                    projectID: layout.projectID,
                    sourceDir: layout.url(for: .source),
                    label: label
                )
            }.value
            await refreshCheckpoints()
            lastStatusMessage = "Created checkpoint '\(record.label)' (SHA-256 \(record.treeSHA256.prefix(12)))."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Lists recorded checkpoints for the active workspace newest first.
    func refreshCheckpoints() async {
        guard let layout = boundLayout else {
            checkpoints = []
            return
        }
        let list = await Task.detached(priority: .utility) {
            Self.checkpointStore(for: layout).listCheckpoints(projectID: layout.projectID)
        }.value
        checkpoints = list
    }

    /// Atomically restores `record` into `Source/` with an automatic `"Before Restore"` safety backup
    /// and verifies byte-for-byte tree SHA-256 identity.
    func restoreCheckpoint(_ record: CheckpointRecord) async {
        guard let layout = boundLayout else { return }
        do {
            let receipt = try await Task.detached(priority: .userInitiated) {
                let store = Self.checkpointStore(for: layout)
                return try store.restoreCheckpoint(record, to: layout.url(for: .source))
            }.value
            lastRestoreReceipt = receipt
            await refreshCheckpoints()
            await refreshLocalGitIfPresent()
            if !editorRelativePath.isEmpty {
                await openSourceFile(relativePath: editorRelativePath)
            }
            lastStatusMessage = receipt.isByteIdentical
                ? "Restored checkpoint '\(record.label)' byte-identically (SHA-256 \(receipt.restoredTreeSHA256.prefix(12)))."
                : "Restore verification mismatch."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Local Git Inspector (Strictly Local, Zero Auto-Push)

    /// Initializes `.git` metadata in `Source/` if absent, then refreshes status, commit log, and branches.
    func initOrRefreshLocalGit() async {
        guard let layout = boundLayout else { return }
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                let repo = RivetLocalGitRepository(rootURL: layout.url(for: .source))
                try repo.initRepository(defaultBranch: "main")
                return (try repo.status(), try repo.log(limit: 30), try repo.branches())
            }.value
            gitStatus = snapshot.0
            gitCommits = snapshot.1
            gitBranches = snapshot.2
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Loads local Git status/history/branches if `Source/.git` already exists.
    func refreshLocalGitIfPresent() async {
        guard let layout = boundLayout else {
            gitStatus = nil
            gitCommits = []
            gitBranches = []
            return
        }
        let sourceRoot = layout.url(for: .source)
        let gitHead = sourceRoot.appendingPathComponent(".git/HEAD")
        guard FileManager.default.fileExists(atPath: gitHead.path) else {
            gitStatus = nil
            gitCommits = []
            gitBranches = []
            return
        }
        await initOrRefreshLocalGit()
    }

    /// Stages a working-tree file in `Source/` inside the strictly local Git index.
    func stageFileInLocalGit(relativePath: String) async {
        guard let layout = boundLayout else { return }
        let stripped = relativePath.hasPrefix("Source/") ? String(relativePath.dropFirst("Source/".count)) : relativePath
        do {
            try await Task.detached(priority: .userInitiated) {
                let repo = RivetLocalGitRepository(rootURL: layout.url(for: .source))
                try repo.initRepository(defaultBranch: "main")
                try repo.stageFile(relativePath: stripped)
            }.value
            await initOrRefreshLocalGit()
            lastStatusMessage = "Staged '\(stripped)' locally."
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Records a strictly local commit snapshot without pushing anywhere.
    func commitStagedInLocalGit(message: String) async {
        guard let layout = boundLayout else { return }
        do {
            let commit = try await Task.detached(priority: .userInitiated) {
                let repo = RivetLocalGitRepository(rootURL: layout.url(for: .source))
                return try repo.commit(message: message)
            }.value
            await initOrRefreshLocalGit()
            lastStatusMessage = "Recorded local commit \(commit.id.prefix(8)): \(commit.message)"
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Creates a new strictly local branch pointer at the current HEAD commit.
    func createLocalGitBranch(name: String) async {
        guard let layout = boundLayout else { return }
        do {
            let branch = try await Task.detached(priority: .userInitiated) {
                let repo = RivetLocalGitRepository(rootURL: layout.url(for: .source))
                return try repo.createBranch(name)
            }.value
            await initOrRefreshLocalGit()
            lastStatusMessage = "Created local branch '\(branch.name)'."
        } catch {
            lastError = error.localizedDescription
        }
    }

    private nonisolated static func checkpointStore(for layout: ProjectWorkspaceLayout) -> CheckpointStore {
        CheckpointStore(
            checkpointsRootURL: layout.url(for: .changes).appendingPathComponent("Checkpoints", isDirectory: true)
        )
    }
}
