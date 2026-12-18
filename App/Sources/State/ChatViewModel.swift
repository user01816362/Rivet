import Foundation
import Observation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetWorkbench

/// Manages per-project conversation state, live `AgentTurnOrchestrator` execution across
/// offline deterministic routing, Apple on-device Foundation Models, and cloud/local BYOK SSE,
/// off-main Store 3 context budgeting, debounced session persistence, structured context chips,
/// and live `VoiceDictationController` drafts.
@MainActor
@Observable
final class ChatViewModel {
    var messages: [ChatMessage] = []
    var composerText: String = ""
    var queuedFollowUps: [String] = []
    var attachedPaths: [String] = []
    var contextChips: [AttachedContextChip] = []
    var selectedContextExcerpt: String?

    var isGenerating: Bool = false
    var isJobRunning: Bool = false
    var liveStreamingMarkdown: String = ""
    var liveStreamingBlocks: [MarkdownBlock] = []
    var liveToolActivityNote: String?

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

    /// Editable voice dictation state — NEVER auto-sends without explicit user Send action.
    var isDictating: Bool = false
    var dictationDraft: String = ""
    var dictationStatusNote: String?

    var apiKeyStatusByProvider: [ProviderID: Bool] = [:]
    var lastError: String?

    @ObservationIgnored let syntaxCache = SyntaxHighlightCache()
    @ObservationIgnored let keychainVault = SystemKeychainVault()
    @ObservationIgnored let keychainService = "app.rivet.ios.providers"
    @ObservationIgnored let contextEngine = ContextBudgetEngine()
    @ObservationIgnored let orchestrator = AgentTurnOrchestrator()
    @ObservationIgnored let voiceDictation = VoiceDictationController()

    @ObservationIgnored var appBridge: (any RivetAppControlBridge)?
    @ObservationIgnored var boundProjectID: String?
    @ObservationIgnored var boundLayout: ProjectWorkspaceLayout?
    @ObservationIgnored var journalFacts: [TaskFactRecord] = []
    @ObservationIgnored var totalInputTokensAccumulated: Int = 0
    @ObservationIgnored var totalOutputTokensAccumulated: Int = 0
    @ObservationIgnored var pendingBranchParentID: String?
    @ObservationIgnored var lastFailedPrompt: String?
    @ObservationIgnored var previousTurnProvider: ProviderID?
    @ObservationIgnored var activeGenerationTask: Task<String?, Never>?
    @ObservationIgnored var activeJobTask: Task<Void, Never>?
    @ObservationIgnored var activeTurnCancellation: AgentTurnCancellationController?
    @ObservationIgnored var persistDebounceTask: Task<Void, Never>?
    @ObservationIgnored var budgetTask: Task<Void, Never>?
    @ObservationIgnored var budgetGeneration: UInt64 = 0
    @ObservationIgnored var apiKeyProbeTask: Task<Void, Never>?
    @ObservationIgnored var apiKeyProbeGeneration: UInt64 = 0

    init() {
        refreshAPIKeyStatuses()
    }

    /// Attaches the live host UI control bridge so `AgentTurnOrchestrator` tools & approvals operate live.
    func attachAppBridge(_ bridge: any RivetAppControlBridge) {
        self.appBridge = bridge
    }

    // MARK: - Session Persistence (Debounced & Off-@MainActor)

    /// Loads saved transcript, draft, queued follow-ups, and provider settings for `projectID`.
    func loadSession(for projectID: String, layout: ProjectWorkspaceLayout) async {
        persistSession(immediate: true)
        stopVoiceDictation()
        boundProjectID = projectID
        boundLayout = layout
        lastError = nil
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        liveToolActivityNote = nil
        pendingBranchParentID = nil
        contextChips = []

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

    /// Persists the active project's transcript, drafts, and settings to `Sessions/chat-session.json`
    /// off `@MainActor` with 300ms debouncing (or immediately on project switch / backgrounding).
    func persistSession(immediate: Bool = false) {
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
        let destinationURL = layout.url(for: .sessions).appendingPathComponent("chat-session.json", isDirectory: false)
        persistDebounceTask?.cancel()

        if immediate {
            persistDebounceTask = nil
            Task.detached(priority: .utility) {
                try? Self.writePersistedSession(snapshot, to: destinationURL)
            }
            return
        }

        persistDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let writeError = await Task.detached(priority: .utility) { () -> String? in
                do {
                    try Self.writePersistedSession(snapshot, to: destinationURL)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let writeError {
                self?.lastError = writeError
            }
        }
    }

    // MARK: - Provider, Model & Effort Selection

    func selectedDeployment() -> ModelDeploymentRecord {
        if let exact = ProviderCatalog.referenceDeployments.first(where: { $0.id == selectedDeploymentID }) {
            return exact
        }
        if let byProvider = ProviderCatalog.referenceDeployments.first(where: { $0.provider == selectedProvider }) {
            return byProvider
        }
        return ProviderCatalog.appleOnDevice
    }

    func selectDeployment(_ deployment: ModelDeploymentRecord) {
        selectedDeploymentID = deployment.id
        selectedProvider = deployment.provider
        clampSelectedEffortToDeployment()
        recomputeContextBudget()
        persistSession()
    }

    func visibleEffortsForSelectedModel() -> [ReasoningEffort] {
        ProviderCatalog.visibleEffortChoices(for: selectedDeployment())
    }

    func refreshLocalModelStatus() {
        localModelStatus = AppleOnDeviceAvailability.currentStatus()
    }

    // MARK: - Stop Controls (Generation Only vs. Full Job)

    func stopGeneration(activity: ActivityViewModel) async {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        if let controller = activeTurnCancellation {
            await controller.stopGeneration()
        }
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
        liveToolActivityNote = nil
        await activity.stopGenerationOnly()
        recomputeContextBudget()
        persistSession()
    }

    func stopJob(activity: ActivityViewModel) async {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        activeJobTask?.cancel()
        activeJobTask = nil
        if let controller = activeTurnCancellation {
            await controller.stopJob()
            activeTurnCancellation = nil
        }
        isGenerating = false
        isJobRunning = false
        queuedFollowUps.removeAll()
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        liveToolActivityNote = nil
        await activity.stopActiveJob()
        recomputeContextBudget()
        persistSession(immediate: true)
    }

    // MARK: - Off-Main Context Budget Computation

    /// Recomputes Store 3 (`OutgoingContextPayload`) off `@MainActor` without mutating Store 1 or Store 2.
    func recomputeContextBudget() {
        budgetTask?.cancel()
        budgetGeneration &+= 1
        let generation = budgetGeneration

        let conversationID = boundProjectID ?? "local"
        let request = ContextBuildRequest(
            transcript: ChatTranscriptStore(conversationID: conversationID, messages: messages),
            journal: TaskJournalStore(conversationID: conversationID, facts: journalFacts),
            deployment: selectedDeployment(),
            systemInstructions: AgentTurnRequest.defaultSystemInstructions,
            reasoningEffort: selectedEffort,
            previousProvider: previousTurnProvider,
            priorConversationInputTokens: totalInputTokensAccumulated,
            priorConversationOutputTokens: totalOutputTokensAccumulated
        )
        let engine = contextEngine

        budgetTask = Task { @MainActor [weak self] in
            let payload = await Task.detached(priority: .utility) { () -> OutgoingContextPayload? in
                guard !Task.isCancelled else { return nil }
                return try? engine.buildOutgoingContext(for: request)
            }.value
            guard let self, !Task.isCancelled, self.budgetGeneration == generation, let payload else { return }
            self.usageSnapshot = payload.usage
            self.retainedContextReport = payload.retainedReport
        }
    }

    func clampSelectedEffortToDeployment() {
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

    private nonisolated static func writePersistedSession(_ snapshot: PersistedChatSession, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: [.atomic])
    }
}
