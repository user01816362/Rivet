import Foundation
import RivetAgent
import RivetChat
import RivetCore
import RivetWorkbench
import Testing

/// Lock-protected collector for Swift 6 Sendable test assertions.
private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

@Suite("Productivity Tools, Partial Scanner, Clarification, Steering & Fresh Eyes Tests")
struct ProductivityToolsAndSteeringTests {
    private func makeWorkspace() throws -> (URL, ProjectWorkspaceLayout) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-prod-\(UUID().uuidString.lowercased())", isDirectory: true)
        let workspace = ProjectWorkspaceLayout(rootURL: dir, projectID: "prod-tests")
        try workspace.ensureStructure()
        try AtlasFixtureBuilder.writeSourceTree(at: workspace.url(for: .source))
        return (dir, workspace)
    }

    private func makeLocalDeployment() -> ModelDeploymentRecord {
        ModelDeploymentRecord(
            id: "local-test",
            provider: .customOpenAICompatible,
            endpointURL: URL(string: "http://127.0.0.1:11434/v1/chat/completions"),
            exactModel: "qwen2.5-coder",
            streamingProtocol: .openAIChatCompletionsSSE,
            supportsTools: true,
            contextWindowTokens: 32_768,
            maxOutputTokens: 2_048,
            supportedEfforts: [.auto, .low],
            supportsNativeCompaction: false,
            retentionPolicySummary: "Local loopback only",
            lastVerifiedDate: "2026-12-19",
            isLocal: true
        )
    }

    // MARK: - 1. Registry Expansion (94 -> 99) & MCP Exposure

    @Test("Tool registry expands cleanly to 99 unique bijective tools exposed via MCP tools/list")
    func verifies99ToolsAndMCPExposure() async throws {
        let (tempDir, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let registry = TypedToolRegistry.default
        #expect(registry.tools.count == 99)

        let expectedNewTools = [
            "agent.ask_user",
            "docs.apple_lookup",
            "project.notes",
            "analysis.sqlite_query",
            "workbench.arm64_patch_preset"
        ]
        for name in expectedNewTools {
            let def = try #require(registry.tool(named: name))
            #expect(MCPToolNameCodec.isBijectiveCanonicalName(def.name))
            let wire = MCPToolNameCodec.encode(def.name)
            #expect(wire.count <= 64)
            #expect(MCPToolNameCodec.decode(wire) == def.name)
        }

        let mcp = MCPPolicyBridge()
        let scope = TaskAuthorizationScope(taskID: "t-mcp-99", projectID: workspace.projectID, mode: .inspect)
        let ctx = ToolExecutionContext(workspace: workspace, taskID: "t-mcp-99", scope: scope)
        let meta = MCPRequestMetadata(connectionID: "conn-99", hostHeader: "127.0.0.1:4110")

        let resp = await mcp.handleRequest(
            MCPJSONRPCRequest(id: .int(1), method: "tools/list"),
            metadata: meta,
            context: ctx
        )
        #expect(resp.error == nil)
        let mcpTools = try #require(resp.result?.objectValue?["tools"]?.arrayValue)
        #expect(mcpTools.count == 99)
        for name in expectedNewTools {
            let wire = MCPToolNameCodec.encode(name)
            #expect(mcpTools.contains { $0.objectValue?["name"]?.stringValue == wire })
        }
    }

    // MARK: - 2. PartialToolInputScanner

    @Test("PartialToolInputScanner parses truncated JSON mid-stream, redacts secrets, and ignores non-write tools")
    func verifiesPartialToolInputScanner() throws {
        // Truncated JSON with unclosed string, escaped newlines, and trailing backslash
        let partialJSON = """
        {"relativePath": "Source/Parser.swift", "newContent": "import Foundation\\nlet a = 1\\nlet token = \\"sk-ant-1234567890abcdef123456\\"\\nlet b = 2\\nfunc run() {\\
        """

        let preview = try #require(
            PartialToolInputScanner.scan(
                callID: "call-42",
                toolName: "workbench__write_file",
                partialArgumentsJSON: partialJSON,
                maxTailLines: 3
            )
        )
        #expect(preview.callID == "call-42")
        #expect(preview.toolName == "workbench.write_file")
        #expect(preview.filePath == "Source/Parser.swift")
        #expect(preview.lineCount == 5)
        #expect(preview.byteCount > 0)
        #expect(preview.tailLines.count == 3)
        #expect(preview.tailLines.last == "func run() {")
        #expect(!preview.tailLines.joined(separator: "\n").contains("sk-ant-1234567890abcdef123456"))

        // Supports arm64_patch_preset as well
        let arm64Partial = "{\"relativePath\":\"Builds/libTest.dylib\",\"preset\":\"nop\",\"expected_hex\":\"00 00 00"
        let arm64Preview = try #require(
            PartialToolInputScanner.scan(
                callID: "call-arm",
                toolName: "workbench.arm64_patch_preset",
                partialArgumentsJSON: arm64Partial
            )
        )
        #expect(arm64Preview.filePath == "Builds/libTest.dylib")
        #expect(arm64Preview.byteCount > 0)

        // Non-previewable tools return nil
        #expect(
            PartialToolInputScanner.scan(
                callID: "call-ro",
                toolName: "project.overview",
                partialArgumentsJSON: "{}"
            ) == nil
        )
    }

    // MARK: - 3. AgentClarificationModels & agent.ask_user

    @Test("AgentClarificationRequest enforces 1-4 questions and agent.ask_user pauses/resumes orchestrator cleanly")
    func verifiesClarificationModelsAndAskUserTool() async throws {
        let (tempDir, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Validation: 0 questions and 5 questions fail
        #expect(throws: RivetAgentError.self) {
            _ = try AgentClarificationRequest.parse(title: "Empty", questionsJSON: "[]")
        }
        let fiveQuestions = """
        [
            {"id":"q1","prompt":"One?"},
            {"id":"q2","prompt":"Two?"},
            {"id":"q3","prompt":"Three?"},
            {"id":"q4","prompt":"Four?"},
            {"id":"q5","prompt":"Five?"}
        ]
        """
        #expect(throws: RivetAgentError.self) {
            _ = try AgentClarificationRequest.parse(title: "Too many", questionsJSON: fiveQuestions)
        }

        // Valid 2-question payload works in headless mode (pending_user_input)
        let validJSON = """
        [
            {"id":"target","prompt":"Which build slice?","options":["arm64","x86_64"],"allowsMultipleSelection":false,"allowsFreeText":false},
            {"id":"scope","prompt":"Any extra notes?","options":[],"allowsMultipleSelection":false,"allowsFreeText":true}
        ]
        """
        let executor = DeterministicToolExecutor()
        let inspectScope = TaskAuthorizationScope(taskID: "t-ask", projectID: workspace.projectID, mode: .inspect)
        let headlessCtx = ToolExecutionContext(workspace: workspace, taskID: "t-ask", scope: inspectScope)

        let pendingResult = await executor.execute(
            toolName: "agent.ask_user",
            arguments: ["title": "Select Slice", "questionsJSON": validJSON],
            context: headlessCtx
        )
        #expect(pendingResult.succeeded)
        #expect(pendingResult.structuredJSON.contains("pending_user_input"))

        // Interactive AgentTurnOrchestrator run: tool 1 -> agent.ask_user -> resumes with answer!
        let turnBox = LockedBox(0)
        let clarificationEvents = LockedBox<[AgentClarificationRequest]>([])
        let orchestrator = AgentTurnOrchestrator(
            streamFactory: { payload, _, _, _, _ in
                let turnNum = turnBox.withLock { $0 += 1; return $0 }
                return AsyncThrowingStream { continuation in
                    if turnNum == 1 {
                        continuation.yield(.toolCallFinal(
                            messageID: "m1",
                            contentIndex: 0,
                            callID: "c-ask",
                            toolName: "agent.ask_user",
                            argumentsJSON: "{\"title\":\"Slice Choice\",\"questionsJSON\":\"[{\\\"id\\\":\\\"slice\\\",\\\"prompt\\\":\\\"Pick slice\\\",\\\"options\\\":[\\\"arm64\\\",\\\"x86_64\\\"]}]\"}"
                        ))
                        continuation.yield(.completed(messageID: "m1", finishReason: "tool_calls"))
                    } else {
                        let sawAnswer = payload.messages.contains { msg in
                            msg.toolResults.contains { $0.output.contains("arm64") }
                        }
                        let reply = sawAnswer ? "Continuing with arm64 slice." : "Missing answer."
                        continuation.yield(.textDelta(messageID: "m2", contentIndex: 0, delta: reply))
                        continuation.yield(.completed(messageID: "m2", finishReason: "stop"))
                    }
                    continuation.finish()
                }
            }
        )

        let req = AgentTurnRequest(
            prompt: "Inspect Mach-O slice",
            deployment: makeLocalDeployment(),
            transcript: ChatTranscriptStore(conversationID: workspace.projectID),
            journal: TaskJournalStore(conversationID: workspace.projectID),
            exposedToolNames: ["agent.ask_user"]
        )
        let turnResult = await orchestrator.runTurn(
            request: req,
            context: headlessCtx,
            requestClarification: { clarificationReq in
                AgentClarificationResponse(
                    requestID: clarificationReq.id,
                    answers: ["slice": ["arm64"]],
                    freeTextByQuestionID: [:],
                    wasCancelled: false
                )
            }
        ) { event in
            if case .clarificationRequested(let req) = event {
                clarificationEvents.withLock { $0.append(req) }
            }
        }

        #expect(turnResult.stopReason == .completed)
        #expect(turnResult.turnsExecuted == 2)
        #expect(turnResult.assistantText.contains("arm64"))
        #expect(clarificationEvents.withLock { $0.count } == 1)
    }

    // MARK: - 4. Configurable Turn Budget, Mid-Run Steering, Live Preview & Retry Notice

    @Test("Orchestrator supports configurable maxToolTurns (>6), mid-run steering, live write previews, and retry notices")
    func verifiesConfigurableTurnsSteeringPreviewAndRetry() async throws {
        let (tempDir, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(AgentTurnOrchestrator().maxToolTurns == 25)
        #expect(AgentTurnOrchestrator(maxToolTurns: 0).maxToolTurns == 1)
        #expect(AgentTurnOrchestrator(maxToolTurns: 250).maxToolTurns == 100)

        let callCount = LockedBox(0)
        let queuedSteers = LockedBox<[String]>(["Focus strictly on AtlasConfig.swift"])
        let sawSteerOnLaterTurn = LockedBox(false)
        let previews = LockedBox<[ToolInputLivePreview]>([])
        let retries = LockedBox<[(Int, Double, String)]>([])

        let orchestrator = AgentTurnOrchestrator(
            maxToolTurns: 12,
            streamFactory: { payload, _, _, _, _ in
                let invocation = callCount.withLock { $0 += 1; return $0 }
                if payload.messages.contains(where: { $0.role == .user && $0.text.contains("Focus strictly on AtlasConfig.swift") }) {
                    sawSteerOnLaterTurn.withLock { $0 = true }
                }
                // Invocation 1 throws retryable HTTP 429 -> triggers .retryNotice and retries cleanly!
                if invocation == 1 {
                    throw BYOKStreamingError.httpError(statusCode: 429, message: "Rate limit exceeded")
                }
                return AsyncThrowingStream { continuation in
                    let logicalTurn = invocation - 1
                    if logicalTurn <= 7 {
                        // Emit streaming partial deltas on turn 1 to exercise PartialToolInputScanner!
                        if logicalTurn == 1 {
                            continuation.yield(.toolCallDelta(
                                messageID: "m-\(logicalTurn)",
                                contentIndex: 0,
                                callID: "call-\(logicalTurn)",
                                toolName: "workbench.write_file",
                                argumentsDelta: "{\"relativePath\":\"Changes/Note.txt\",\"content\":\"Line 1\\n"
                            ))
                            continuation.yield(.toolCallDelta(
                                messageID: "m-\(logicalTurn)",
                                contentIndex: 0,
                                callID: "call-\(logicalTurn)",
                                toolName: nil,
                                argumentsDelta: "Line 2\"}"
                            ))
                        }
                        continuation.yield(.toolCallFinal(
                            messageID: "m-\(logicalTurn)",
                            contentIndex: 0,
                            callID: "call-list-\(logicalTurn)",
                            toolName: "project.list_files",
                            argumentsJSON: "{\"relativePath\":\"Source\"}"
                        ))
                        continuation.yield(.completed(messageID: "m-\(logicalTurn)", finishReason: "tool_calls"))
                    } else {
                        continuation.yield(.textDelta(messageID: "m-final", contentIndex: 0, delta: "Completed 8 turns smoothly."))
                        continuation.yield(.completed(messageID: "m-final", finishReason: "stop"))
                    }
                    continuation.finish()
                }
            },
            drainQueuedSteers: {
                queuedSteers.withLock { items in
                    let drained = items
                    items.removeAll()
                    return drained
                }
            },
            maxStreamRetries: 2,
            retryBaseDelaySeconds: 0.0
        )

        let scope = TaskAuthorizationScope(taskID: "t-steer", projectID: workspace.projectID, mode: .inspect)
        let ctx = ToolExecutionContext(workspace: workspace, taskID: "t-steer", scope: scope)
        let req = AgentTurnRequest(
            prompt: "Run multi-step audit",
            deployment: makeLocalDeployment(),
            transcript: ChatTranscriptStore(conversationID: workspace.projectID),
            journal: TaskJournalStore(conversationID: workspace.projectID),
            exposedToolNames: ["project.list_files"]
        )

        let result = await orchestrator.runTurn(request: req, context: ctx) { event in
            switch event {
            case .toolInputPreview(let preview):
                previews.withLock { $0.append(preview) }
            case .retryNotice(let attempt, let delay, let reason):
                retries.withLock { $0.append((attempt, delay, reason)) }
            default:
                break
            }
        }

        #expect(result.stopReason == .completed)
        #expect(result.turnsExecuted == 8)
        #expect(sawSteerOnLaterTurn.withLock { $0 } == true)
        #expect(!previews.withLock { $0 }.isEmpty)
        #expect(previews.withLock { $0.last?.filePath } == "Changes/Note.txt")
        #expect(retries.withLock { $0.count } == 1)
    }

    // MARK: - 5. FreshEyesReviewService

    @Test("FreshEyesReviewService redacts review prompts, parses JSON/fallback responses, and builds fix prompts")
    func verifiesFreshEyesReviewService() {
        let diff = UnifiedDiffEngine.computeDiff(
            oldText: "let apiKey = \"sk-ant-1234567890abcdef123456\"\nlet x = 1\n",
            newText: "let apiKey = \"sk-ant-1234567890abcdef123456\"\nlet x = data[0]\n",
            filePath: "Source/Reader.swift"
        )
        let (prompt, fileCount) = FreshEyesReviewService.buildReviewPrompt(
            diffs: [diff],
            projectNotes: "Check slice indexing"
        )
        #expect(fileCount == 1)
        #expect(!prompt.contains("sk-ant-1234567890abcdef123456"))
        #expect(prompt.contains("Source/Reader.swift"))

        // Fenced JSON response parsing
        let fencedJSON = """
        ```json
        {
          "summary": "Found 2 items.",
          "findings": [
            {
              "severity": "critical",
              "filePath": "Source/Reader.swift",
              "lineNumber": 2,
              "title": "Assumes Data startIndex == 0",
              "explanation": "Subdata slices can have non-zero startIndex and trap.",
              "suggestedFix": "Index using data[data.startIndex] or Data(data)."
            },
            {
              "severity": "suggestion",
              "filePath": "Source/Reader.swift",
              "title": "Prefer descriptive name",
              "explanation": "Rename x to firstByte.",
              "isSelected": false
            }
          ]
        }
        ```
        """
        let parsed = FreshEyesReviewService.parseResponse(fencedJSON, reviewedFileCount: 1)
        #expect(parsed.reviewedFileCount == 1)
        #expect(parsed.summary == "Found 2 items.")
        #expect(parsed.findings.count == 2)
        #expect(parsed.findings[0].severity == .critical)
        #expect(parsed.findings[0].lineNumber == 2)
        #expect(parsed.findings[0].isSelected == true)
        #expect(parsed.findings[1].severity == .suggestion)
        #expect(parsed.findings[1].isSelected == false)

        // Plain-text graceful fallback
        let fallback = FreshEyesReviewService.parseResponse(
            "Review summary:\n- Warning: unchecked integer overflow in offset calculation.",
            reviewedFileCount: 1
        )
        #expect(fallback.findings.count == 1)
        #expect(fallback.findings[0].severity == .warning)

        // buildFixPrompt includes ONLY user-selected findings
        let fixPrompt = FreshEyesReviewService.buildFixPrompt(selectedFindings: parsed.findings)
        #expect(fixPrompt.contains("Assumes Data startIndex == 0"))
        #expect(fixPrompt.contains("Source/Reader.swift:2"))
        #expect(!fixPrompt.contains("Prefer descriptive name"))
    }
}
