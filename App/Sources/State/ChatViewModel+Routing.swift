import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore

extension ChatViewModel {
    // MARK: - Prompt Dispatch & Queued Follow-Ups

    /// Sends the current `composerText` (or queues it if a turn/job is already active).
    /// Executes real deterministic offline analysis, comparison, search, checkpoint, diff, restore,
    /// and report workflows even when `aiEnabled == false` or no remote API key is configured.
    func sendPrompt(
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel,
        aiEnabled: Bool
    ) async {
        let prompt = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }

        if isGenerating || isJobRunning {
            queuedFollowUps.append(prompt)
            composerText = ""
            persistSession()
            return
        }

        composerText = ""
        await executePrompt(
            prompt,
            workspace: workspace,
            activity: activity,
            inspector: inspector,
            aiEnabled: aiEnabled
        )

        while !queuedFollowUps.isEmpty && !isGenerating && !isJobRunning {
            let nextPrompt = queuedFollowUps.removeFirst()
            persistSession()
            await executePrompt(
                nextPrompt,
                workspace: workspace,
                activity: activity,
                inspector: inspector,
                aiEnabled: aiEnabled
            )
        }
    }

    func executePrompt(
        _ prompt: String,
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel,
        aiEnabled: Bool
    ) async {
        let userAttachments = buildAttachments(from: attachedPaths, in: workspace)
        let combinedText: String
        if let excerpt = selectedContextExcerpt,
           !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combinedText = "\(prompt)\n\n> Selected context:\n> \(excerpt)"
        } else {
            combinedText = prompt
        }

        let userMsg = ChatMessage(
            id: UUID().uuidString.lowercased(),
            role: .user,
            text: combinedText,
            createdAt: Date(),
            attachments: userAttachments,
            branchParentID: pendingBranchParentID,
            turnIndex: messages.count
        )
        pendingBranchParentID = nil
        attachedPaths = []
        selectedContextExcerpt = nil
        messages.append(userMsg)
        scrollAnchorMessageID = userMsg.id
        totalInputTokensAccumulated += contextEngine.estimateTokens(for: combinedText)
        recomputeContextBudget()
        persistSession()

        let lower = prompt.lowercased()
        if lower.contains("compare") || lower.contains("bigger") || lower.contains("grew")
            || lower.contains("grow") || lower.contains("atlas") || lower.contains("مقارن") || lower.contains("كبر") {
            await runAtlasAcceptanceScenario(workspace: workspace, activity: activity, inspector: inspector)
        } else if lower.contains("restore") || lower.contains("revert") || lower.contains("استعادة") {
            await restoreLastCheckpoint(workspace: workspace, inspector: inspector)
        } else if lower.contains("apply fix") || lower.contains("try a fix") || lower.contains("patch source") {
            await applyProposedAtlasFix(workspace: workspace, inspector: inspector)
        } else if lower.contains("export") || lower.contains("report") || lower.contains("تقرير") {
            await handleExportIntent(workspace: workspace)
        } else if lower.contains("checkpoint") || lower.contains("نقطة") {
            await inspector.createCheckpoint(label: "Chat Checkpoint")
            await streamAndCommitReply(
                markdown: inspector.lastStatusMessage ?? "Created verified checkpoint of `Source/`.",
                cards: []
            )
        } else if lower.contains("search ") || lower.contains("find ") || lower.contains("symbol") || lower.contains("بحث") {
            await handleSearchIntent(prompt: prompt, workspace: workspace, inspector: inspector)
        } else {
            await handleGeneralOfflineSummary(workspace: workspace, aiEnabled: aiEnabled)
        }
    }

    /// Streams markdown incrementally through `IncrementalMarkdownState` into `liveStreamingMarkdown`
    /// and `liveStreamingBlocks`, honoring cooperative cancellation from `stopGeneration`.
    func streamAndCommitReply(markdown: String, cards: [ChatInlineCard]) async {
        activeGenerationTask?.cancel()
        isGenerating = true
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []

        let utf8Bytes = Array(markdown.utf8)
        let chunkSize = max(96, utf8Bytes.count / 10)

        let streamTask = Task<String?, Never> { @MainActor in
            var parserState = IncrementalMarkdownState()
            var offset = 0
            while offset < utf8Bytes.count {
                if Task.isCancelled || !self.isGenerating {
                    return nil
                }
                let end = min(utf8Bytes.count, offset + chunkSize)
                parserState.append(utf8Bytes: Data(utf8Bytes[offset..<end]))
                self.liveStreamingMarkdown = parserState.source
                self.liveStreamingBlocks = parserState.blocks
                offset = end
                try? await Task.sleep(for: .milliseconds(16))
            }
            if Task.isCancelled || !self.isGenerating {
                return nil
            }
            parserState.finish()
            self.liveStreamingMarkdown = parserState.source
            self.liveStreamingBlocks = parserState.blocks
            return parserState.source
        }
        activeGenerationTask = streamTask
        let completedText = await streamTask.value
        activeGenerationTask = nil

        guard let finalText = completedText, isGenerating else { return }

        let assistantMsg = ChatMessage(
            id: UUID().uuidString.lowercased(),
            role: .assistant,
            text: finalText,
            createdAt: Date(),
            inlineCards: cards,
            turnIndex: messages.count
        )
        messages.append(assistantMsg)
        scrollAnchorMessageID = assistantMsg.id
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        isGenerating = false
        totalOutputTokensAccumulated += contextEngine.estimateTokens(for: assistantMsg.text)
        recomputeContextBudget()
        persistSession()
    }

    // MARK: - Shared Helpers

    func resolveOriginalPair(
        in workspace: WorkspaceStore
    ) -> (baseline: OriginalArtifactRecord?, candidate: OriginalArtifactRecord?) {
        let base = workspace.activeProject?.activeBaselineDigest.flatMap { digest in
            workspace.originals.first { $0.digest == digest }
        }
        let cand = workspace.activeProject?.activeCandidateDigest.flatMap { digest in
            workspace.originals.first { $0.digest == digest }
        }
        if let base, let cand, base.digest != cand.digest {
            return (base, cand)
        }
        if workspace.originals.count >= 2 {
            return (workspace.originals[0], workspace.originals[1])
        }
        return (base ?? workspace.originals.first, nil)
    }

    func recordJournalFact(category: TaskFactCategory, summary: String, evidenceIDs: [String]) {
        let fact = TaskFactRecord(
            id: UUID().uuidString.lowercased(),
            category: category,
            summary: summary,
            evidenceIDs: evidenceIDs,
            recordedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        )
        journalFacts.append(fact)
    }

    func signedBytes(_ delta: Int64) -> String {
        delta >= 0 ? "+\(delta) B" : "\(delta) B"
    }

    // MARK: - Private Command Handlers

    private func handleExportIntent(workspace: WorkspaceStore) async {
        do {
            let bundle = try await workspace.exportCurrentReport()
            let card = ChatInlineCard(
                id: "export-\(bundle.directoryURL.lastPathComponent)",
                kind: .taskReceipt,
                title: "Evidence Report Exported",
                summary: "report.md · evidence.jsonl · manifest.json",
                relativePath: bundle.directoryURL.path
            )
            await streamAndCommitReply(
                markdown: "Exported reproducible report bundle to `\(bundle.directoryURL.lastPathComponent)` with `report.md`, `evidence.jsonl`, and `manifest.json`.",
                cards: [card]
            )
        } catch {
            lastFailedPrompt = "Export report"
            await streamAndCommitReply(markdown: "Report export failed: \(error.localizedDescription)", cards: [])
        }
    }

    private func handleSearchIntent(
        prompt: String,
        workspace: WorkspaceStore,
        inspector: InspectorViewModel
    ) async {
        let digest = workspace.activeProject?.activeCandidateDigest
            ?? workspace.activeProject?.activeBaselineDigest
            ?? workspace.originals.last?.digest
        guard let digest else {
            await streamAndCommitReply(markdown: "Import an artifact first to search indexed evidence.", cards: [])
            return
        }
        let cleaned = prompt
            .replacingOccurrences(of: "search ", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "find ", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        inspector.evidenceSearchQuery = cleaned
        await inspector.searchEvidence(artifactDigest: digest, useScopeFilter: false)

        if inspector.evidenceSearchResults.isEmpty {
            await streamAndCommitReply(
                markdown: "No indexed evidence matched `\(cleaned)` in artifact `\(digest.prefix(12))`.",
                cards: []
            )
            return
        }

        let topLines = inspector.evidenceSearchResults.prefix(8).map { record in
            "- **\(record.title)** (`\(record.scope.rawValue)`) — `\(record.coordinate.relativePath)`"
        }.joined(separator: "\n")
        let fallbackNote = inspector.evidenceUsedFallback ? " (streaming JSONL fallback)" : " (SQLite FTS5)"
        await streamAndCommitReply(
            markdown: "Found **\(inspector.evidenceTotalMatches)** match(es)\(fallbackNote) for `\(cleaned)`:\n\n\(topLines)",
            cards: []
        )
    }

    private func handleGeneralOfflineSummary(
        workspace: WorkspaceStore,
        aiEnabled: Bool
    ) async {
        let projectName = workspace.activeProject?.name ?? "Workspace"
        let origSummary = workspace.originals.map { "`\($0.originalFilename)` (\($0.digest.prefix(10)))" }.joined(separator: ", ")
        let providerNote: String
        if !aiEnabled {
            providerNote = "AI is currently **OFF** — deterministic offline inspection, comparison, search, checkpointing, hex patching, and report export remain fully active."
        } else if workspace.activeProject?.networkOptOut == true {
            providerNote = "Project **Network Opt-Out** is enabled; remote cloud providers are blocked and all analysis stays offline."
        } else if selectedProvider == .appleOnDevice {
            switch localModelStatus {
            case .available(let desc):
                providerNote = "Selected provider: **\(desc)**."
            case .unavailable(let reason, _):
                providerNote = "On-device model status: \(reason) Deterministic local tools remain ready."
            }
        } else if apiKeyStatusByProvider[selectedProvider] == true {
            providerNote = "Selected provider `\(selectedDeployment().exactModel)` has a Keychain key configured; explicit redacted context preview precedes any remote upload."
        } else {
            providerNote = "No Keychain API key is configured for `\(selectedProvider.rawValue)`; deterministic offline tools remain ready."
        }

        let markdown = """
        ### \(projectName) — Local Workspace Status
        - **Mode:** `\(selectedMode.displayName)`
        - **Originals:** \(origSummary.isEmpty ? "None imported yet" : origSummary)
        - **Indexed Files:** \(workspace.projectFiles.count)
        - **Provider:** \(providerNote)

        Try asking: **"Compare my last two builds of Atlas. Why did the exported library get bigger?"**, **"Search DebugSymbolsBlob"**, **"Create checkpoint"**, or **"Export report"**.
        """
        await streamAndCommitReply(markdown: markdown, cards: [])
    }

    private func buildAttachments(from paths: [String], in workspace: WorkspaceStore) -> [ChatAttachment] {
        guard let layout = workspace.activeLayout() else { return [] }
        return paths.compactMap { relPath in
            guard let url = try? SafePath.resolve(relativePath: relPath, inside: layout.rootURL) else { return nil }
            let size = (try? BoundedFileReader(url: url).fileSize) ?? 0
            let name = (relPath as NSString).lastPathComponent
            let kind: AttachmentKind = name.hasSuffix(".swift") || name.hasSuffix(".c") || name.hasSuffix(".h")
                ? .sourceFile
                : .other
            return ChatAttachment(
                id: UUID().uuidString.lowercased(),
                filename: name,
                kind: kind,
                byteCount: Int(min(size, UInt64(Int.max))),
                textPreview: relPath
            )
        }
    }
}
