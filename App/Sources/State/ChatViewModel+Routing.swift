import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetEnvironment

extension ChatViewModel {
    // MARK: - Prompt Dispatch & Queued Follow-Ups

    /// Sends `composerText` (or queues it if a turn/job is already active), routing every prompt
    /// through `AgentTurnOrchestrator` + `LiveRivetAppControlBridge` with strict policy enforcement.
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
        let capturedPaths = attachedPaths
        let capturedChips = contextChips
        let capturedExcerpt = selectedContextExcerpt
        let activeLayout = workspace.activeLayout()

        let userAttachments = await Task.detached(priority: .userInitiated) {
            Self.buildAttachments(from: capturedPaths, layout: activeLayout)
        }.value

        let combinedText = Self.composePromptText(
            prompt: prompt,
            chips: capturedChips,
            excerpt: capturedExcerpt
        )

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
        contextChips = []
        selectedContextExcerpt = nil
        messages.append(userMsg)
        scrollAnchorMessageID = userMsg.id
        totalInputTokensAccumulated += contextEngine.estimateTokens(for: combinedText)
        recomputeContextBudget()
        persistSession()

        // When AI is OFF, handle specialized deterministic workflows with strict PermissionPolicyEngine gates
        // and route all other requests through AgentTurnOrchestrator's offline DeterministicToolExecutor.
        if !aiEnabled {
            let handled = await dispatchOfflineWorkflowIfMatched(
                prompt: prompt,
                workspace: workspace,
                activity: activity,
                inspector: inspector
            )
            if handled { return }
        }

        await runOrchestratorTurn(
            prompt: combinedText,
            aiEnabled: aiEnabled,
            workspace: workspace,
            activity: activity,
            inspector: inspector
        )
    }

    // MARK: - Live AgentTurnOrchestrator Execution (All 3 Routes)

    func runOrchestratorTurn(
        prompt: String,
        aiEnabled: Bool,
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel
    ) async {
        guard let layout = workspace.activeLayout() else {
            lastError = "No active workspace selected."
            return
        }

        let deployment = selectedDeployment()
        let networkOptOut = workspace.activeProject?.networkOptOut ?? false
        let isLoopbackBYOK = Self.isLoopbackURL(deployment.endpointURL)

        // 1. Enforce Project Network Opt-Out before any cloud call
        if aiEnabled && !deployment.isLocal && !isLoopbackBYOK && networkOptOut {
            await streamAndCommitReply(
                markdown: "### Offline Mode Active (Project Network Opt-Out)\n\nRemote provider `\(deployment.exactModel)` is blocked because **Project Network Opt-Out** is enabled. Switch to **Apple On-Device**, turn **AI Off** for deterministic offline tools, or disable Network Opt-Out in project settings.",
                cards: []
            )
            return
        }

        // 2. Load Keychain API key off @MainActor & request explicit host approval for remote cloud upload
        var apiKey: String?
        var uploadConfirmed = false
        if aiEnabled && deployment.provider != .appleOnDevice {
            apiKey = await loadAPIKeyOffMain(for: deployment.provider)
            if !isLoopbackBYOK {
                guard let apiKey, !apiKey.isEmpty else {
                    await streamAndCommitReply(
                        markdown: "### Provider Credential Required\n\nNo Keychain API key is stored for **\(deployment.provider.rawValue)** (`\(deployment.exactModel)`). Configure your API key in **Settings → Providers & Keychain Setup**, or switch to **Apple On-Device** / **AI Off**.",
                        cards: []
                    )
                    return
                }
                let hostName = deployment.endpointURL?.host() ?? deployment.provider.rawValue
                let promptReq = PendingApprovalPrompt(
                    toolName: "chat.remote_upload",
                    reason: "Sending secret-redacted workspace context (~est. \(usageSnapshot.activeContextTokens) tok) to remote host '\(hostName)' (\(deployment.exactModel)). Originals/ are never uploaded.",
                    expandedAction: "Approve remote request to \(hostName)",
                    mode: selectedMode
                )
                let approved = await activity.requestApproval(for: promptReq)
                guard approved else {
                    await streamAndCommitReply(
                        markdown: "Remote request to `\(hostName)` was cancelled before any data left your device.",
                        cards: []
                    )
                    return
                }
                uploadConfirmed = true
            } else {
                uploadConfirmed = true
            }
        }

        // 3. Persist durable task BEFORE running turn
        let taskID = "turn-\(UUID().uuidString.lowercased().prefix(8))"
        let scope = TaskAuthorizationScope(
            taskID: taskID,
            projectID: layout.projectID,
            mode: selectedMode,
            allowNetwork: !networkOptOut && selectedMode != .inspect
        )
        let taskStore = activity.currentTaskStore()
        if let taskStore {
            let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            let taskRecord = DurableAgentTask(
                id: taskID,
                projectID: layout.projectID,
                title: String(prompt.prefix(64)),
                goalPrompt: prompt,
                mode: selectedMode,
                status: .running,
                authorizationScope: scope,
                createdAt: now,
                updatedAt: now
            )
            _ = try? await taskStore.persistBeforeExecution(taskRecord)
            await activity.refreshTasks()
        }

        let execContext = ToolExecutionContext(
            workspace: layout,
            taskID: taskID,
            scope: scope,
            projectNetworkOptOut: networkOptOut,
            installedSDKs: inspector.installedSDKs,
            hasLocalCompilerToolchain: false,
            terminalManager: inspector.terminalManager,
            taskStore: taskStore,
            sdkManager: inspector.sdkManager,
            cleanupCoordinator: inspector.cleanupCoordinator,
            appBridge: appBridge,
            activeBackend: inspector.latestEnvPlan?.selectedBackend ?? .nativeIOSWorkspace
        )

        let turnRequest = AgentTurnRequest(
            prompt: prompt,
            aiEnabled: aiEnabled,
            deployment: deployment,
            apiKey: apiKey,
            transcript: ChatTranscriptStore(conversationID: layout.projectID, messages: messages),
            journal: TaskJournalStore(conversationID: layout.projectID, facts: journalFacts),
            reasoningEffort: selectedEffort,
            previousProvider: previousTurnProvider,
            uploadConfirmed: uploadConfirmed,
            priorConversationInputTokens: totalInputTokensAccumulated,
            priorConversationOutputTokens: totalOutputTokensAccumulated
        )

        let cancellation = AgentTurnCancellationController()
        activeTurnCancellation = cancellation
        isGenerating = true
        isJobRunning = true
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        liveToolActivityNote = nil
        lastError = nil

        activity.registerActiveJobCancellation {
            Task { await cancellation.stopJob() }
        }

        let streamAccum = StreamingMarkdownAccumulator()
        let result = await orchestrator.runTurn(
            request: turnRequest,
            context: execContext,
            cancellation: cancellation
        ) { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch update {
                case .textDelta(let delta):
                    let (source, blocks) = streamAccum.appendDelta(delta)
                    self.liveStreamingMarkdown = source
                    self.liveStreamingBlocks = blocks
                case .textSnapshot(let snapshot):
                    let (source, blocks) = streamAccum.replaceSnapshot(snapshot)
                    self.liveStreamingMarkdown = source
                    self.liveStreamingBlocks = blocks
                case .reasoningSummaryDelta:
                    break
                case .toolStarted(_, let toolName):
                    self.liveToolActivityNote = "Running \(toolName)…"
                case .toolCompleted(_, let receipt):
                    self.liveToolActivityNote = receipt.succeeded
                        ? "Verified \(receipt.toolName)"
                        : "Blocked/Failed \(receipt.toolName)"
                case .approvalRequested(let req):
                    self.liveToolActivityNote = "Approval needed: \(req.toolName)"
                case .approvalResolved(_, let approved):
                    self.liveToolActivityNote = approved ? "Approved — continuing…" : "Denied by user"
                }
            }
        }

        activity.registerActiveJobCancellation(nil)
        activeTurnCancellation = nil
        isGenerating = false
        isJobRunning = false
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        liveToolActivityNote = nil

        await commitOrchestratorResult(
            result,
            taskID: taskID,
            deployment: deployment,
            taskStore: taskStore,
            activity: activity
        )
    }

    // MARK: - Policy-Gated Offline Workflow Dispatch (ZERO Inspect Bypass)

    private func dispatchOfflineWorkflowIfMatched(
        prompt: String,
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel
    ) async -> Bool {
        let lower = prompt.lowercased()

        if (lower.contains("compare") || lower.contains("bigger") || lower.contains("grew")
            || lower.contains("grow") || lower.contains("atlas") || lower.contains("مقارن") || lower.contains("كبر")),
           workspace.originals.count >= 2 {
            await runAtlasAcceptanceScenario(workspace: workspace, activity: activity, inspector: inspector)
            return true
        }

        if lower.contains("apply fix") || lower.contains("try a fix") || lower.contains("patch source") {
            let allowed = await evaluateMutatingWorkflowPolicy(
                toolName: "workbench.apply_source_edit",
                arguments: [
                    "relativePath": "Source/Sources/AtlasCore/AtlasConfig.swift",
                    "newContent": "embedDebugSymbolsBlob = false"
                ],
                workspace: workspace,
                activity: activity
            )
            if allowed {
                await applyProposedAtlasFix(workspace: workspace, inspector: inspector)
            }
            return true
        }

        if lower.contains("restore") || lower.contains("revert") || lower.contains("استعادة") {
            let allowed = await evaluateMutatingWorkflowPolicy(
                toolName: "workbench.restore_checkpoint",
                arguments: ["checkpointID": inspector.checkpoints.first?.id ?? "latest"],
                workspace: workspace,
                activity: activity
            )
            if allowed {
                await restoreLastCheckpoint(workspace: workspace, inspector: inspector)
            }
            return true
        }

        if lower.contains("create checkpoint") || lower.contains("نقطة") {
            let allowed = await evaluateMutatingWorkflowPolicy(
                toolName: "workbench.create_checkpoint",
                arguments: ["label": "Chat Checkpoint"],
                workspace: workspace,
                activity: activity
            )
            if allowed {
                await inspector.createCheckpoint(label: "Chat Checkpoint")
                await streamAndCommitReply(
                    markdown: inspector.lastStatusMessage ?? "Created verified checkpoint of `Source/`.",
                    cards: []
                )
            }
            return true
        }

        if lower.contains("export") && lower.contains("report") || lower.contains("تقرير") {
            await handleExportIntent(workspace: workspace)
            return true
        }

        if lower.contains("search ") || lower.contains("find ") || lower.contains("بحث") {
            await handleSearchIntent(prompt: prompt, workspace: workspace, inspector: inspector)
            return true
        }

        return false
    }

    private func evaluateMutatingWorkflowPolicy(
        toolName: String,
        arguments: [String: String],
        workspace: WorkspaceStore,
        activity: ActivityViewModel
    ) async -> Bool {
        guard let layout = workspace.activeLayout(),
              let tool = orchestrator.executor.registry.tool(named: toolName) else {
            return false
        }
        let scope = TaskAuthorizationScope(
            taskID: "workflow-gate-\(UUID().uuidString.lowercased().prefix(8))",
            projectID: layout.projectID,
            mode: selectedMode,
            allowNetwork: false
        )
        let decision = PermissionPolicyEngine.evaluate(
            tool: tool,
            arguments: arguments,
            scope: scope,
            projectNetworkOptOut: workspace.activeProject?.networkOptOut ?? false
        )

        switch decision {
        case .allowed:
            return true
        case .requiresUserApproval(let reason, let expandedAction):
            let approved = await activity.requestApproval(
                for: PendingApprovalPrompt(
                    toolName: tool.name,
                    reason: reason,
                    expandedAction: expandedAction,
                    mode: selectedMode
                )
            )
            if !approved {
                await streamAndCommitReply(
                    markdown: "Action `\(tool.name)` was denied by user approval prompt. No workspace files were modified.",
                    cards: []
                )
            }
            return approved
        case .denied(let err):
            await streamAndCommitReply(
                markdown: "### Blocked by \(selectedMode.displayName) Mode Policy (`\(err.code)`)\n\n\(err.message)\n\n\(err.nextAction ?? "")",
                cards: []
            )
            return false
        }
    }
}
