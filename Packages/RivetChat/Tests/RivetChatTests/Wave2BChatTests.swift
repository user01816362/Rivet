import Foundation
import RivetCore
import Testing
@testable import RivetChat

@Suite("Wave 2B RivetChat Regression & Streaming Transport Tests")
struct Wave2BChatTests {
    private func makeDeployment(
        id: String,
        provider: ProviderID,
        endpoint: String,
        protocol proto: StreamingProtocol,
        isLocal: Bool = false
    ) -> ModelDeploymentRecord {
        ModelDeploymentRecord(
            id: id,
            provider: provider,
            endpointURL: URL(string: endpoint),
            exactModel: "test-model-1",
            supportedInputs: [.text],
            streamingProtocol: proto,
            supportsTools: true,
            contextWindowTokens: 32_000,
            maxOutputTokens: 2_048,
            supportedEfforts: [.auto, .medium],
            supportsNativeCompaction: false,
            retentionPolicySummary: "Test",
            lastVerifiedDate: "2026-12-18",
            isLocal: isLocal
        )
    }

    private func makePayload(
        provider: ProviderID,
        messages: [OutgoingContextMessage]
    ) -> OutgoingContextPayload {
        OutgoingContextPayload(
            targetProvider: provider,
            modelID: "test-model-1",
            systemInstructions: "You are Rivet.",
            messages: messages,
            breakdown: BudgetBreakdown(
                systemInstructionTokens: 10,
                toolSchemaTokens: 0,
                taskJournalTokens: 0,
                historyTokens: 20,
                attachmentTokens: 0,
                expectedToolResultTokens: 0,
                reservedOutputTokens: 1_024,
                reasoningBudgetTokens: 0,
                totalRequestTokens: 30,
                availableInputLimit: 30_000,
                isEstimated: true
            ),
            usage: TokenUsageSnapshot(
                activeContextTokens: 30,
                perTurnInputTokens: 30,
                perTurnOutputTokens: 0,
                totalConversationInputTokens: 30,
                totalConversationOutputTokens: 0,
                contextWindowLimit: 32_000,
                isEstimated: true
            ),
            retainedReport: RetainedContextReport(
                retainedFacts: [],
                retainedEvidenceIDs: [],
                omittedTurnRanges: [],
                substitutedLogReferences: [],
                retrievalLinks: [],
                handoffSummaryText: nil,
                wasCompacted: false
            ),
            status: .ready,
            redactionCount: 0,
            requiresUploadReconfirmation: false,
            invalidatedAuthorizationIDs: []
        )
    }

    @Test("CRLF incremental Markdown streaming commits progressively and matches one-shot parse")
    func crlfIncrementalMarkdownProgressiveCommit() {
        let crlfDoc = "## Report\r\n\r\nFirst paragraph line 1\r\nline 2\r\n\r\n```swift\r\nlet x = 1\r\n\r\nlet y = 2\r\n```\r\n\r\nFinal tail"
        let expected = StreamingMarkdownParser.parse(crlfDoc)

        var state = IncrementalMarkdownState()
        state.append("## Report\r\n\r\nFirst paragraph")
        // Blank CRLF line after heading MUST already have committed block 0!
        #expect(state.committedBlockCount == 1)

        state.append(" line 1\r\nline 2\r\n\r\n```swift\r\nlet x = 1\r\n\r\nlet y = 2\r\n```\r\n\r\n")
        #expect(state.committedBlockCount == 3)

        state.append("Final tail")
        state.finish()
        #expect(state.blocks == expected)

        // Standalone CR earlier in text must NOT permanently disable commits
        let crDoc = "Alpha\rBeta\r\rGamma\n\nDelta"
        var crState = IncrementalMarkdownState()
        crState.append("Alpha\rBeta\r\rGamma\n\n")
        #expect(crState.committedBlockCount >= 1)
        crState.append("Delta")
        crState.finish()
        #expect(crState.blocks == StreamingMarkdownParser.parse(crDoc))
    }

    @Test("SyntaxHighlightCache skips fallback caching, enforces byte/LRU eviction, and coalesces identical keys")
    func syntaxHighlightCacheLRUAndFallbackBypass() async throws {
        let cache = SyntaxHighlightCache(maxEntries: 2, maxTotalBytes: 8 * 1024 * 1024)

        // > 64 KiB plain-text fallback MUST NOT be cached
        let huge = String(repeating: "let n = 42\n", count: 7_000)
        #expect(huge.utf8.count > SyntaxHighlightCache.maxHighlightByteCount)
        let hugeRes = try await cache.highlight(code: huge, language: "swift", appearance: .dark)
        #expect(hugeRes.usedPlainTextFallback)
        #expect(await cache.cachedCount == 0)
        #expect(await cache.cachedByteCount == 0)

        // Unsupported language fallback MUST NOT be cached
        let unknownRes = try await cache.highlight(code: "hello", language: "unknownlang", appearance: .light)
        #expect(unknownRes.usedPlainTextFallback)
        #expect(await cache.cachedCount == 0)

        // True LRU: insert A, insert B, hit A (promotes A to MRU), insert C -> B evicted, A & C retained
        _ = try await cache.highlight(code: "let a = 1", language: "swift", appearance: .dark)
        _ = try await cache.highlight(code: "let b = 2", language: "swift", appearance: .dark)
        #expect(await cache.cachedCount == 2)

        _ = try await cache.highlight(code: "let a = 1", language: "swift", appearance: .dark) // hit A -> A is MRU
        _ = try await cache.highlight(code: "let c = 3", language: "swift", appearance: .dark) // evicts B
        #expect(await cache.cachedCount == 2)

        // Byte budget eviction
        let byteCapped = SyntaxHighlightCache(maxEntries: 256, maxTotalBytes: 25)
        _ = try await byteCapped.highlight(code: "let first = 100", language: "swift", appearance: .dark)
        _ = try await byteCapped.highlight(code: "let second = 200", language: "swift", appearance: .dark)
        #expect(await byteCapped.cachedByteCount <= 25)
        #expect(await byteCapped.cachedCount == 1)

        // Concurrent coalescing for identical key returns consistent results
        let sharedCode = "struct Atlas { let build = 49 }"
        async let r1 = cache.highlight(code: sharedCode, language: "swift", appearance: .light)
        async let r2 = cache.highlight(code: sharedCode, language: "swift", appearance: .light)
        let (res1, res2) = try await (r1, r2)
        #expect(res1 == res2)
        #expect(!res1.usedPlainTextFallback)
    }

    @Test("BYOKWirePayloadBuilder bijective tool-name codec, strict nullable params, orphan flattening, and local detection")
    func byokWirePayloadBuilderFeatures() throws {
        // 1. Bijective `.` <-> `__` codec
        let toolNames = [
            "analysis.inspect_macho",
            "workbench.binary.read_hex_page",
            "inspect_macho",
            "custom__tool.run",
            "edge_.case",
            "edge._case"
        ]
        for original in toolNames {
            let wire = BYOKWirePayloadBuilder.encodeToolName(original)
            #expect(!wire.contains("."))
            #expect(BYOKWirePayloadBuilder.decodeToolName(wire) == original)
        }
        #expect(BYOKWirePayloadBuilder.encodeToolName("analysis.inspect_macho") == "analysis__inspect_macho")

        // 2. OpenAI strict nullable optional parameters
        let rawSchema = """
        {
          "name": "analysis.inspect_macho",
          "description": "Inspect Mach-O headers",
          "parameters": {
            "type": "object",
            "properties": {
              "path": { "type": "string" },
              "slice": { "type": "string" }
            },
            "required": ["path"]
          }
        }
        """

        // 3. Keyless local endpoint detection
        #expect(BYOKWirePayloadBuilder.isKeylessLocalEndpoint(try #require(URL(string: "http://127.0.0.1:11434/v1/chat/completions"))))
        #expect(BYOKWirePayloadBuilder.isKeylessLocalEndpoint(try #require(URL(string: "http://localhost:1234/v1/chat/completions"))))
        #expect(BYOKWirePayloadBuilder.isKeylessLocalEndpoint(try #require(URL(string: "http://[::1]:11434/v1/chat/completions"))))
        #expect(BYOKWirePayloadBuilder.isKeylessLocalEndpoint(try #require(URL(string: "http://192.168.1.42:11434/v1/chat/completions"))))
        #expect(BYOKWirePayloadBuilder.isKeylessLocalEndpoint(try #require(URL(string: "http://mac-studio.local:11434/v1/chat/completions"))))
        #expect(!BYOKWirePayloadBuilder.isKeylessLocalEndpoint(try #require(URL(string: "https://api.openai.com/v1/responses"))))
        #expect(!BYOKWirePayloadBuilder.isKeylessLocalEndpoint(try #require(URL(string: "http://192.168.1.1.attacker.example/v1"))))

        // 4. Orphan `.tool` turn flattening + remote secret redaction + strict schema normalization
        let orphanToolMsg = OutgoingContextMessage(
            sourceMessageID: "m-orphan",
            role: .tool,
            content: "",
            toolResults: [ToolResultRecord(callID: "missing-call", toolName: "analysis.inspect_macho", output: "arm64 key=sk-ant-api03-SECRETVALUE1234567890")]
        )
        let deployment = makeDeployment(
            id: "openai-resp",
            provider: .openAI,
            endpoint: "https://api.openai.com/v1/responses",
            protocol: .openAIResponsesSSE
        )
        let wire = try BYOKWirePayloadBuilder.buildWireRequest(
            payload: makePayload(provider: .openAI, messages: [orphanToolMsg]),
            deployment: deployment,
            apiKey: "sk-proj-testkey123456789012345678",
            options: ProviderRequestOptions(toolSchemasJSON: [rawSchema])
        )
        #expect(wire.redactionCount >= 1)
        #expect(wire.toolNameMap["analysis__inspect_macho"] == "analysis.inspect_macho")

        let bodyObj = try #require(try JSONSerialization.jsonObject(with: wire.request.bodyJSON) as? [String: Any])
        let bodyString = String(decoding: wire.request.bodyJSON, as: UTF8.self)
        #expect(!bodyString.contains("SECRETVALUE1234567890"))
        #expect(bodyString.contains("[REDACTED:ANTHROPIC_KEY]"))

        let tools = try #require(bodyObj["tools"] as? [[String: Any]])
        #expect(tools[0]["name"] as? String == "analysis__inspect_macho")
        #expect(tools[0]["strict"] as? Bool == true)
        let params = try #require(tools[0]["parameters"] as? [String: Any])
        #expect(params["additionalProperties"] as? Bool == false)
        #expect((params["required"] as? [String]) == ["path", "slice"])
        let props = try #require(params["properties"] as? [String: Any])
        let sliceProp = try #require(props["slice"] as? [String: Any])
        #expect((sliceProp["type"] as? [String]) == ["string", "null"])

        // 5. networkOptOut blocks remote streaming BEFORE touching URLSession
        let offlineClient = BYOKStreamingClient(networkOptOut: true, allowLoopbackWhenOptedOut: true)
        #expect(throws: BYOKStreamingError.networkOptOutBlocked(url: "https://api.openai.com/v1/responses")) {
            _ = try offlineClient.stream(wireRequest: wire)
        }
    }

    @Test("SSE parsers decode OpenAI, Anthropic, and Gemini streams directly into StreamEventReconciler")
    func sseParsersFeedStreamEventReconciler() {
        let toolMap = ["analysis__inspect_macho": "analysis.inspect_macho"]

        // 1. OpenAI Responses SSE
        var oaiParser = BYOKSSEProtocolParser(streamingProtocol: .openAIResponsesSSE, toolNameMap: toolMap)
        var oaiReconciler = StreamEventReconciler()
        let oaiLines = [
            "event: response.created",
            "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp-1\"}}",
            "",
            "event: response.output_text.delta",
            "data: {\"type\":\"response.output_text.delta\",\"content_index\":0,\"delta\":\"Checked binary.\"}",
            "",
            "event: response.output_item.added",
            "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"type\":\"function_call\",\"call_id\":\"call-oai\",\"name\":\"analysis__inspect_macho\"}}",
            "",
            "event: response.function_call_arguments.delta",
            "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"delta\":\"{\\\"path\\\":\\\"Atlas\\\"}\"}",
            "",
            "event: response.function_call_arguments.done",
            "data: {\"type\":\"response.function_call_arguments.done\",\"output_index\":1,\"arguments\":\"{\\\"path\\\":\\\"Atlas\\\"}\"}",
            "",
            "event: response.completed",
            "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp-1\",\"usage\":{\"input_tokens\":50,\"output_tokens\":12}}}",
            ""
        ]
        for line in oaiLines {
            for ev in oaiParser.feed(line: line) { oaiReconciler.apply(ev) }
        }
        #expect(oaiReconciler.assembledText == "Checked binary.")
        #expect(oaiReconciler.toolCall(for: "call-oai")?.toolName == "analysis.inspect_macho")
        #expect(oaiReconciler.toolCall(for: "call-oai")?.phase == .validatedReady)
        #expect(oaiReconciler.usage == StreamTurnUsage(inputTokens: 50, outputTokens: 12, isEstimated: false))
        #expect(oaiReconciler.state == .completed(finishReason: "stop"))

        // 2. Anthropic Messages SSE
        var claudeParser = BYOKSSEProtocolParser(streamingProtocol: .anthropicMessagesSSE, toolNameMap: toolMap)
        var claudeReconciler = StreamEventReconciler()
        let claudeLines = [
            "event: message_start",
            "data: {\"type\":\"message_start\",\"message\":{\"id\":\"msg-ant\",\"usage\":{\"input_tokens\":40}}}",
            "",
            "event: content_block_delta",
            "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Found arm64 slice.\"}}",
            "",
            "event: content_block_start",
            "data: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu-1\",\"name\":\"analysis__inspect_macho\"}}",
            "",
            "event: content_block_delta",
            "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"path\\\":\\\"Atlas\\\"}\"}}",
            "",
            "event: content_block_stop",
            "data: {\"type\":\"content_block_stop\",\"index\":1}",
            "",
            "event: message_delta",
            "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"},\"usage\":{\"output_tokens\":22}}",
            "",
            "event: message_stop",
            "data: {\"type\":\"message_stop\"}",
            ""
        ]
        for line in claudeLines {
            for ev in claudeParser.feed(line: line) { claudeReconciler.apply(ev) }
        }
        #expect(claudeReconciler.assembledText == "Found arm64 slice.")
        #expect(claudeReconciler.toolCall(for: "toolu-1")?.toolName == "analysis.inspect_macho")
        #expect(claudeReconciler.toolCall(for: "toolu-1")?.phase == .validatedReady)
        #expect(claudeReconciler.state == .completed(finishReason: "tool_use"))

        // 3. Gemini streamGenerateContent?alt=sse
        var gemParser = BYOKSSEProtocolParser(streamingProtocol: .geminiGenerateContentSSE, toolNameMap: toolMap)
        var gemReconciler = StreamEventReconciler()
        let gemLines = [
            "data: {\"responseId\":\"gem-1\",\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Gemini verified. \"},{\"functionCall\":{\"name\":\"analysis__inspect_macho\",\"args\":{\"path\":\"Atlas\"}}}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":33,\"candidatesTokenCount\":14}}",
            ""
        ]
        for line in gemLines {
            for ev in gemParser.feed(line: line) { gemReconciler.apply(ev) }
        }
        #expect(gemReconciler.assembledText == "Gemini verified. ")
        #expect(gemReconciler.toolCalls.first?.toolName == "analysis.inspect_macho")
        #expect(gemReconciler.toolCalls.first?.phase == .validatedReady)
        #expect(gemReconciler.state == .completed(finishReason: "STOP"))

        // 4. OpenAI Chat Completions SSE (also covers local Ollama / LM Studio endpoints)
        var chatParser = BYOKSSEProtocolParser(streamingProtocol: .openAIChatCompletionsSSE, toolNameMap: toolMap)
        var chatReconciler = StreamEventReconciler()
        let chatLines = [
            "data: {\"id\":\"chatcmpl-1\",\"choices\":[{\"delta\":{\"content\":\"Local summary: \"}}]}",
            "",
            "data: {\"id\":\"chatcmpl-1\",\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call-local\",\"function\":{\"name\":\"analysis__inspect_macho\",\"arguments\":\"{\\\"path\\\":\"}}]}}]}",
            "",
            "data: {\"id\":\"chatcmpl-1\",\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"Atlas\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}",
            "",
            "data: [DONE]",
            ""
        ]
        for line in chatLines {
            for ev in chatParser.feed(line: line) { chatReconciler.apply(ev) }
        }
        #expect(chatReconciler.assembledText == "Local summary: ")
        #expect(chatReconciler.toolCall(for: "call-local")?.toolName == "analysis.inspect_macho")
        #expect(chatReconciler.toolCall(for: "call-local")?.phase == .validatedReady)
        #expect(chatReconciler.state == .completed(finishReason: "tool_calls"))
    }

    @Test("ContextBudgetEngine O(N) compaction compacts long threads while keeping protected turns intact")
    func linearCompactionOnLongThread() throws {
        let engine = ContextBudgetEngine()
        let tightModel = ModelDeploymentRecord(
            id: "compact-linear",
            provider: .openAI,
            endpointURL: URL(string: "https://api.openai.com/v1/responses"),
            exactModel: "gpt-test",
            supportedInputs: [.text],
            streamingProtocol: .openAIResponsesSSE,
            supportsTools: true,
            contextWindowTokens: 4_500,
            maxOutputTokens: 500,
            supportedEfforts: [.auto],
            supportsNativeCompaction: false,
            retentionPolicySummary: "Test",
            lastVerifiedDate: "2026-12-18",
            isLocal: false
        )

        let body = String(repeating: "Verified Mach-O segment entry for Atlas arm64 slice. ", count: 12)
        var messages: [ChatMessage] = []
        for turn in 0..<50 {
            messages.append(ChatMessage(
                id: "turn-\(turn)",
                role: turn % 2 == 0 ? .user : .assistant,
                text: "Turn \(turn): \(body)",
                isPinned: turn == 5,
                turnIndex: turn
            ))
        }

        let transcript = ChatTranscriptStore(conversationID: "conv-long", messages: messages)
        let journal = TaskJournalStore(conversationID: "conv-long")
        let payload = try engine.buildOutgoingContext(for: ContextBuildRequest(
            transcript: transcript,
            journal: journal,
            deployment: tightModel,
            systemInstructions: "You are Rivet."
        ))

        #expect(payload.retainedReport.wasCompacted == true)
        #expect(!payload.retainedReport.omittedTurnRanges.isEmpty)
        #expect(payload.messages.contains(where: { $0.sourceMessageID == "turn-5" }))
        #expect(payload.messages.contains(where: { $0.sourceMessageID == "turn-49" }))
        #expect(payload.breakdown.totalRequestTokens <= 4_000)
    }
}
