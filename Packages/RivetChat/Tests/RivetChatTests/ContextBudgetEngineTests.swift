import Foundation
import RivetCore
import Testing
@testable import RivetChat

@Suite("Context Budget Engine & 3-Store Separation")
struct ContextBudgetEngineTests {
    @Test("Arabic script token estimation exceeds naive chars/4 and reflects ~1.8–2.2 chars/token")
    func arabicTokenEstimationExceedsNaiveASCIIFormula() {
        let engine = ContextBudgetEngine()
        let arabic = "قارن بين آخر نسختين من تطبيق أطلس ووضّح سبب زيادة حجم المكتبة المصدرة بالأدلة الكاملة"
        let naiveCharsDiv4 = max(1, arabic.count / 4)
        let estimated = engine.estimateTokens(for: arabic)

        #expect(estimated > naiveCharsDiv4)
        let charsPerToken = Double(arabic.count) / Double(estimated)
        #expect(charsPerToken >= 1.6 && charsPerToken <= 2.4)
    }

    @Test("Short conversation with huge screenshot returns overflowRequiresUserAction without looping or retrying side effects")
    func shortConversationHugeAttachmentOverflowDetection() throws {
        let engine = ContextBudgetEngine()
        let smallWindowDeployment = ModelDeploymentRecord(
            id: "tight-window-model",
            provider: .openAI,
            endpointURL: URL(string: "https://api.openai.com/v1/responses"),
            exactModel: "test-small",
            supportedInputs: [.text, .image],
            streamingProtocol: .openAIResponsesSSE,
            supportsTools: true,
            contextWindowTokens: 4_000,
            maxOutputTokens: 1_000,
            supportedEfforts: [.auto],
            supportsNativeCompaction: false,
            retentionPolicySummary: "Test",
            lastVerifiedDate: "2026-12-18",
            isLocal: false
        )

        let hugeScreenshot = ChatAttachment(
            id: "shot-1",
            filename: "full-inspector-4k.png",
            kind: .screenshot,
            byteCount: 8_500_000,
            imagePixelWidth: 3_072,
            imagePixelHeight: 3_072,
            evidenceID: "ev-shot-1"
        )
        let transcript = ChatTranscriptStore(
            conversationID: "conv-overflow",
            messages: [
                ChatMessage(
                    id: "m1",
                    role: .user,
                    text: "Why did Atlas grow?",
                    attachments: [hugeScreenshot],
                    turnIndex: 0
                )
            ]
        )
        let journal = TaskJournalStore(
            conversationID: "conv-overflow",
            facts: [
                TaskFactRecord(id: "f1", category: .goal, summary: "Compare Atlas build 48 vs 49", evidenceIDs: ["ev-48"])
            ]
        )

        let payload = try engine.buildOutgoingContext(for: ContextBuildRequest(
            transcript: transcript,
            journal: journal,
            deployment: smallWindowDeployment,
            systemInstructions: "You are Rivet."
        ))

        if case .overflowRequiresUserAction(let est, let limit, let suggestion) = payload.status {
            #expect(est > limit)
            #expect(limit == 3_000)
            #expect(!suggestion.isEmpty)
        } else {
            Issue.record("Expected overflowRequiresUserAction, got \(payload.status)")
        }
        #expect(payload.sideEffectsRetried == false)
        #expect(payload.usage.isEstimated == true)
        #expect(transcript.messages.count == 1)
    }

    @Test("Compaction keeps tool-call and tool-result pairs atomic with zero orphaned tool results")
    func compactionPreservesAtomicToolPairsAndZeroOrphans() throws {
        let engine = ContextBudgetEngine()
        let tightModel = ModelDeploymentRecord(
            id: "compact-test",
            provider: .openAI,
            endpointURL: URL(string: "https://api.openai.com/v1/responses"),
            exactModel: "test-compact",
            supportedInputs: [.text],
            streamingProtocol: .openAIResponsesSSE,
            supportsTools: true,
            contextWindowTokens: 1_500,
            maxOutputTokens: 300,
            supportedEfforts: [.auto],
            supportsNativeCompaction: false,
            retentionPolicySummary: "Test",
            lastVerifiedDate: "2026-12-18",
            isLocal: false
        )

        let filler = String(repeating: "Detailed binary section inventory line for Atlas arm64. ", count: 30)
        let messages: [ChatMessage] = [
            ChatMessage(id: "m0", role: .user, text: "Turn 0 request: \(filler)", turnIndex: 0),
            ChatMessage(
                id: "m1",
                role: .assistant,
                text: "Calling inspector tool: \(filler)",
                toolCalls: [ToolCallRecord(callID: "call-alpha", name: "inspect_macho", argumentsJSON: "{\"path\":\"Atlas\"}")],
                turnIndex: 1
            ),
            ChatMessage(
                id: "m2",
                role: .tool,
                text: "",
                toolResults: [ToolResultRecord(callID: "call-alpha", toolName: "inspect_macho", output: filler, evidenceID: "ev-macho")],
                turnIndex: 1
            ),
            ChatMessage(
                id: "m3",
                role: .assistant,
                text: "Calling diff tool",
                toolCalls: [ToolCallRecord(callID: "call-beta", name: "compare_builds", argumentsJSON: "{\"a\":48,\"b\":49}")],
                turnIndex: 2
            ),
            ChatMessage(
                id: "m4",
                role: .tool,
                text: "",
                toolResults: [ToolResultRecord(callID: "call-beta", toolName: "compare_builds", output: "+1.4 MB in __TEXT")],
                turnIndex: 2
            ),
            ChatMessage(
                id: "m-stray",
                role: .tool,
                text: "",
                toolResults: [ToolResultRecord(callID: "call-missing", toolName: "stale", output: "orphan")],
                turnIndex: 2
            ),
            ChatMessage(id: "m5", role: .user, text: "Summarize the verified size change.", turnIndex: 3)
        ]

        let transcript = ChatTranscriptStore(conversationID: "conv-tools", messages: messages)
        let journal = TaskJournalStore(
            conversationID: "conv-tools",
            facts: [
                TaskFactRecord(id: "goal", category: .goal, summary: "Explain +1.4 MB size increase", evidenceIDs: ["ev-macho"]),
                TaskFactRecord(id: "constraint", category: .constraint, summary: "Do not modify immutable Originals/")
            ]
        )

        let payload = try engine.buildOutgoingContext(for: ContextBuildRequest(
            transcript: transcript,
            journal: journal,
            deployment: tightModel,
            systemInstructions: "You are Rivet.",
            toolSchemasJSON: ["{\"name\":\"inspect_macho\",\"parameters\":{}}"]
        ))

        // Verify ZERO orphan tool results: every outgoing toolResult callID MUST have a preceding toolCall callID.
        var seenCallIDs: Set<String> = []
        var seenResultIDs: Set<String> = []
        for msg in payload.messages {
            for call in msg.toolCalls {
                seenCallIDs.insert(call.callID)
            }
            for result in msg.toolResults {
                #expect(seenCallIDs.contains(result.callID))
                seenResultIDs.insert(result.callID)
            }
        }
        // `call-alpha` pair was compacted atomically; `call-beta` pair stayed intact; stray `call-missing` was stripped.
        #expect(!seenCallIDs.contains("call-alpha") && !seenResultIDs.contains("call-alpha"))
        #expect(seenCallIDs.contains("call-beta") && seenResultIDs.contains("call-beta"))
        #expect(!seenResultIDs.contains("call-missing"))

        // Verify Store 1 (transcript) and Store 2 (journal) remained untouched while View Retained Context is populated.
        #expect(transcript.messages.count == 7)
        #expect(journal.facts.count == 2)
        #expect(payload.retainedReport.wasCompacted == true)
        #expect(payload.retainedReport.retainedFacts.contains(where: { $0.contains("Explain +1.4 MB size increase") }))
        #expect(payload.retainedReport.retainedEvidenceIDs.contains("ev-macho"))
        #expect(!payload.retainedReport.omittedTurnRanges.isEmpty)
        #expect(!payload.retainedReport.retrievalLinks.isEmpty)
        #expect(payload.breakdown.toolSchemaTokens > 0)
    }

    @Test("Deduplicates stale diagnostics, substitutes huge logs, and marks nil context limit unknown")
    func staleDiagnosticDedupLogSubstitutionAndUnknownLimit() throws {
        let engine = ContextBudgetEngine(largeLogByteThreshold: 1_024)
        let largeLog = ChatAttachment(
            id: "log-1",
            filename: "xcodebuild.log",
            kind: .diagnosticLog,
            byteCount: 250_000,
            textPreview: String(repeating: "warning: deprecated\n", count: 80),
            evidenceID: "ev-log-1"
        )
        let transcript = ChatTranscriptStore(
            conversationID: "conv-dedup",
            messages: [
                ChatMessage(id: "d1", role: .user, text: "Old build error", diagnosticSignature: "sig-linker-42", turnIndex: 0),
                ChatMessage(id: "m-log", role: .user, text: "Attached full build log", attachments: [largeLog], turnIndex: 1),
                ChatMessage(id: "d2", role: .user, text: "Latest build error", diagnosticSignature: "sig-linker-42", turnIndex: 2)
            ]
        )
        let journal = TaskJournalStore(conversationID: "conv-dedup")

        let payload = try engine.buildOutgoingContext(for: ContextBuildRequest(
            transcript: transcript,
            journal: journal,
            deployment: ProviderCatalog.appleOnDevice,
            systemInstructions: "Inspect locally.",
            priorConversationInputTokens: 500,
            priorConversationOutputTokens: 200
        ))

        #expect(payload.usage.isLimitUnknown == true)
        #expect(payload.usage.contextWindowLimit == nil)
        #expect(payload.usage.isEstimated == true)
        #expect(payload.usage.totalConversationInputTokens == 500 + payload.usage.perTurnInputTokens)
        #expect(payload.usage.totalConversationOutputTokens == 200)
        // Old duplicate diagnostic `d1` was deduplicated in favor of latest `d2`, and huge log was substituted.
        #expect(payload.messages.map(\.sourceMessageID) == ["m-log", "d2"])
        #expect(payload.retainedReport.omittedTurnRanges.contains(where: { $0.omittedMessageIDs == ["d1"] }))
        #expect(payload.retainedReport.substitutedLogReferences.contains(where: { $0.contains("xcodebuild.log") }))
    }

    @Test("Provider switch builds portable handoff stripping opaque state, redacting secrets, and requiring upload reconfirmation")
    func providerSwitchStripsOpaqueStateAndRedactsSecrets() throws {
        let engine = ContextBudgetEngine()
        let secretKey = "sk-ant-api03-SUPERSECRETKEY1234567890"
        let transcript = ChatTranscriptStore(
            conversationID: "conv-switch",
            accountScopeID: "acct-1",
            messages: [
                ChatMessage(
                    id: "m1",
                    role: .assistant,
                    text: "Checked config containing \(secretKey)",
                    opaqueContinuationItems: [
                        OpaqueProviderContinuationItem(
                            provider: .gemini,
                            kind: "gemini.thoughtSignature",
                            payload: "opaque-sig-xyz",
                            sequenceIndex: 0
                        )
                    ],
                    turnIndex: 0
                )
            ]
        )
        let journal = TaskJournalStore(
            conversationID: "conv-switch",
            accountScopeID: "acct-1",
            facts: [
                TaskFactRecord(id: "f-portable", category: .verifiedState, summary: "Binary slice is arm64", isPortableAcrossProviders: true),
                TaskFactRecord(id: "f-private", category: .permission, summary: "Local-only token", isPortableAcrossProviders: false)
            ],
            activeAuthorizationIDs: ["auth-build-1"]
        )

        let handoff = try engine.buildOutgoingContext(for: ContextBuildRequest(
            transcript: transcript,
            journal: journal,
            deployment: ProviderCatalog.anthropicOpus,
            systemInstructions: "Project chat",
            previousProvider: .gemini
        ))

        #expect(handoff.requiresUploadReconfirmation == true)
        #expect(handoff.invalidatedAuthorizationIDs == ["auth-build-1"])
        #expect(handoff.redactionCount >= 1)
        #expect(handoff.messages.allSatisfy { $0.opaqueContinuationItems.isEmpty })
        #expect(handoff.messages.allSatisfy { !$0.content.contains(secretKey) })
        #expect(handoff.messages.first?.content.contains("[REDACTED:ANTHROPIC_KEY]") == true)
        #expect(handoff.retainedReport.retainedFacts.count == 1)
        #expect(handoff.retainedReport.retainedFacts[0].contains("arm64"))

        // Account scope isolation: mismatched account scope throws cleanly.
        let otherAccountJournal = TaskJournalStore(conversationID: "conv-switch", accountScopeID: "acct-2")
        #expect(throws: RivetChatError.accountScopeMismatch(expectedScope: "acct-2", actualScope: "acct-1")) {
            _ = try engine.buildPortableHandoff(
                transcript: transcript,
                journal: otherAccountJournal,
                targetDeployment: ProviderCatalog.anthropicOpus,
                systemInstructions: "Test"
            )
        }
    }
}
