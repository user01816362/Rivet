import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore

extension ChatViewModel {
    // MARK: - Orchestrator Result Commit & Incremental Streaming

    func commitOrchestratorResult(
        _ result: AgentTurnResult,
        taskID: String,
        deployment: ModelDeploymentRecord,
        taskStore: DurableTaskStore?,
        activity: ActivityViewModel
    ) async {
        let cards = Self.inlineCards(from: result.toolReceipts)
        var committedAssistant = false

        if !result.appendedMessages.isEmpty {
            for (idx, msg) in result.appendedMessages.enumerated() {
                let isLastAssistant = (msg.role == .assistant) && (idx == result.appendedMessages.count - 1)
                let enriched = ChatMessage(
                    id: msg.id,
                    role: msg.role,
                    text: msg.text,
                    createdAt: msg.createdAt,
                    attachments: msg.attachments,
                    inlineCards: isLastAssistant ? (msg.inlineCards + cards) : msg.inlineCards,
                    toolCalls: msg.toolCalls,
                    toolResults: msg.toolResults,
                    opaqueContinuationItems: msg.opaqueContinuationItems,
                    revision: msg.revision,
                    branchParentID: msg.branchParentID,
                    isInterrupted: msg.isInterrupted,
                    isPinned: msg.isPinned,
                    isUserCorrection: msg.isUserCorrection,
                    diagnosticSignature: msg.diagnosticSignature,
                    turnIndex: messages.count
                )
                if enriched.role == .assistant {
                    committedAssistant = true
                }
                messages.append(enriched)
            }
            scrollAnchorMessageID = messages.last?.id
        } else if !result.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let interrupted = (result.stopReason == .stoppedGeneration || result.stopReason == .stoppedJob)
            let msg = ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .assistant,
                text: result.assistantText,
                createdAt: Date(),
                inlineCards: cards,
                isInterrupted: interrupted,
                turnIndex: messages.count
            )
            messages.append(msg)
            scrollAnchorMessageID = msg.id
            committedAssistant = true
        }

        if !committedAssistant, let err = result.error {
            let msg = ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .assistant,
                text: "### Action Notice (`\(err.code)`)\n\n\(err.message)\n\n\(err.nextAction ?? "")",
                createdAt: Date(),
                inlineCards: cards,
                turnIndex: messages.count
            )
            messages.append(msg)
            scrollAnchorMessageID = msg.id
            lastError = err.message
        }

        if let usage = result.usage {
            totalInputTokensAccumulated += usage.inputTokens
            totalOutputTokensAccumulated += usage.outputTokens
        } else if !result.assistantText.isEmpty {
            totalOutputTokensAccumulated += contextEngine.estimateTokens(for: result.assistantText)
        }
        if let outgoing = result.outgoingContext {
            usageSnapshot = outgoing.usage
            retainedContextReport = outgoing.retainedReport
        }
        if result.route != .offlineDeterministic {
            previousTurnProvider = deployment.provider
        }

        if let taskStore {
            let terminalStatus: AgentTaskStatus
            switch result.stopReason {
            case .completed, .maxToolTurnsReached:
                terminalStatus = .verified
            case .stoppedGeneration, .stoppedJob:
                terminalStatus = .cancelled
            case .providerUnavailable, .contextOverflow, .failed:
                terminalStatus = .failed
            }
            _ = try? await taskStore.updateTaskStatus(taskID: taskID, status: terminalStatus)
            await activity.refreshTasks()
        }

        recomputeContextBudget()
        persistSession()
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
                if Task.isCancelled || !self.isGenerating { return nil }
                let end = min(utf8Bytes.count, offset + chunkSize)
                parserState.append(utf8Bytes: Data(utf8Bytes[offset..<end]))
                self.liveStreamingMarkdown = parserState.source
                self.liveStreamingBlocks = parserState.blocks
                offset = end
                try? await Task.sleep(for: .milliseconds(16))
            }
            if Task.isCancelled || !self.isGenerating { return nil }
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

    // MARK: - Shared Pure Helpers

    nonisolated static func composePromptText(
        prompt: String,
        chips: [AttachedContextChip],
        excerpt: String?
    ) -> String {
        var sections: [String] = [prompt]
        if !chips.isEmpty {
            let chipLines = chips.map { "- **\($0.title)** (\($0.subtitle)): \($0.promptBlock)" }.joined(separator: "\n")
            sections.append("> Attached Coordinates & Selection:\n\(chipLines)")
        }
        if let excerpt, !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("> Selected context:\n> \(excerpt)")
        }
        return sections.joined(separator: "\n\n")
    }

    nonisolated static func buildAttachments(
        from paths: [String],
        layout: ProjectWorkspaceLayout?
    ) -> [ChatAttachment] {
        guard let layout else { return [] }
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

    nonisolated static func isLoopbackURL(_ url: URL?) -> Bool {
        guard let host = url?.host()?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    nonisolated static func inlineCards(from receipts: [RivetToolExecutionResult]) -> [ChatInlineCard] {
        receipts.prefix(4).map { receipt in
            let firstCoord = receipt.evidenceCoordinates.first
            let kind: InlineCardKind = receipt.toolName.contains("compare")
                ? .sizeComparison
                : (receipt.toolName.contains("diff") || receipt.toolName.contains("edit") ? .diff : .taskReceipt)
            return ChatInlineCard(
                id: "tool-\(receipt.toolName)-\(UUID().uuidString.lowercased().prefix(6))",
                kind: kind,
                title: receipt.toolName,
                summary: String(receipt.summary.prefix(140)),
                evidenceID: firstCoord?.artifactDigest,
                relativePath: firstCoord?.relativePath
            )
        }
    }
}

/// MainActor-confined helper accumulating live streaming deltas into `IncrementalMarkdownState`.
@MainActor
final class StreamingMarkdownAccumulator {
    private var state = IncrementalMarkdownState()

    func appendDelta(_ delta: String) -> (String, [MarkdownBlock]) {
        state.append(utf8Bytes: Data(delta.utf8))
        return (state.source, state.blocks)
    }

    func replaceSnapshot(_ snapshot: String) -> (String, [MarkdownBlock]) {
        let blocks = StreamingMarkdownParser.parse(snapshot)
        return (snapshot, blocks)
    }
}
