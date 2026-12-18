import Foundation
import RivetCore

/// Parameters for building a filtered, budget-checked `OutgoingContextPayload` from Stores 1 & 2.
public struct ContextBuildRequest: Sendable {
    public let transcript: ChatTranscriptStore
    public let journal: TaskJournalStore
    public let deployment: ModelDeploymentRecord
    public let systemInstructions: String
    public let toolSchemasJSON: [String]
    public let expectedToolResultTokens: Int
    public let requestedOutputTokens: Int?
    public let reasoningEffort: ReasoningEffort
    public let reasoningCountedInsideOutputLimit: Bool
    public let previousProvider: ProviderID?
    public let priorConversationInputTokens: Int
    public let priorConversationOutputTokens: Int
    public let targetUtilizationRatio: Double

    public init(
        transcript: ChatTranscriptStore,
        journal: TaskJournalStore,
        deployment: ModelDeploymentRecord,
        systemInstructions: String,
        toolSchemasJSON: [String] = [],
        expectedToolResultTokens: Int = 0,
        requestedOutputTokens: Int? = nil,
        reasoningEffort: ReasoningEffort = .auto,
        reasoningCountedInsideOutputLimit: Bool = true,
        previousProvider: ProviderID? = nil,
        priorConversationInputTokens: Int = 0,
        priorConversationOutputTokens: Int = 0,
        targetUtilizationRatio: Double = 0.80
    ) {
        self.transcript = transcript
        self.journal = journal
        self.deployment = deployment
        self.systemInstructions = systemInstructions
        self.toolSchemasJSON = toolSchemasJSON
        self.expectedToolResultTokens = max(0, expectedToolResultTokens)
        self.requestedOutputTokens = requestedOutputTokens
        self.reasoningEffort = reasoningEffort
        self.reasoningCountedInsideOutputLimit = reasoningCountedInsideOutputLimit
        self.previousProvider = previousProvider
        self.priorConversationInputTokens = max(0, priorConversationInputTokens)
        self.priorConversationOutputTokens = max(0, priorConversationOutputTokens)
        self.targetUtilizationRatio = targetUtilizationRatio.isFinite
            ? min(0.95, max(0.10, targetUtilizationRatio))
            : 0.80
    }
}

/// 3-store, Arabic-aware context budget and compaction engine.
///
/// Guarantees:
/// - Never mutates `ChatTranscriptStore` or `TaskJournalStore`.
/// - Keeps tool-call + tool-result pairs strictly atomic (zero orphan tool results).
/// - Rechecks final serialized request including very short conversations with huge attachments.
/// - Performs at most 1 reduction pass on overflow before returning `.overflowRequiresUserAction`.
/// - Never retries side effects during compaction (`sideEffectsRetried == false`).
public struct ContextBudgetEngine: Sendable {
    /// Byte threshold above which diagnostic logs / build reports are substituted with compact references.
    public let largeLogByteThreshold: Int

    public init(largeLogByteThreshold: Int = 4_096) {
        self.largeLogByteThreshold = max(512, largeLogByteThreshold)
    }

    public func estimateTokens(for text: String) -> Int {
        ContextTokenEstimator.estimateTokens(for: text)
    }

    public func estimateTokens(for attachment: ChatAttachment) -> Int {
        ContextTokenEstimator.estimateTokens(for: attachment)
    }

    public func estimateTokens(forToolSchemasJSON schemas: [String]) -> Int {
        ContextTokenEstimator.estimateTokens(forToolSchemasJSON: schemas)
    }

    /// Builds Store 3 (`OutgoingContextPayload`) from immutable Stores 1 & 2.
    public func buildOutgoingContext(for request: ContextBuildRequest) throws -> OutgoingContextPayload {
        guard request.transcript.accountScopeID == request.journal.accountScopeID else {
            throw RivetChatError.accountScopeMismatch(
                expectedScope: request.journal.accountScopeID,
                actualScope: request.transcript.accountScopeID
            )
        }

        if let previousProvider = request.previousProvider, previousProvider != request.deployment.provider {
            return try buildPortableHandoff(
                transcript: request.transcript,
                journal: request.journal,
                targetDeployment: request.deployment,
                systemInstructions: request.systemInstructions,
                toolSchemasJSON: request.toolSchemasJSON,
                expectedToolResultTokens: request.expectedToolResultTokens,
                requestedOutputTokens: request.requestedOutputTokens,
                reasoningEffort: request.reasoningEffort,
                reasoningCountedInsideOutputLimit: request.reasoningCountedInsideOutputLimit,
                priorConversationInputTokens: request.priorConversationInputTokens,
                priorConversationOutputTokens: request.priorConversationOutputTokens
            )
        }

        return assembleContext(
            request: request,
            stripOpaqueContinuationState: false,
            portableFactsOnly: false,
            forceRedactSecrets: !request.deployment.isLocal,
            requiresUploadReconfirmation: false,
            invalidatedAuthorizationIDs: []
        )
    }

    /// Builds a fresh portable handoff for a provider switch:
    /// strips incompatible opaque provider state, keeps only portable task journal facts,
    /// redacts secrets via `SecretRedactor`, invalidates pending authorizations, and
    /// requires explicit upload reconfirmation before leaving the device.
    public func buildPortableHandoff(
        transcript: ChatTranscriptStore,
        journal: TaskJournalStore,
        targetDeployment: ModelDeploymentRecord,
        systemInstructions: String,
        toolSchemasJSON: [String] = [],
        expectedToolResultTokens: Int = 0,
        requestedOutputTokens: Int? = nil,
        reasoningEffort: ReasoningEffort = .auto,
        reasoningCountedInsideOutputLimit: Bool = true,
        priorConversationInputTokens: Int = 0,
        priorConversationOutputTokens: Int = 0
    ) throws -> OutgoingContextPayload {
        guard transcript.accountScopeID == journal.accountScopeID else {
            throw RivetChatError.accountScopeMismatch(
                expectedScope: journal.accountScopeID,
                actualScope: transcript.accountScopeID
            )
        }

        let request = ContextBuildRequest(
            transcript: transcript,
            journal: journal,
            deployment: targetDeployment,
            systemInstructions: systemInstructions,
            toolSchemasJSON: toolSchemasJSON,
            expectedToolResultTokens: expectedToolResultTokens,
            requestedOutputTokens: requestedOutputTokens,
            reasoningEffort: reasoningEffort,
            reasoningCountedInsideOutputLimit: reasoningCountedInsideOutputLimit,
            previousProvider: nil,
            priorConversationInputTokens: priorConversationInputTokens,
            priorConversationOutputTokens: priorConversationOutputTokens
        )

        return assembleContext(
            request: request,
            stripOpaqueContinuationState: true,
            portableFactsOnly: true,
            forceRedactSecrets: true,
            requiresUploadReconfirmation: !targetDeployment.isLocal,
            invalidatedAuthorizationIDs: journal.activeAuthorizationIDs
        )
    }

    // MARK: - Assembly & Compaction

    private func assembleContext(
        request: ContextBuildRequest,
        stripOpaqueContinuationState: Bool,
        portableFactsOnly: Bool,
        forceRedactSecrets: Bool,
        requiresUploadReconfirmation: Bool,
        invalidatedAuthorizationIDs: [String]
    ) -> OutgoingContextPayload {
        var headerRedactions = 0

        func sanitizeHeader(_ text: String) -> String {
            guard forceRedactSecrets else { return text }
            let res = SecretRedactor.redact(text)
            headerRedactions += res.redactionCount
            return res.redacted
        }

        let sanitizedSystem = sanitizeHeader(request.systemInstructions)
        let activeFacts = portableFactsOnly
            ? request.journal.facts.filter(\.isPortableAcrossProviders)
            : request.journal.facts

        let retainedFactLines = activeFacts.map { fact in
            let summary = sanitizeHeader(fact.summary)
            let evidence = fact.evidenceIDs.isEmpty ? "" : " [evidence: \(fact.evidenceIDs.joined(separator: ", "))]"
            return "- [\(fact.category.rawValue)] \(summary)\(evidence)"
        }

        let retainedEvidenceIDs = ContextCompactionPipeline.orderedUnique(
            activeFacts.flatMap(\.evidenceIDs)
                + request.transcript.messages.flatMap { msg in
                    msg.attachments.compactMap(\.evidenceID)
                        + msg.inlineCards.compactMap(\.evidenceID)
                        + msg.toolResults.compactMap(\.evidenceID)
                }
        )

        let journalBlockText = retainedFactLines.isEmpty
            ? ""
            : "[Verified Task Journal — Read-Only]\n" + retainedFactLines.joined(separator: "\n")

        let effectiveSystem = journalBlockText.isEmpty
            ? sanitizedSystem
            : (sanitizedSystem.isEmpty ? journalBlockText : "\(sanitizedSystem)\n\n\(journalBlockText)")

        // Step 0: Resolve deployment limits cleanly (nil => Unknown).
        let reservedOutput = resolvedOutputReserve(
            requested: request.requestedOutputTokens,
            deployment: request.deployment
        )
        let reasoningReserve = ContextTokenEstimator.estimateReasoningReserve(
            effort: request.reasoningEffort,
            countedInsideOutputLimit: request.reasoningCountedInsideOutputLimit
        )
        let availableInputLimit: Int? = request.deployment.contextWindowTokens.map { window in
            max(0, window - reservedOutput - reasoningReserve)
        }
        let compactionTarget: Int? = availableInputLimit.map { limit in
            Int(Double(limit) * request.targetUtilizationRatio)
        }

        // Step 1: Deduplicate stale diagnostics & build atomic turn/tool-pair units.
        var omittedRanges: [OmittedTurnRange] = []
        var retrievalLinks: [String] = []
        let dedupedMessages = ContextCompactionPipeline.deduplicateStaleDiagnostics(
            messages: request.transcript.messages,
            conversationID: request.transcript.conversationID,
            omittedRanges: &omittedRanges,
            retrievalLinks: &retrievalLinks
        )
        let atomicUnits = ContextCompactionPipeline.buildAtomicTurnUnits(from: dedupedMessages)

        let toolSchemaTokens = request.deployment.supportsTools
            ? ContextTokenEstimator.estimateTokens(forToolSchemasJSON: request.toolSchemasJSON)
            : 0
        let systemTokens = ContextTokenEstimator.estimateTokens(for: sanitizedSystem)
        let journalTokens = ContextTokenEstimator.estimateTokens(for: journalBlockText)

        func runProjection(
            selectedIndices: [Int],
            compacted: [ContextCompactionPipeline.AtomicTurnUnit],
            substituteAllLogs: Bool
        ) -> (output: ContextCompactionPipeline.ProjectionOutput, breakdown: BudgetBreakdown) {
            let output = ContextCompactionPipeline.project(
                units: atomicUnits,
                selectedIndices: selectedIndices,
                compactedUnits: compacted,
                targetProvider: request.deployment.provider,
                stripOpaque: stripOpaqueContinuationState,
                substituteAllLargeLogs: substituteAllLogs,
                largeLogByteThreshold: largeLogByteThreshold,
                forceRedactSecrets: forceRedactSecrets
            )

            var historyTokens = 0
            var attachmentTokens = 0
            for msg in output.messages {
                let est = ContextTokenEstimator.estimateTokens(for: msg)
                historyTokens = ContextCompactionPipeline.saturatingAdd(historyTokens, est.messageTokens)
                attachmentTokens = ContextCompactionPipeline.saturatingAdd(attachmentTokens, est.attachmentTokens)
            }

            var total = systemTokens
            total = ContextCompactionPipeline.saturatingAdd(total, journalTokens)
            total = ContextCompactionPipeline.saturatingAdd(total, toolSchemaTokens)
            total = ContextCompactionPipeline.saturatingAdd(total, historyTokens)
            total = ContextCompactionPipeline.saturatingAdd(total, attachmentTokens)
            total = ContextCompactionPipeline.saturatingAdd(total, request.expectedToolResultTokens)

            let breakdown = BudgetBreakdown(
                systemInstructionTokens: systemTokens,
                toolSchemaTokens: toolSchemaTokens,
                taskJournalTokens: journalTokens,
                historyTokens: historyTokens,
                attachmentTokens: attachmentTokens,
                expectedToolResultTokens: request.expectedToolResultTokens,
                reservedOutputTokens: reservedOutput,
                reasoningBudgetTokens: reasoningReserve,
                totalRequestTokens: total,
                availableInputLimit: availableInputLimit,
                isEstimated: true
            )
            return (output, breakdown)
        }

        var keptIndices = Array(atomicUnits.indices)
        var compactedUnits: [ContextCompactionPipeline.AtomicTurnUnit] = []
        var aggressiveLogSubstitution = false
        var current = runProjection(selectedIndices: keptIndices, compacted: compactedUnits, substituteAllLogs: false)
        var wasCompacted = false

        // Step 2–3: O(N) compaction — precompute per-unit token costs ONCE from the initial projection
        // instead of re-redacting and re-estimating the entire remaining message list on every drop.
        if let target = compactionTarget,
           current.breakdown.totalRequestTokens > target,
           atomicUnits.count > 1 {
            let plan = ContextCompactionPipeline.selectCompactionPlan(
                atomicUnits: atomicUnits,
                projectedMessages: current.output.messages,
                initialTotalTokens: current.breakdown.totalRequestTokens,
                targetTokens: target
            )
            if plan.didCompact {
                keptIndices = plan.keptIndices
                compactedUnits = plan.compactedUnits
                wasCompacted = true
                current = runProjection(
                    selectedIndices: keptIndices,
                    compacted: compactedUnits,
                    substituteAllLogs: aggressiveLogSubstitution
                )
            }
        }

        // Step 4: Final serialized recheck — at most ONE stricter reduction pass before returning overflow.
        var finalStatus: ContextBuildStatus = wasCompacted ? .compacted(reductionPasses: 1) : .ready
        if let limit = availableInputLimit, current.breakdown.totalRequestTokens > limit {
            aggressiveLogSubstitution = true
            while keptIndices.count > 1 {
                let removedIdx = keptIndices.removeFirst()
                compactedUnits.append(atomicUnits[removedIdx])
            }
            wasCompacted = true
            current = runProjection(
                selectedIndices: keptIndices,
                compacted: compactedUnits,
                substituteAllLogs: aggressiveLogSubstitution
            )

            if current.breakdown.totalRequestTokens > limit {
                finalStatus = .overflowRequiresUserAction(
                    estimatedTokens: current.breakdown.totalRequestTokens,
                    limitTokens: limit,
                    suggestion: "Reduce or crop oversized attachments, select a smaller excerpt, or start a new branch."
                )
            } else {
                finalStatus = .compacted(reductionPasses: 1)
            }
        }

        for unit in compactedUnits {
            let anchor = "rivet://transcript/\(request.transcript.conversationID)/turns/\(unit.startTurnIndex)-\(unit.endTurnIndex)"
            omittedRanges.append(OmittedTurnRange(
                startTurnIndex: unit.startTurnIndex,
                endTurnIndex: unit.endTurnIndex,
                omittedMessageIDs: unit.messages.map(\.id),
                retrievalAnchor: anchor
            ))
            retrievalLinks.append(anchor)
        }
        retrievalLinks.append(contentsOf: current.output.retrievalLinks)

        let report = RetainedContextReport(
            retainedFacts: retainedFactLines,
            retainedEvidenceIDs: retainedEvidenceIDs,
            omittedTurnRanges: omittedRanges,
            substitutedLogReferences: ContextCompactionPipeline.orderedUnique(current.output.substitutedLogRefs),
            retrievalLinks: ContextCompactionPipeline.orderedUnique(retrievalLinks),
            handoffSummaryText: current.output.handoffSummary,
            wasCompacted: wasCompacted
        )

        let usage = TokenUsageSnapshot(
            activeContextTokens: current.breakdown.totalRequestTokens,
            perTurnInputTokens: current.breakdown.totalRequestTokens,
            perTurnOutputTokens: 0,
            totalConversationInputTokens: ContextCompactionPipeline.saturatingAdd(
                request.priorConversationInputTokens,
                current.breakdown.totalRequestTokens
            ),
            totalConversationOutputTokens: request.priorConversationOutputTokens,
            contextWindowLimit: request.deployment.contextWindowTokens,
            isEstimated: true
        )

        return OutgoingContextPayload(
            targetProvider: request.deployment.provider,
            modelID: request.deployment.exactModel,
            systemInstructions: effectiveSystem,
            messages: current.output.messages,
            breakdown: current.breakdown,
            usage: usage,
            retainedReport: report,
            status: finalStatus,
            redactionCount: headerRedactions + current.output.redactionCount,
            requiresUploadReconfirmation: requiresUploadReconfirmation,
            invalidatedAuthorizationIDs: invalidatedAuthorizationIDs,
            sideEffectsRetried: false
        )
    }

    private func resolvedOutputReserve(requested: Int?, deployment: ModelDeploymentRecord) -> Int {
        let modelMax = deployment.maxOutputTokens ?? 4_096
        if let requested, requested > 0 {
            return min(requested, modelMax)
        }
        return min(2_048, modelMax)
    }
}
