import Foundation
import Observation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetWorkbench

/// Manages per-project conversation state, streaming Markdown rendering, 3-store context budgeting,
/// provider/effort selection, Keychain API key storage, editable voice dictation drafts, and
/// deterministic offline execution of Rivet analysis & workbench workflows.
@MainActor
@Observable
final class ChatViewModel {
    var messages: [ChatMessage] = []
    var composerText: String = ""
    var queuedFollowUps: [String] = []
    var attachedPaths: [String] = []
    var selectedContextExcerpt: String?

    var isGenerating: Bool = false
    var isJobRunning: Bool = false
    var liveStreamingMarkdown: String = ""
    var liveStreamingBlocks: [MarkdownBlock] = []

    var selectedMode: AgentMode = .inspect
    var selectedProvider: ProviderID = .appleOnDevice
    var selectedDeploymentID: String = ProviderCatalog.appleOnDevice.id
    var selectedEffort: ReasoningEffort = .auto
    var localModelStatus: LocalModelAvailabilityStatus = AppleOnDeviceAvailability.currentStatus()

    var usageSnapshot: TokenUsageSnapshot = TokenUsageSnapshot(
        activeContextTokens: 0,
        perTurnInputTokens: 0,
        perTurnOutputTokens: 0,
        totalConversationInputTokens: 0,
        totalConversationOutputTokens: 0,
        contextWindowLimit: nil,
        isEstimated: true
    )
    var retainedContextReport: RetainedContextReport?
    var threadSearchQuery: String = ""
    var scrollAnchorMessageID: String?

    /// Editable voice dictation transcript — NEVER auto-sends without explicit user Send action.
    var isDictating: Bool = false
    var dictationDraft: String = ""
    var dictationStatusNote: String?

    var apiKeyStatusByProvider: [ProviderID: Bool] = [:]
    var lastError: String?

    @ObservationIgnored let syntaxCache = SyntaxHighlightCache()
    @ObservationIgnored let keychainVault = SystemKeychainVault()
    @ObservationIgnored let keychainService = "app.rivet.ios.providers"
    @ObservationIgnored let contextEngine = ContextBudgetEngine()

    @ObservationIgnored var boundProjectID: String?
    @ObservationIgnored var boundLayout: ProjectWorkspaceLayout?
    @ObservationIgnored var journalFacts: [TaskFactRecord] = []
    @ObservationIgnored var totalInputTokensAccumulated: Int = 0
    @ObservationIgnored var totalOutputTokensAccumulated: Int = 0
    @ObservationIgnored var pendingBranchParentID: String?
    @ObservationIgnored var lastFailedPrompt: String?
    @ObservationIgnored var activeGenerationTask: Task<String?, Never>?
    @ObservationIgnored var activeJobTask: Task<Void, Never>?

    init() {
        refreshAPIKeyStatuses()
    }

    // MARK: - Session Persistence

    /// Loads saved transcript, draft, queued follow-ups, and provider settings for `projectID`.
    func loadSession(for projectID: String, layout: ProjectWorkspaceLayout) async {
        persistSession()
        boundProjectID = projectID
        boundLayout = layout
        lastError = nil
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        pendingBranchParentID = nil

        let loaded = await Task.detached(priority: .userInitiated) {
            Self.readPersistedSession(in: layout)
        }.value

        if let session = loaded {
            messages = session.messages
            composerText = session.composerDraft
            queuedFollowUps = session.queuedFollowUps
            attachedPaths = session.attachedPaths
            selectedMode = session.selectedMode
            selectedProvider = session.selectedProvider
            selectedDeploymentID = session.selectedDeploymentID
            selectedEffort = session.selectedEffort
            journalFacts = session.journalFacts
            totalInputTokensAccumulated = session.totalInputTokens
            totalOutputTokensAccumulated = session.totalOutputTokens
            scrollAnchorMessageID = session.scrollAnchorMessageID ?? session.messages.last?.id
        } else {
            messages = []
            composerText = ""
            queuedFollowUps = []
            attachedPaths = []
            selectedMode = .inspect
            selectedProvider = .appleOnDevice
            selectedDeploymentID = ProviderCatalog.appleOnDevice.id
            selectedEffort = .auto
            journalFacts = []
            totalInputTokensAccumulated = 0
            totalOutputTokensAccumulated = 0
            scrollAnchorMessageID = nil
        }

        clampSelectedEffortToDeployment()
        refreshLocalModelStatus()
        refreshAPIKeyStatuses()
        recomputeContextBudget()
    }

    /// Atomically persists the active project's transcript, drafts, and settings to `Sessions/chat-session.json`.
    func persistSession() {
        guard let projectID = boundProjectID, let layout = boundLayout else { return }
        let snapshot = PersistedChatSession(
            projectID: projectID,
            messages: messages,
            composerDraft: composerText,
            queuedFollowUps: queuedFollowUps,
            attachedPaths: attachedPaths,
            selectedMode: selectedMode,
            selectedProvider: selectedProvider,
            selectedDeploymentID: selectedDeploymentID,
            selectedEffort: selectedEffort,
            journalFacts: journalFacts,
            totalInputTokens: totalInputTokensAccumulated,
            totalOutputTokens: totalOutputTokensAccumulated,
            scrollAnchorMessageID: scrollAnchorMessageID,
            updatedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        )
        let url = layout.url(for: .sessions).appendingPathComponent("chat-session.json", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: [.atomic])
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Provider, Model, Effort & Keychain Credentials

    /// Returns the active `ModelDeploymentRecord` from `ProviderCatalog.referenceDeployments`.
    func selectedDeployment() -> ModelDeploymentRecord {
        if let exact = ProviderCatalog.referenceDeployments.first(where: { $0.id == selectedDeploymentID }) {
            return exact
        }
        if let byProvider = ProviderCatalog.referenceDeployments.first(where: { $0.provider == selectedProvider }) {
            return byProvider
        }
        return ProviderCatalog.appleOnDevice
    }

    /// Selects a deployment record and clamps `selectedEffort` to a supported effort choice.
    func selectDeployment(_ deployment: ModelDeploymentRecord) {
        selectedDeploymentID = deployment.id
        selectedProvider = deployment.provider
        clampSelectedEffortToDeployment()
        recomputeContextBudget()
        persistSession()
    }

    /// Returns only the reasoning effort choices supported by the currently selected deployment.
    func visibleEffortsForSelectedModel() -> [ReasoningEffort] {
        ProviderCatalog.visibleEffortChoices(for: selectedDeployment())
    }

    /// Re-probes Apple's on-device Foundation Models runtime availability honestly.
    func refreshLocalModelStatus() {
        localModelStatus = AppleOnDeviceAvailability.currentStatus()
    }

    /// Stores a provider API key strictly in host Keychain (never copied into workspaces or guest OS).
    func saveAPIKey(_ key: String, for provider: ProviderID) {
        guard provider != .appleOnDevice else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            removeAPIKey(for: provider)
            return
        }
        do {
            try keychainVault.setSecretString(
                trimmed,
                service: keychainService,
                account: "provider.\(provider.rawValue)"
            )
            let pinnedStore = HostPinnedCredentialStore(vault: keychainVault, service: keychainService)
            for deployment in ProviderCatalog.referenceDeployments where deployment.provider == provider {
                if deployment.endpointURL != nil {
                    try? pinnedStore.storeAPIKey(trimmed, for: deployment)
                }
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refreshAPIKeyStatuses()
    }

    /// Deletes a provider API key from host Keychain.
    func removeAPIKey(for provider: ProviderID) {
        guard provider != .appleOnDevice else { return }
        do {
            try keychainVault.deleteSecret(
                service: keychainService,
                account: "provider.\(provider.rawValue)"
            )
            let pinnedStore = HostPinnedCredentialStore(vault: keychainVault, service: keychainService)
            for deployment in ProviderCatalog.referenceDeployments where deployment.provider == provider {
                try? pinnedStore.deleteAPIKey(for: deployment)
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refreshAPIKeyStatuses()
    }

    /// Refreshes which remote providers have a non-empty credential stored in Keychain.
    func refreshAPIKeyStatuses() {
        var statuses: [ProviderID: Bool] = [:]
        for provider in ProviderID.allCases {
            if provider == .appleOnDevice {
                statuses[provider] = false
                continue
            }
            let stored = try? keychainVault.getSecretString(
                service: keychainService,
                account: "provider.\(provider.rawValue)"
            )
            statuses[provider] = (stored?.isEmpty == false)
        }
        apiKeyStatusByProvider = statuses
    }

    // MARK: - Branching, Dictation, Redacted Export & Fresh Thread

    /// Branches the conversation cleanly from `messageID`, placing `newText` in the composer ready to run.
    func editAndBranch(from messageID: String, newText: String) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let prefixMessages = Array(messages[..<index])
        messages = prefixMessages
        pendingBranchParentID = messageID
        composerText = newText
        scrollAnchorMessageID = prefixMessages.last?.id
        recomputeContextBudget()
        persistSession()
    }

    /// Copies the editable voice dictation transcript into the composer without auto-sending.
    func applyDictationDraftToComposer() {
        let trimmed = dictationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                composerText = trimmed
            } else {
                composerText = "\(composerText) \(trimmed)"
            }
        }
        dictationDraft = ""
        isDictating = false
        dictationStatusNote = "Dictation added to composer — review and tap Send when ready."
        persistSession()
    }

    /// Discards the active dictation draft cleanly.
    func cancelDictation() {
        dictationDraft = ""
        isDictating = false
        dictationStatusNote = nil
    }

    /// Exports the current conversation transcript as Markdown with all secrets scrubbed via `SecretRedactor`.
    func exportRedactedTranscript() -> String {
        var lines: [String] = ["# Rivet Conversation Transcript", ""]
        for message in messages {
            let roleLabel = message.role.rawValue.capitalized
            lines.append("## \(roleLabel)")
            lines.append(message.text)
            if !message.inlineCards.isEmpty {
                for card in message.inlineCards {
                    lines.append("- [\(card.kind.rawValue)] **\(card.title)**: \(card.summary)")
                }
            }
            lines.append("")
        }
        return SecretRedactor.redact(lines.joined(separator: "\n")).redacted
    }

    /// Clears only the current chat thread while preserving project files, originals, checkpoints, and reports.
    func startFreshConversation() {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        isGenerating = false
        messages = []
        queuedFollowUps = []
        attachedPaths = []
        selectedContextExcerpt = nil
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        journalFacts = []
        totalInputTokensAccumulated = 0
        totalOutputTokensAccumulated = 0
        retainedContextReport = nil
        scrollAnchorMessageID = nil
        pendingBranchParentID = nil
        lastFailedPrompt = nil
        recomputeContextBudget()
        persistSession()
    }

    // MARK: - Stop Controls

    /// Halts response text streaming only while keeping any running deterministic background job alive.
    func stopGeneration(activity: ActivityViewModel) async {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        isGenerating = false

        let partial = liveStreamingMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if !partial.isEmpty {
            let interrupted = ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .assistant,
                text: partial,
                createdAt: Date(),
                isInterrupted: true,
                turnIndex: messages.count
            )
            messages.append(interrupted)
            scrollAnchorMessageID = interrupted.id
        }
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        await activity.stopGenerationOnly()
        recomputeContextBudget()
        persistSession()
    }

    /// Halts both response generation and active deterministic jobs, releasing task reservations.
    func stopJob(activity: ActivityViewModel) async {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        activeJobTask?.cancel()
        activeJobTask = nil
        isGenerating = false
        isJobRunning = false
        queuedFollowUps.removeAll()
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        await activity.stopActiveJob()
        recomputeContextBudget()
        persistSession()
    }

    // MARK: - Context Budget Computation

    /// Recomputes Store 3 (`OutgoingContextPayload`) usage snapshot and `RetainedContextReport`
    /// without mutating Store 1 (`messages`) or Store 2 (`journalFacts`).
    func recomputeContextBudget() {
        let conversationID = boundProjectID ?? "local"
        let transcript = ChatTranscriptStore(conversationID: conversationID, messages: messages)
        let journal = TaskJournalStore(conversationID: conversationID, facts: journalFacts)
        let deployment = selectedDeployment()

        let request = ContextBuildRequest(
            transcript: transcript,
            journal: journal,
            deployment: deployment,
            systemInstructions: "Rivet local reverse-engineering and development studio.",
            reasoningEffort: selectedEffort,
            priorConversationInputTokens: totalInputTokensAccumulated,
            priorConversationOutputTokens: totalOutputTokensAccumulated
        )
        if let payload = try? contextEngine.buildOutgoingContext(for: request) {
            usageSnapshot = payload.usage
            retainedContextReport = payload.retainedReport
        }
    }

    private func clampSelectedEffortToDeployment() {
        let supported = visibleEffortsForSelectedModel()
        if !supported.contains(selectedEffort) {
            selectedEffort = supported.first ?? .auto
        }
    }

    private nonisolated static func readPersistedSession(in layout: ProjectWorkspaceLayout) -> PersistedChatSession? {
        let url = layout.url(for: .sessions).appendingPathComponent("chat-session.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersistedChatSession.self, from: data)
    }
}
