import Foundation
import RivetCore
import Testing
@testable import RivetChat

@Suite("Provider Catalog, Effort Mapping, Opaque Signatures & Host Pinning")
struct ProviderCatalogAndEffortTests {
    @Test("Every reference deployment maps every supported effort distinctly and never aliases max to high")
    func distinctEffortMappingsAcrossAllDeployments() {
        for deployment in ProviderCatalog.referenceDeployments {
            #expect(ProviderCatalog.hasDistinctEffortMappings(for: deployment))

            let visible = ProviderCatalog.visibleEffortChoices(for: deployment)
            if visible.contains(.high) && visible.contains(.max) {
                let high = ProviderCatalog.mapEffort(.high, for: deployment)
                let max = ProviderCatalog.mapEffort(.max, for: deployment)
                #expect(high.effectiveEffort == .high)
                #expect(max.effectiveEffort == .max)
                #expect(high.wireValue != max.wireValue)
            }
        }

        // OpenAI Responses Extended: high -> "high", max -> "xhigh"
        let openAIHigh = ProviderCatalog.mapEffort(.high, for: ProviderCatalog.openAIResponsesExtended)
        let openAIMax = ProviderCatalog.mapEffort(.max, for: ProviderCatalog.openAIResponsesExtended)
        #expect(openAIHigh.wireValue == "high")
        #expect(openAIMax.wireValue == "xhigh")
        #expect(openAIHigh.wireKey == "reasoning.effort")

        // Anthropic Opus: high -> "high", max -> "max"
        let claudeHigh = ProviderCatalog.mapEffort(.high, for: ProviderCatalog.anthropicOpus)
        let claudeMax = ProviderCatalog.mapEffort(.max, for: ProviderCatalog.anthropicOpus)
        #expect(claudeHigh.wireValue == "high")
        #expect(claudeMax.wireValue == "max")
        #expect(claudeMax.wireKey == "output_config.effort")
        #expect(claudeMax.latencyAndCostNotice != nil)
    }

    @Test("Unsupported efforts are hidden and requesting them falls back transparently")
    func unsupportedEffortsHiddenAndTransparentFallback() {
        // Gemini Pro does not expose `.max`; requesting `.max` falls back to `.high` explicitly.
        let geminiChoices = ProviderCatalog.visibleEffortChoices(for: ProviderCatalog.geminiPro)
        #expect(!geminiChoices.contains(.max))

        let fallback = ProviderCatalog.mapEffort(.max, for: ProviderCatalog.geminiPro)
        #expect(fallback.requestedEffort == .max)
        #expect(fallback.effectiveEffort == .high)
        #expect(fallback.fellBack == true)
        #expect(fallback.wireValue == "HIGH")

        // Custom conservative endpoint hides everything except `.auto`.
        let customChoices = ProviderCatalog.visibleEffortChoices(for: ProviderCatalog.customEndpointConservative)
        #expect(customChoices == [.auto])
        let customFallback = ProviderCatalog.mapEffort(.high, for: ProviderCatalog.customEndpointConservative)
        #expect(customFallback.effectiveEffort == .auto)
        #expect(customFallback.fellBack == true)
        #expect(customFallback.wireValue == nil)
    }

    @Test("Anthropic configures effort independently from thinking and validates legacy budget")
    func anthropicIndependentEffortAndThinking() throws {
        let payload = makeSamplePayload(for: ProviderCatalog.anthropicOpus)
        let built = try ProviderRequestBuilder.buildRequest(
            payload: payload,
            deployment: ProviderCatalog.anthropicOpus,
            apiKey: "test-key",
            options: ProviderRequestOptions(
                reasoningEffort: .max,
                maxOutputTokens: 8_192,
                anthropicThinking: .adaptive
            )
        )

        let json = try #require(JSONSerialization.jsonObject(with: built.bodyJSON) as? [String: Any])
        let outputConfig = try #require(json["output_config"] as? [String: Any])
        let thinking = try #require(json["thinking"] as? [String: Any])
        #expect(outputConfig["effort"] as? String == "max")
        #expect(thinking["type"] as? String == "adaptive")
        #expect(built.headers["x-api-key"] == "test-key")

        // Reject invalid legacy budget_tokens >= max_tokens
        #expect(throws: RivetChatError.self) {
            _ = try ProviderRequestBuilder.buildRequest(
                payload: payload,
                deployment: ProviderCatalog.anthropicOpus,
                apiKey: "test-key",
                options: ProviderRequestOptions(
                    reasoningEffort: .high,
                    maxOutputTokens: 2_048,
                    anthropicThinking: .enabled(budgetTokens: 4_096)
                )
            )
        }
    }

    @Test("Gemini preserves opaque thought signatures verbatim in exact original order without UI exposure")
    func geminiPreservesOpaqueThoughtSignaturesInOrder() throws {
        let opaqueItems = [
            OpaqueProviderContinuationItem(provider: .gemini, kind: "gemini.thoughtSignature", payload: "sig-second", sequenceIndex: 2),
            OpaqueProviderContinuationItem(provider: .gemini, kind: "gemini.thoughtSignature", payload: "sig-first", sequenceIndex: 0),
            OpaqueProviderContinuationItem(provider: .gemini, kind: "gemini.thoughtSignature", payload: "sig-middle", sequenceIndex: 1)
        ]
        let payload = OutgoingContextPayload(
            targetProvider: .gemini,
            modelID: ProviderCatalog.geminiPro.exactModel,
            systemInstructions: "Analyze Mach-O",
            messages: [
                OutgoingContextMessage(sourceMessageID: "u1", role: .user, content: "Inspect Atlas"),
                OutgoingContextMessage(
                    sourceMessageID: "a1",
                    role: .assistant,
                    content: "Atlas is arm64.",
                    opaqueContinuationItems: opaqueItems
                )
            ],
            breakdown: makeEmptyBreakdown(),
            usage: makeEmptyUsage(),
            retainedReport: makeEmptyReport(),
            status: .ready,
            redactionCount: 0,
            requiresUploadReconfirmation: false,
            invalidatedAuthorizationIDs: []
        )

        let built = try ProviderRequestBuilder.buildRequest(
            payload: payload,
            deployment: ProviderCatalog.geminiPro,
            apiKey: "gemini-key",
            options: ProviderRequestOptions(reasoningEffort: .high)
        )

        #expect(built.preservedOpaqueItemCount == 3)
        #expect(built.headers["x-goog-api-key"] == "gemini-key")
        #expect(!built.url.absoluteString.contains("gemini-key"))

        let json = try #require(JSONSerialization.jsonObject(with: built.bodyJSON) as? [String: Any])
        let contents = try #require(json["contents"] as? [[String: Any]])
        let modelTurn = try #require(contents.last)
        let parts = try #require(modelTurn["parts"] as? [[String: Any]])
        let extractedSignatures = parts.compactMap { $0["thoughtSignature"] as? String }
        #expect(extractedSignatures == ["sig-first", "sig-middle", "sig-second"])

        // Ensure signatures were NOT mixed into user-visible text part
        let textParts = parts.compactMap { $0["text"] as? String }
        #expect(textParts == ["Atlas is arm64."])

        let genConfig = try #require(json["generationConfig"] as? [String: Any])
        let thinkingConfig = try #require(genConfig["thinkingConfig"] as? [String: Any])
        #expect(thinkingConfig["thinkingLevel"] as? String == "HIGH")
    }

    @Test("Refuses cross-host credential forwarding and strips auth headers on cross-host redirects")
    func hostPinnedCredentialSecurity() throws {
        let vault = InMemoryKeychainVault()
        let store = HostPinnedCredentialStore(vault: vault)
        let deployment = ProviderCatalog.openAIResponses
        try store.storeAPIKey("sk-live-secret-key", for: deployment)

        // Exact pinned host succeeds
        let sameHostURL = try #require(URL(string: "https://api.openai.com/v1/responses"))
        #expect(try store.credentialForRequest(deployment: deployment, targetURL: sameHostURL) == "sk-live-secret-key")

        // Different host MUST fail with crossHostCredentialRefused
        let evilHostURL = try #require(URL(string: "https://evil.attacker.example/v1/responses"))
        #expect(throws: RivetChatError.crossHostCredentialRefused(
            expectedHost: "api.openai.com",
            actualHost: "evil.attacker.example"
        )) {
            _ = try store.credentialForRequest(deployment: deployment, targetURL: evilHostURL)
        }

        // Redirect credential policy rejects cross-host, port change, and HTTPS->HTTP downgrade
        let router = ModelProviderRouter(vault: vault)
        let downgradeURL = try #require(URL(string: "http://api.openai.com/v1/responses"))
        #expect(!RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: sameHostURL, to: evilHostURL))
        #expect(!RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: sameHostURL, to: downgradeURL))
        #expect(RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: sameHostURL, to: sameHostURL))

        let sanitized = router.sanitizeRedirectHeaders(
            ["Authorization": "Bearer sk-live-secret-key", "Content-Type": "application/json"],
            from: sameHostURL,
            to: evilHostURL
        )
        #expect(sanitized["Authorization"] == nil)
        #expect(sanitized["Content-Type"] == "application/json")
    }

    @Test("Apple on-device unavailability fails explicitly and never silently falls back to cloud")
    func appleOnDeviceNeverSilentlyFallsBackToCloud() throws {
        let vault = InMemoryKeychainVault()
        let store = HostPinnedCredentialStore(vault: vault)
        // Even if cloud credentials exist in Keychain, routing to appleOnDevice must NEVER route to cloud.
        try store.storeAPIKey("sk-cloud-key", for: ProviderCatalog.openAIResponses)

        let router = ModelProviderRouter(
            vault: vault,
            localAvailabilityProbe: {
                .unavailable(
                    reason: "Apple Intelligence model assets are not downloaded on this device.",
                    nextStep: "Use offline deterministic diagnostics or explicitly pick a cloud provider."
                )
            }
        )

        let payload = makeSamplePayload(for: ProviderCatalog.appleOnDevice)
        #expect(throws: RivetChatError.localModelUnavailable(
            reason: "Apple Intelligence model assets are not downloaded on this device.",
            nextStep: "Use offline deterministic diagnostics or explicitly pick a cloud provider."
        )) {
            _ = try router.prepareRoute(payload: payload, deployment: ProviderCatalog.appleOnDevice)
        }

        // When available, routes cleanly to `.localOnDevice`
        let availableRouter = ModelProviderRouter(
            vault: vault,
            localAvailabilityProbe: { .available(modelDescription: "Apple Foundation Models") }
        )
        let route = try availableRouter.prepareRoute(payload: payload, deployment: ProviderCatalog.appleOnDevice)
        if case .localOnDevice(let routedPayload, let effort) = route {
            #expect(routedPayload.targetProvider == .appleOnDevice)
            #expect(effort.effectiveEffort == .auto)
        } else {
            Issue.record("Expected localOnDevice route")
        }
    }

    @Test("Bedrock Converse and OpenAI Responses vs Chat Completions emit distinct wire payloads")
    func bedrockAndOpenAIProtocolDistinction() throws {
        let responsesReq = try ProviderRequestBuilder.buildRequest(
            payload: makeSamplePayload(for: ProviderCatalog.openAIResponses),
            deployment: ProviderCatalog.openAIResponses,
            apiKey: "k1",
            options: ProviderRequestOptions(reasoningEffort: .medium)
        )
        let responsesJSON = try #require(JSONSerialization.jsonObject(with: responsesReq.bodyJSON) as? [String: Any])
        #expect((responsesJSON["reasoning"] as? [String: Any])?["effort"] as? String == "medium")
        #expect(responsesJSON["input"] != nil)

        let bedrockReq = try ProviderRequestBuilder.buildRequest(
            payload: makeSamplePayload(for: ProviderCatalog.awsBedrockConverse),
            deployment: ProviderCatalog.awsBedrockConverse,
            apiKey: "k2",
            options: ProviderRequestOptions(reasoningEffort: .high)
        )
        let bedrockJSON = try #require(JSONSerialization.jsonObject(with: bedrockReq.bodyJSON) as? [String: Any])
        #expect(bedrockJSON["modelId"] as? String == ProviderCatalog.awsBedrockConverse.exactModel)
        #expect((bedrockJSON["additionalModelRequestFields"] as? [String: Any])?["reasoning_effort"] as? String == "high")

        // Upload reconfirmation gate: refuses building unconfirmed provider-switch remote payload.
        let unconfirmedPayload = OutgoingContextPayload(
            targetProvider: .openAI,
            modelID: ProviderCatalog.openAIResponses.exactModel,
            systemInstructions: "You are Rivet.",
            messages: [OutgoingContextMessage(sourceMessageID: "m1", role: .user, content: "Inspect Atlas")],
            breakdown: makeEmptyBreakdown(),
            usage: makeEmptyUsage(),
            retainedReport: makeEmptyReport(),
            status: .ready,
            redactionCount: 0,
            requiresUploadReconfirmation: true,
            invalidatedAuthorizationIDs: ["auth-1"]
        )
        #expect(throws: RivetChatError.uploadReconfirmationRequired(provider: .openAI)) {
            _ = try ProviderRequestBuilder.buildRequest(
                payload: unconfirmedPayload,
                deployment: ProviderCatalog.openAIResponses,
                apiKey: "k1",
                options: ProviderRequestOptions(uploadConfirmed: false)
            )
        }
        let confirmedReq = try ProviderRequestBuilder.buildRequest(
            payload: unconfirmedPayload,
            deployment: ProviderCatalog.openAIResponses,
            apiKey: "k1",
            options: ProviderRequestOptions(uploadConfirmed: true)
        )
        #expect(!confirmedReq.bodyJSON.isEmpty)
    }

    // MARK: - Helpers

    private func makeSamplePayload(for deployment: ModelDeploymentRecord) -> OutgoingContextPayload {
        OutgoingContextPayload(
            targetProvider: deployment.provider,
            modelID: deployment.exactModel,
            systemInstructions: "You are Rivet.",
            messages: [OutgoingContextMessage(sourceMessageID: "m1", role: .user, content: "Inspect Atlas")],
            breakdown: makeEmptyBreakdown(),
            usage: makeEmptyUsage(),
            retainedReport: makeEmptyReport(),
            status: .ready,
            redactionCount: 0,
            requiresUploadReconfirmation: false,
            invalidatedAuthorizationIDs: []
        )
    }

    private func makeEmptyBreakdown() -> BudgetBreakdown {
        BudgetBreakdown(
            systemInstructionTokens: 4,
            toolSchemaTokens: 0,
            taskJournalTokens: 0,
            historyTokens: 10,
            attachmentTokens: 0,
            expectedToolResultTokens: 0,
            reservedOutputTokens: 2_048,
            reasoningBudgetTokens: 0,
            totalRequestTokens: 14,
            availableInputLimit: 100_000,
            isEstimated: true
        )
    }

    private func makeEmptyUsage() -> TokenUsageSnapshot {
        TokenUsageSnapshot(
            activeContextTokens: 14,
            perTurnInputTokens: 14,
            perTurnOutputTokens: 0,
            totalConversationInputTokens: 14,
            totalConversationOutputTokens: 0,
            contextWindowLimit: 200_000,
            isEstimated: true
        )
    }

    private func makeEmptyReport() -> RetainedContextReport {
        RetainedContextReport(
            retainedFacts: [],
            retainedEvidenceIDs: [],
            omittedTurnRanges: [],
            substitutedLogReferences: [],
            retrievalLinks: [],
            handoffSummaryText: nil,
            wasCompacted: false
        )
    }
}
