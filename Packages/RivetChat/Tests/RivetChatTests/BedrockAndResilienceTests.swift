import CryptoKit
import Foundation
import Testing
@testable import RivetChat

@Suite("AWS SigV4, Bedrock EventStream, Prompt Caching, Resilience & Normalizer")
struct BedrockAndResilienceTests {
    @Test("AWSSigV4Signer produces exact deterministic AWS4-HMAC-SHA256 signatures with Bedrock double-URI encoding")
    func awsSigV4DeterministicSignatureVector() throws {
        // Known empty-body SHA-256 vector
        #expect(
            AWSSigV4Signer.sha256Hex(Data())
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        #expect(
            AWSSigV4Signer.canonicalURI(
                fromWirePercentEncodedPath: "/model/us.anthropic.claude-sonnet-4-6-v1%3A0/converse-stream"
            ) == "/model/us.anthropic.claude-sonnet-4-6-v1%253A0/converse-stream"
        )

        let queryURL = try #require(
            URL(string: "https://bedrock.us-east-1.amazonaws.com/inference-profiles?nextToken=a%2Fb&maxResults=100")
        )
        #expect(AWSSigV4Signer.canonicalQueryString(from: queryURL) == "maxResults=100&nextToken=a%2Fb")

        // Deterministic end-to-end SigV4 signing verification
        let endpoint = try #require(
            URL(string: "https://bedrock-runtime.us-east-1.amazonaws.com/model/us.anthropic.claude-sonnet-4-6-v1%3A0/converse-stream")
        )
        let body = Data(#"{"messages":[{"content":[{"text":"Hi"}],"role":"user"}]}"#.utf8)
        let fixedDate = Date(timeIntervalSince1970: 1_766_126_700) // 2025-12-19T06:45:00Z
        let creds = AWSSigV4Credentials(
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            sessionToken: "FwoGZXIvYXdzEXAMPLE"
        )

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        let applied = try AWSSigV4Signer.sign(
            request: &req,
            wirePercentEncodedPath: "/model/us.anthropic.claude-sonnet-4-6-v1%3A0/converse-stream",
            body: body,
            region: "us-east-1",
            service: "bedrock",
            credentials: creds,
            date: fixedDate
        )

        #expect(applied["Host"] == "bedrock-runtime.us-east-1.amazonaws.com")
        #expect(applied["X-Amz-Date"] == "20251219T064500Z")
        #expect(applied["X-Amz-Security-Token"] == "FwoGZXIvYXdzEXAMPLE")
        let payloadHash = AWSSigV4Signer.sha256Hex(body)
        #expect(applied["X-Amz-Content-Sha256"] == payloadHash)

        // Independent spec-based recomputation of the signature
        let canonicalHeaders =
            "host:bedrock-runtime.us-east-1.amazonaws.com\n"
            + "x-amz-content-sha256:\(payloadHash)\n"
            + "x-amz-date:20251219T064500Z\n"
            + "x-amz-security-token:FwoGZXIvYXdzEXAMPLE\n"
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date;x-amz-security-token"
        let canonicalRequest = [
            "POST",
            "/model/us.anthropic.claude-sonnet-4-6-v1%253A0/converse-stream",
            "",
            canonicalHeaders,
            signedHeaders,
            payloadHash
        ].joined(separator: "\n")
        let scope = "20251219/us-east-1/bedrock/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            "20251219T064500Z",
            scope,
            AWSSigV4Signer.sha256Hex(Data(canonicalRequest.utf8))
        ].joined(separator: "\n")

        func hmac(_ key: Data, _ msg: String) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
        }
        let kDate = hmac(Data("AWS4wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY".utf8), "20251219")
        let kRegion = hmac(kDate, "us-east-1")
        let kService = hmac(kRegion, "bedrock")
        let kSigning = hmac(kService, "aws4_request")
        let expectedSig = hmac(kSigning, stringToSign).map { String(format: "%02x", $0) }.joined()
        let expectedAuth = "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/\(scope), SignedHeaders=\(signedHeaders), Signature=\(expectedSig)"
        #expect(applied["Authorization"] == expectedAuth)
        #expect(req.value(forHTTPHeaderField: "Authorization") == expectedAuth)
    }

    @Test("BedrockEventStreamDecoder verifies IEEE CRC32, decodes byte-by-byte, and maps ConverseStream frames")
    func bedrockEventStreamDecodingAndMapping() throws {
        // Standard IEEE 802.3 CRC32 check value for ASCII "123456789"
        #expect(BedrockEventStreamDecoder.ieeeCRC32(Data("123456789".utf8)) == 0xCBF43926)

        let frame1 = BedrockEventStreamDecoder.encodeFrame(
            headers: [(":message-type", "event"), (":event-type", "contentBlockDelta")],
            payload: Data(#"{"contentBlockIndex":0,"delta":{"text":"Hello Bedrock"}}"#.utf8)
        )
        let frame2 = BedrockEventStreamDecoder.encodeFrame(
            headers: [(":message-type", "event"), (":event-type", "contentBlockStart")],
            payload: Data(#"{"contentBlockIndex":1,"start":{"toolUse":{"toolUseId":"tu-1","name":"analysis__inspect"}}}"#.utf8)
        )
        let frame3 = BedrockEventStreamDecoder.encodeFrame(
            headers: [(":message-type", "event"), (":event-type", "contentBlockDelta")],
            payload: Data(#"{"contentBlockIndex":1,"delta":{"toolUse":{"input":"{\"path\":\"App\"}"}}}"#.utf8)
        )
        let frame4 = BedrockEventStreamDecoder.encodeFrame(
            headers: [(":message-type", "event"), (":event-type", "contentBlockStop")],
            payload: Data(#"{"contentBlockIndex":1}"#.utf8)
        )
        let frame5 = BedrockEventStreamDecoder.encodeFrame(
            headers: [(":message-type", "event"), (":event-type", "metadata")],
            payload: Data(#"{"usage":{"inputTokens":100,"outputTokens":40,"cacheReadInputTokens":25,"cacheWriteInputTokens":15}}"#.utf8)
        )
        let frame6 = BedrockEventStreamDecoder.encodeFrame(
            headers: [(":message-type", "event"), (":event-type", "messageStop")],
            payload: Data(#"{"stopReason":"tool_use"}"#.utf8)
        )

        var combined = Data()
        for f in [frame1, frame2, frame3, frame4, frame5, frame6] { combined.append(f) }

        // Feed 1 byte at a time to stress incremental framing
        var decoder = BedrockEventStreamDecoder()
        var mapper = BedrockConverseStreamMapper(
            messageID: "br-msg-1",
            toolNameMap: ["analysis__inspect": "analysis.inspect"]
        )
        var events: [StreamProtocolEvent] = []
        for byte in combined {
            if let frame = try decoder.append(byte) {
                events.append(contentsOf: mapper.map(frame: frame))
            }
        }
        try decoder.finish()

        #expect(events.contains(.textDelta(messageID: "br-msg-1", contentIndex: 0, delta: "Hello Bedrock")))
        #expect(events.contains(.toolCallFinal(
            messageID: "br-msg-1",
            contentIndex: 1,
            callID: "tu-1",
            toolName: "analysis.inspect",
            argumentsJSON: #"{"path":"App"}"#
        )))
        #expect(events.contains(.usage(messageID: "br-msg-1", inputTokens: 140, outputTokens: 40, isEstimated: false)))
        #expect(events.contains(.completed(messageID: "br-msg-1", finishReason: "tool_use")))
        #expect(mapper.lastUsage == StreamTurnUsage(
            inputTokens: 140,
            outputTokens: 40,
            isEstimated: false,
            cacheReadTokens: 25,
            cacheWriteTokens: 15
        ))

        // Corrupt a payload byte -> must fail message CRC32 check
        var corrupted = Array(frame1)
        corrupted[corrupted.count - 6] ^= 0xFF
        var badDecoder = BedrockEventStreamDecoder()
        var threwMessageCRC = false
        do {
            _ = try badDecoder.append(Data(corrupted))
        } catch let err as BedrockEventStreamError {
            if case .messageCRCMismatch = err { threwMessageCRC = true }
        }
        #expect(threwMessageCRC == true)
    }

    @Test("Anthropic 4-breakpoint cache_control and multimodal base64 image encoding across providers")
    func anthropicPromptCachingAndMultimodalImages() throws {
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let imgAttachment = ChatAttachment(
            id: "img-1",
            filename: "screen.png",
            kind: .screenshot,
            byteCount: 68,
            imageBase64: pngBase64,
            mimeType: "image/png"
        )
        let messages: [OutgoingContextMessage] = [
            OutgoingContextMessage(sourceMessageID: "m1", role: .user, content: "Turn 1", attachments: [imgAttachment]),
            OutgoingContextMessage(sourceMessageID: "m2", role: .assistant, content: "Reply 1"),
            OutgoingContextMessage(sourceMessageID: "m3", role: .user, content: "Turn 2"),
            OutgoingContextMessage(sourceMessageID: "m4", role: .assistant, content: "Reply 2"),
            OutgoingContextMessage(sourceMessageID: "m5", role: .user, content: "Turn 3")
        ]
        let payload = makeSamplePayload(messages: messages, provider: .anthropic, modelID: "claude-sonnet-4-6")

        let profile = ProviderProfile(preset: .anthropic, selectedModelID: "claude-sonnet-4-6", anthropicPromptCaching: true)
        let deployment = try profile.resolvedDeployment()
        let toolSchema = #"{"name":"inspect_file","description":"Inspect file","parameters":{"type":"object","properties":{"path":{"type":"string"}}}}"#
        let options = profile.makeRequestOptions(toolSchemasJSON: [toolSchema])
        let wire = try BYOKWirePayloadBuilder.buildWireRequest(
            payload: payload,
            deployment: deployment,
            apiKey: "sk-ant-test-key",
            options: options
        )

        let bodyObj = try #require(try JSONSerialization.jsonObject(with: wire.request.bodyJSON) as? [String: Any])
        // Breakpoint 1: system block has cache_control
        let systemBlocks = try #require(bodyObj["system"] as? [[String: Any]])
        #expect((systemBlocks.first?["cache_control"] as? [String: String])?["type"] == "ephemeral")
        // Breakpoint 2: last tool has cache_control
        let tools = try #require(bodyObj["tools"] as? [[String: Any]])
        #expect((tools.last?["cache_control"] as? [String: String])?["type"] == "ephemeral")
        // Breakpoints 3 & 4: last 2 user turns have cache_control; turn 1 has base64 image block without cache_control
        let bodyMessages = try #require(bodyObj["messages"] as? [[String: Any]])
        let firstContent = try #require(bodyMessages[0]["content"] as? [[String: Any]])
        #expect(firstContent.contains(where: { ($0["type"] as? String) == "image" }))
        #expect(firstContent.last?["cache_control"] == nil)

        let userMessages = bodyMessages.filter { ($0["role"] as? String) == "user" }
        let trailingTwo = Array(userMessages.suffix(2))
        for userMsg in trailingTwo {
            let blocks = try #require(userMsg["content"] as? [[String: Any]])
            #expect((blocks.last?["cache_control"] as? [String: String])?["type"] == "ephemeral")
        }
    }

    @Test("PreFlightMessageNormalizer scrubs UTF-16 surrogates/C0 controls, repairs orphan tool_use, and remaps Mistral IDs")
    func preFlightMessageNormalizerAllPasses() {
        // Lone UTF-16 high surrogate (0xD800) + NUL + BEL + valid emoji surrogate pair (😀 = D83D DE00)
        // Use NSString(characters:length:) to preserve the raw unpaired UTF-16 surrogate rather than U+FFFD.
        let badUnits: [UInt16] = [0x0041, 0xD800, 0x0000, 0x0007, 0x000A, 0xD83D, 0xDE00, 0x0042]
        let dirty = NSString(characters: badUnits, length: badUnits.count) as String
        let cleaned = PreFlightMessageNormalizer.scrubText(dirty)
        #expect(cleaned == "A\n😀B")

        // Orphan tool_use repair + Mistral 9-char Base62 bijective remapping
        let messages: [OutgoingContextMessage] = [
            OutgoingContextMessage(
                sourceMessageID: "a1",
                role: .assistant,
                content: "Running tools",
                toolCalls: [
                    ToolCallRecord(callID: "toolu_01ABCDEF_long_id_1", name: "read_file", argumentsJSON: "{\"p\":\"a\"}"),
                    ToolCallRecord(callID: "toolu_01ABCDEF_long_id_2", name: "list_dir", argumentsJSON: "{}")
                ]
            ),
            OutgoingContextMessage(
                sourceMessageID: "t1",
                role: .tool,
                content: "",
                toolResults: [
                    ToolResultRecord(callID: "toolu_01ABCDEF_long_id_1", toolName: "read_file", output: "ok")
                ]
            ),
            OutgoingContextMessage(sourceMessageID: "u2", role: .user, content: "Continue")
        ]

        let result = PreFlightMessageNormalizer.normalize(messages, isMistralTarget: true)
        // Synthetic error toolResult inserted for missing call 2 before "Continue"
        let allResults = result.messages.flatMap(\.toolResults)
        #expect(allResults.count == 2)
        #expect(allResults.contains(where: { $0.isError && $0.output.contains("interrupted") }))

        // Every toolCall and toolResult callID is strictly 9 Base62 chars and bijectively matched
        let base62Set = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        let callIDs = result.messages.flatMap(\.toolCalls).map(\.callID)
        let resultIDs = allResults.map(\.callID)
        #expect(Set(callIDs) == Set(resultIDs))
        #expect(Set(callIDs).count == 2)
        for id in callIDs {
            #expect(id.count == 9)
            #expect(id.unicodeScalars.allSatisfy { base62Set.contains($0) })
            #expect(result.toolCallIDMap[id] != nil)
        }
    }

    @Test("Resilience: ModelCooldownCircuitBreaker, WAIT-vs-STOP Retry-After, and Cloudflare HTML sanitizer")
    func resilienceCircuitBreakerAndSanitizer() async throws {
        let breaker = ModelCooldownCircuitBreaker()
        let key = ModelCooldownCircuitBreaker.cooldownKey(provider: "anthropic", modelID: "claude-sonnet-4-6")
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        await breaker.markRateLimited(key: key, duration: 30, now: t0)
        let remaining = await breaker.remainingCooldown(key: key, now: t0.addingTimeInterval(10))
        #expect(remaining == 20)
        #expect(await breaker.remainingCooldown(key: key, now: t0.addingTimeInterval(35)) == nil)

        // WAIT-vs-STOP honoring retry-after-ms and 60s cap
        let url = try #require(URL(string: "https://api.anthropic.com/v1/messages"))
        let shortResp = try #require(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: ["retry-after-ms": "1500"]
        ))
        #expect(BYOKRetryPolicy.evaluateWaitDecision(for: shortResp) == .wait(1.5))

        let longResp = try #require(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": "180"]
        ))
        if case .stopImmediately(let msg, let retryAfter) = BYOKRetryPolicy.evaluateWaitDecision(for: longResp) {
            #expect(retryAfter == 180)
            #expect(msg.contains("3 min"))
        } else {
            Issue.record("Expected .stopImmediately for Retry-After > 60s")
        }

        // Cloudflare WAF / HTML sanitizer
        let cfHTML = "<!DOCTYPE html><html><head><title>Just a moment...</title><script>var a=1;</script></head><body>Cloudflare Ray ID: 1234</body></html>"
        let sanitized = BYOKErrorSanitizer.sanitizeErrorBody(cfHTML)
        #expect(sanitized.isHTML == true)
        #expect(sanitized.isWAF == true)
        #expect(sanitized.text == "Just a moment...")

        let formatted = BYOKErrorSanitizer.formatHTTPError(
            statusCode: 403,
            rawBody: cfHTML,
            headers: ["cf-ray": "99abc-SJC", "server": "cloudflare"]
        )
        #expect(formatted.contains("Cloudflare WAF"))
        #expect(formatted.contains("99abc-SJC"))
    }

    // MARK: - Test Fixture Helper

    private func makeSamplePayload(
        messages: [OutgoingContextMessage],
        provider: ProviderID,
        modelID: String
    ) -> OutgoingContextPayload {
        OutgoingContextPayload(
            targetProvider: provider,
            modelID: modelID,
            systemInstructions: "You are Rivet.",
            messages: messages,
            breakdown: BudgetBreakdown(
                systemInstructionTokens: 10,
                toolSchemaTokens: 20,
                taskJournalTokens: 0,
                historyTokens: 50,
                attachmentTokens: 0,
                expectedToolResultTokens: 0,
                reservedOutputTokens: 1_000,
                reasoningBudgetTokens: 0,
                totalRequestTokens: 80,
                availableInputLimit: 100_000,
                isEstimated: true
            ),
            usage: TokenUsageSnapshot(
                activeContextTokens: 80,
                perTurnInputTokens: 80,
                perTurnOutputTokens: 0,
                totalConversationInputTokens: 80,
                totalConversationOutputTokens: 0,
                contextWindowLimit: 200_000,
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
}
