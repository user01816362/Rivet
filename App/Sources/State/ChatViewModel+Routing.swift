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
    func sendPrompt(workspace: WorkspaceStore, activity: ActivityViewModel, inspector: InspectorViewModel, aiEnabled: Bool) async {
        let prompt = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if isGenerating || isJobRunning {
            queuedFollowUps.append(prompt)
            composerText = ""
            persistSession()
            return
        }
        composerText = ""
        await executePrompt(prompt, workspace: workspace, activity: activity, inspector: inspector, aiEnabled: aiEnabled)
        while !queuedFollowUps.isEmpty && !isGenerating && !isJobRunning {
            let nextPrompt = queuedFollowUps.removeFirst()
            persistSession()
            await executePrompt(nextPrompt, workspace: workspace, activity: activity, inspector: inspector, aiEnabled: aiEnabled)
        }
    }

    func executePrompt(_ prompt: String, workspace: WorkspaceStore, activity: ActivityViewModel, inspector: InspectorViewModel, aiEnabled: Bool) async {
        let capturedPaths = attachedPaths
        let capturedChips = contextChips
        let capturedExcerpt = selectedContextExcerpt
        let activeLayout = workspace.activeLayout()
        let userAttachments = await Task.detached(priority: .userInitiated) {
            Self.buildAttachments(from: capturedPaths, layout: activeLayout)
        }.value
        let combinedText = Self.composePromptText(prompt: prompt, chips: capturedChips, excerpt: capturedExcerpt)
        let userMsg = ChatMessage(
            id: UUID().uuidString.lowercased(), role: .user, text: combinedText, createdAt: Date(),
            attachments: userAttachments, branchParentID: pendingBranchParentID, turnIndex: messages.count
        )
        pendingBranchParentID = nil; attachedPaths = []; contextChips = []; selectedContextExcerpt = nil
        messages.append(userMsg)
        scrollAnchorMessageID = userMsg.id
        totalInputTokensAccumulated += contextEngine.estimateTokens(for: combinedText)
        recomputeContextBudget()
        persistSession()

        if !aiEnabled, await dispatchOfflineWorkflowIfMatched(prompt: prompt, workspace: workspace, activity: activity, inspector: inspector) {
            return
        }
        await runOrchestratorTurn(prompt: combinedText, aiEnabled: aiEnabled, workspace: workspace, activity: activity, inspector: inspector)
    }

    // MARK: - Live AgentTurnOrchestrator Execution (Multi-Profile + Fallback)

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

        let primaryProfile = activeProfile ?? ProviderProfileStore.defaultBuiltInProfiles()[0]
        let networkOptOut = workspace.activeProject?.networkOptOut ?? false
        guard let prepared = await prepareProfileExecution(
            profile: primaryProfile,
            aiEnabled: aiEnabled,
            networkOptOut: networkOptOut,
            activity: activity
        ) else { return }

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
            let record = DurableAgentTask(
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
            _ = try? await taskStore.persistBeforeExecution(record)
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
            activeBackend: inspector.latestEnvPlan?.selectedBackend ?? .nativeIOSWorkspace,
            requestClarification: { [weak self] request in
                guard let self else { return AgentClarificationResponse(requestID: request.id, wasCancelled: true) }
                return await self.awaitUserClarification(request)
            }
        )

        let cancellation = AgentTurnCancellationController()
        activeTurnCancellation = cancellation
        isGenerating = true
        isJobRunning = true
        resetLiveStreamingState()
        lastError = nil
        activity.registerActiveJobCancellation { Task { await cancellation.stopJob() } }

        var usedDeployment = prepared.deployment
        var result = await executeProfileTurn(
            prompt: prompt, aiEnabled: aiEnabled, prepared: prepared,
            layout: layout, context: execContext, cancellation: cancellation
        )

        if aiEnabled,
           (result.stopReason == .failed || result.stopReason == .providerUnavailable),
           result.appendedMessages.isEmpty,
           !(await cancellation.isJobStopped()),
           let fallback = resolvedFallbackProfile(excluding: primaryProfile.id) {
            resetLiveStreamingState()
            liveToolActivityNote = "Falling back to \(fallback.displayName)…"
            if let fallbackPrepared = await prepareProfileExecution(
                profile: fallback, aiEnabled: true, networkOptOut: networkOptOut,
                activity: activity, suppressBlockedReply: true
            ) {
                usedDeployment = fallbackPrepared.deployment
                result = await executeProfileTurn(
                    prompt: prompt, aiEnabled: true, prepared: fallbackPrepared,
                    layout: layout, context: execContext, cancellation: cancellation
                )
            }
        }

        activity.registerActiveJobCancellation(nil)
        activeTurnCancellation = nil
        isGenerating = false
        isJobRunning = false
        resetLiveStreamingState()

        await commitOrchestratorResult(result, taskID: taskID, deployment: usedDeployment, taskStore: taskStore, activity: activity)
    }

    private func resetLiveStreamingState() {
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        liveToolActivityNote = nil
        activeToolInputPreview = nil
        activeRetryNotice = nil
    }

    // MARK: - Profile-Aware Orchestrator Construction

    struct PreparedProfileExecution {
        let profile: ProviderProfile
        let deployment: ModelDeploymentRecord
        let apiKey: String?
        let awsCredentials: AWSSigV4Credentials?
        let uploadConfirmed: Bool
    }

    func makeTurnOrchestrator(
        profile: ProviderProfile,
        awsCredentials: AWSSigV4Credentials?,
        maxToolTurns: Int
    ) -> AgentTurnOrchestrator {
        AgentTurnOrchestrator(
            executor: orchestrator.executor,
            contextEngine: contextEngine,
            maxToolTurns: maxToolTurns,
            streamFactory: { payload, deployment, apiKey, incomingOptions, optOut in
                let merged = profile.makeRequestOptions(
                    reasoningEffort: incomingOptions.reasoningEffort,
                    maxOutputTokens: incomingOptions.maxOutputTokens,
                    anthropicThinking: incomingOptions.anthropicThinking,
                    geminiThinking: incomingOptions.geminiThinking,
                    uploadConfirmed: incomingOptions.uploadConfirmed,
                    toolSchemasJSON: incomingOptions.toolSchemasJSON
                )
                return try BYOKStreamingClient(networkOptOut: optOut).stream(
                    payload: payload,
                    deployment: deployment,
                    apiKey: apiKey,
                    options: merged,
                    awsCredentials: awsCredentials
                )
            },
            drainQueuedSteers: { [weak self] in
                await MainActor.run {
                    guard let self, !self.queuedFollowUps.isEmpty else { return [] }
                    let drained = self.queuedFollowUps
                    self.queuedFollowUps.removeAll()
                    self.persistSession()
                    return drained
                }
            },
            requestClarification: { [weak self] request in
                guard let self else { return AgentClarificationResponse(requestID: request.id, wasCancelled: true) }
                return await self.awaitUserClarification(request)
            }
        )
    }

    private func executeProfileTurn(
        prompt: String,
        aiEnabled: Bool,
        prepared: PreparedProfileExecution,
        layout: ProjectWorkspaceLayout,
        context: ToolExecutionContext,
        cancellation: AgentTurnCancellationController
    ) async -> AgentTurnResult {
        let turnRequest = AgentTurnRequest(
            prompt: prompt,
            aiEnabled: aiEnabled,
            deployment: prepared.deployment,
            apiKey: prepared.apiKey,
            transcript: ChatTranscriptStore(conversationID: layout.projectID, messages: messages),
            journal: TaskJournalStore(conversationID: layout.projectID, facts: journalFacts),
            reasoningEffort: selectedEffort,
            previousProvider: previousTurnProvider,
            uploadConfirmed: prepared.uploadConfirmed,
            maxToolTurns: routingConfig.maxToolTurns,
            priorConversationInputTokens: totalInputTokensAccumulated,
            priorConversationOutputTokens: totalOutputTokensAccumulated
        )
        let turnOrchestrator = makeTurnOrchestrator(
            profile: prepared.profile,
            awsCredentials: prepared.awsCredentials,
            maxToolTurns: routingConfig.maxToolTurns
        )
        let streamAccum = StreamingMarkdownAccumulator()

        return await turnOrchestrator.runTurn(request: turnRequest, context: context, cancellation: cancellation) { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch update {
                case .textDelta(let delta):
                    self.activeRetryNotice = nil
                    self.activeToolInputPreview = nil
                    let (source, blocks) = streamAccum.appendDelta(delta)
                    self.liveStreamingMarkdown = source
                    self.liveStreamingBlocks = blocks
                case .textSnapshot(let snapshot):
                    self.activeRetryNotice = nil
                    let (source, blocks) = streamAccum.replaceSnapshot(snapshot)
                    self.liveStreamingMarkdown = source
                    self.liveStreamingBlocks = blocks
                case .reasoningSummaryDelta:
                    break
                case .toolStarted(_, let toolName):
                    self.liveToolActivityNote = "Running \(toolName)…"
                case .toolCompleted(_, let receipt):
                    self.activeToolInputPreview = nil
                    self.liveToolActivityNote = receipt.succeeded ? "Verified \(receipt.toolName)" : "Blocked/Failed \(receipt.toolName)"
                case .approvalRequested(let req):
                    self.liveToolActivityNote = "Approval needed: \(req.toolName)"
                case .approvalResolved(_, let approved):
                    self.liveToolActivityNote = approved ? "Approved — continuing…" : "Denied by user"
                case .toolInputPreview(let preview):
                    self.activeToolInputPreview = preview
                case .clarificationRequested(let req):
                    self.pendingClarificationRequest = req
                case .retryNotice(let attempt, let delaySeconds, let reason):
                    let secs = max(1, Int(ceil(delaySeconds.isFinite ? delaySeconds : 1)))
                    self.activeRetryNotice = "Retry #\(attempt) in \(secs)s · \(reason)"
                }
            }
        }
    }

    private func prepareProfileExecution(
        profile: ProviderProfile,
        aiEnabled: Bool,
        networkOptOut: Bool,
        activity: ActivityViewModel,
        suppressBlockedReply: Bool = false
    ) async -> PreparedProfileExecution? {
        func block(_ markdown: String) async -> PreparedProfileExecution? {
            if !suppressBlockedReply { await streamAndCommitReply(markdown: markdown, cards: []) }
            return nil
        }

        if !aiEnabled || profile.preset == .appleOnDevice {
            let deployment = (try? profile.resolvedDeployment()) ?? ProviderCatalog.appleOnDevice
            return PreparedProfileExecution(profile: profile, deployment: deployment, apiKey: nil, awsCredentials: nil, uploadConfirmed: false)
        }

        let deployment: ModelDeploymentRecord
        do {
            deployment = try profile.resolvedDeployment()
        } catch {
            return await block("### Provider Configuration Required\n\n**\(profile.displayName)** needs a valid endpoint URL: \(error.localizedDescription)\n\nOpen **Settings → Providers** to complete setup.")
        }

        let isLoopback = deployment.endpointURL.map(EndpointURLValidator.isLoopback) ?? false
        let isLocalNet = deployment.endpointURL.map(EndpointURLValidator.isLocalNetworkEndpoint) ?? false
        if !isLoopback && networkOptOut {
            return await block("### Offline Mode Active (Project Network Opt-Out)\n\nProvider **\(profile.displayName)** (`\(deployment.exactModel)`) is blocked because **Project Network Opt-Out** is enabled. Switch to **Apple On-Device**, a loopback local server, or disable Network Opt-Out.")
        }

        var apiKey: String?
        var awsCredentials: AWSSigV4Credentials?
        switch profile.authMode {
        case .none:
            break
        case .awsSigV4:
            awsCredentials = await loadProfileAWSSigV4(for: profile, networkOptOut: networkOptOut)
            if awsCredentials == nil {
                return await block("### AWS SigV4 Credentials Required\n\nNo AWS Access Key / Secret Access Key is stored in Keychain for **\(profile.displayName)**. Configure AWS credentials in **Settings → Providers**.")
            }
        case .bearer, .xAPIKey, .customHeader:
            apiKey = await loadProfileAPIKey(for: profile, networkOptOut: networkOptOut)
            if apiKey == nil || apiKey?.isEmpty == true {
                return await block("### Provider Credential Required\n\nNo Keychain API key is stored for **\(profile.displayName)** (`\(deployment.exactModel)`). Configure your key in **Settings → Providers**, or switch to a keyless local server / **Apple On-Device**.")
            }
        }

        if !isLocalNet {
            let hostName = deployment.endpointURL?.host() ?? profile.displayName
            let promptReq = PendingApprovalPrompt(
                toolName: "chat.remote_upload",
                reason: "Sending secret-redacted workspace context (~est. \(usageSnapshot.activeContextTokens) tok) to remote host '\(hostName)' (\(deployment.exactModel)). Originals/ are never uploaded.",
                expandedAction: "Approve remote request to \(hostName)",
                mode: selectedMode
            )
            guard await activity.requestApproval(for: promptReq) else {
                return await block("Remote request to `\(hostName)` was cancelled before any data left your device.")
            }
        }

        return PreparedProfileExecution(profile: profile, deployment: deployment, apiKey: apiKey, awsCredentials: awsCredentials, uploadConfirmed: true)
    }

    private func resolvedFallbackProfile(excluding primaryID: UUID) -> ProviderProfile? {
        guard let fallbackID = routingConfig.fallbackProfileID,
              fallbackID != primaryID,
              var fallback = profiles.first(where: { $0.id == fallbackID }) else { return nil }
        if let customModel = routingConfig.fallbackModelID?.trimmingCharacters(in: .whitespacesAndNewlines), !customModel.isEmpty {
            fallback.selectedModelID = customModel
        }
        return fallback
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
            let args = ["relativePath": "Source/Sources/AtlasCore/AtlasConfig.swift", "newContent": "embedDebugSymbolsBlob = false"]
            if await evaluateMutatingWorkflowPolicy(toolName: "workbench.apply_source_edit", arguments: args, workspace: workspace, activity: activity) {
                await applyProposedAtlasFix(workspace: workspace, inspector: inspector)
            }
            return true
        }
        if lower.contains("restore") || lower.contains("revert") || lower.contains("استعادة") {
            let args = ["checkpointID": inspector.checkpoints.first?.id ?? "latest"]
            if await evaluateMutatingWorkflowPolicy(toolName: "workbench.restore_checkpoint", arguments: args, workspace: workspace, activity: activity) {
                await restoreLastCheckpoint(workspace: workspace, inspector: inspector)
            }
            return true
        }
        if lower.contains("create checkpoint") || lower.contains("نقطة") {
            if await evaluateMutatingWorkflowPolicy(toolName: "workbench.create_checkpoint", arguments: ["label": "Chat Checkpoint"], workspace: workspace, activity: activity) {
                await inspector.createCheckpoint(label: "Chat Checkpoint")
                await streamAndCommitReply(markdown: inspector.lastStatusMessage ?? "Created verified checkpoint of `Source/`.", cards: [])
            }
            return true
        }
        if (lower.contains("export") && lower.contains("report")) || lower.contains("تقرير") {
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
        guard let layout = workspace.activeLayout(), let tool = orchestrator.executor.registry.tool(named: toolName) else { return false }
        let scope = TaskAuthorizationScope(taskID: "workflow-gate-\(UUID().uuidString.lowercased().prefix(8))", projectID: layout.projectID, mode: selectedMode, allowNetwork: false)
        let decision = PermissionPolicyEngine.evaluate(tool: tool, arguments: arguments, scope: scope, projectNetworkOptOut: workspace.activeProject?.networkOptOut ?? false)
        switch decision {
        case .allowed:
            return true
        case .requiresUserApproval(let reason, let expandedAction):
            let approved = await activity.requestApproval(for: PendingApprovalPrompt(toolName: tool.name, reason: reason, expandedAction: expandedAction, mode: selectedMode))
            if !approved {
                await streamAndCommitReply(markdown: "Action `\(tool.name)` was denied by user approval prompt. No workspace files were modified.", cards: [])
            }
            return approved
        case .denied(let err):
            await streamAndCommitReply(markdown: "### Blocked by \(selectedMode.displayName) Mode Policy (`\(err.code)`)\n\n\(err.message)\n\n\(err.nextAction ?? "")", cards: [])
            return false
        }
    }
}
