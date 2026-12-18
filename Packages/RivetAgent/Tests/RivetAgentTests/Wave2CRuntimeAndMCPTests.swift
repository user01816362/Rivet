import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetEnvironment
import RivetWorkbench
import Testing

/// Atomic turn counter for mock multi-turn BYOK streaming tests (Swift 6 Sendable).
private final class MockTurnCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

@Suite("Wave 2C Live MCP 2026-07-28 Resources & AgentTurnOrchestrator Tests")
struct Wave2CRuntimeAndMCPTests {
    private func makeTempWorkspace() throws -> (URL, ProjectWorkspaceLayout) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-wave2c-mcp-\(UUID().uuidString.lowercased())", isDirectory: true)
        let workspace = ProjectWorkspaceLayout(rootURL: dir, projectID: "atlas-wave2c")
        try workspace.ensureStructure()
        try AtlasFixtureBuilder.writeSourceTree(at: workspace.url(for: .source))
        return (dir, workspace)
    }

    private func makeScope(
        mode: AgentMode,
        projectID: String = "atlas-wave2c",
        taskID: String = "task-wave2c"
    ) -> TaskAuthorizationScope {
        TaskAuthorizationScope(taskID: taskID, projectID: projectID, mode: mode)
    }

    // MARK: - Part 5: Live MCP 2026-07-28 Resources, Templates & Host-Approved Tool Call

    @Test("MCP bridge serves all 6 live JSON resources, resources/templates/list, and host-approved tools/call")
    func verifiesLiveMCPResourcesTemplatesAndHostApproval() async throws {
        let (tempDir, workspace) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = MockAppControlBridge(projectID: workspace.projectID)
        let mcp = MCPPolicyBridge()
        let meta = MCPRequestMetadata(
            connectionID: "mcp-wave2c",
            hostHeader: "127.0.0.1:4110",
            originHeader: "http://127.0.0.1:4110"
        )

        let expContext = ToolExecutionContext(
            workspace: workspace,
            taskID: "mcp-exp-task",
            scope: makeScope(mode: .experiment, projectID: workspace.projectID, taskID: "mcp-exp-task"),
            appBridge: bridge
        )

        // 1. resources/list includes all 6 live JSON resources, and each resolves cleanly via resources/read
        let listResp = await mcp.handleRequest(
            MCPJSONRPCRequest(id: .int(1), method: "resources/list"),
            metadata: meta,
            context: expContext
        )
        #expect(listResp.error == nil)
        let listResources = try #require(listResp.result?.objectValue?["resources"]?.arrayValue)
        let liveURIs = [
            "rivet://app/state",
            "rivet://project/overview",
            "rivet://evidence/index",
            "rivet://tasks/active",
            "rivet://environment/leases",
            "rivet://chat/context"
        ]
        for uri in liveURIs {
            #expect(listResources.contains { $0.objectValue?["uri"]?.stringValue == uri })
            let readResp = await mcp.handleRequest(
                MCPJSONRPCRequest(id: .string("read-\(uri)"), method: "resources/read", params: ["uri": .string(uri)]),
                metadata: meta,
                context: expContext
            )
            #expect(readResp.error == nil)
            let contents = try #require(readResp.result?.objectValue?["contents"]?.arrayValue)
            #expect(contents.first?.objectValue?["mimeType"]?.stringValue == "application/json")
            let text = try #require(contents.first?.objectValue?["text"]?.stringValue)
            #expect(text.hasPrefix("{"))
        }

        // 2. resources/templates/list returns all 3 URI templates
        let tmplResp = await mcp.handleRequest(
            MCPJSONRPCRequest(id: .int(2), method: "resources/templates/list"),
            metadata: meta,
            context: expContext
        )
        #expect(tmplResp.error == nil)
        let templates = try #require(tmplResp.result?.objectValue?["resourceTemplates"]?.arrayValue)
        #expect(templates.contains { $0.objectValue?["uriTemplate"]?.stringValue == "rivet://workspace/{relativePath}" })
        #expect(templates.contains { $0.objectValue?["uriTemplate"]?.stringValue == "rivet://evidence/{artifactDigest}" })
        #expect(templates.contains { $0.objectValue?["uriTemplate"]?.stringValue == "rivet://tasks/{taskID}" })

        // 3. Host-approved MCP tools/call: Experiment mode pauses on Source/ edit, delegates to appBridge!
        let patchRequest = MCPJSONRPCRequest(
            id: .int(3),
            method: "tools/call",
            params: [
                "name": .string("workbench__patch_source_text"),
                "arguments": .object([
                    "relativePath": .string("Source/Sources/AtlasCore/AtlasConfig.swift"),
                    "oldText": .string("embedDebugSymbolsBlob = true"),
                    "newText": .string("embedDebugSymbolsBlob = false")
                ])
            ]
        )

        // When user denies -> JSON-RPC -32004
        await bridge.setNextApprovalDecision(false)
        let deniedResp = await mcp.handleRequest(patchRequest, metadata: meta, context: expContext)
        #expect(deniedResp.error?.code == -32004)
        #expect(await bridge.recordedApprovalRequests().count == 1)

        // When user approves -> re-executes single call and succeeds!
        await bridge.setNextApprovalDecision(true)
        let approvedResp = await mcp.handleRequest(patchRequest, metadata: meta, context: expContext)
        #expect(approvedResp.error == nil)
        #expect(approvedResp.result?.objectValue?["toolName"]?.stringValue == "workbench.patch_source_text")
        #expect(await bridge.recordedApprovalRequests().count == 2)
    }

    // MARK: - Part 4: AgentTurnOrchestrator & FoundationModels Output Truncation

    @Test("AgentTurnOrchestrator handles offline deterministic routing, honest Apple unavailable notice, and 1600-char FM truncation")
    func verifiesOfflineAndAppleOnDeviceOrchestration() async throws {
        let (tempDir, workspace) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = MockAppControlBridge(projectID: workspace.projectID)
        let ctx = ToolExecutionContext(workspace: workspace, taskID: "t-orch", scope: makeScope(mode: .inspect), appBridge: bridge)
        let deployment = ModelDeploymentRecord(
            id: "apple-on-device",
            provider: .appleOnDevice,
            endpointURL: nil,
            exactModel: "apple-foundation-models",
            streamingProtocol: .appleFoundationModels,
            supportsTools: true,
            contextWindowTokens: 4_096,
            maxOutputTokens: 1_024,
            supportedEfforts: [.auto],
            supportsNativeCompaction: false,
            retentionPolicySummary: "On-device only",
            lastVerifiedDate: "2026-12-18",
            isLocal: true
        )
        let orchestrator = AgentTurnOrchestrator(
            localAvailabilityProbe: {
                .unavailable(reason: "Test host has no Apple Intelligence model.", nextStep: "Use offline tools.")
            }
        )

        // 1. aiEnabled == false -> deterministic offline route
        let offlineReq = AgentTurnRequest(
            prompt: "List files in workspace",
            aiEnabled: false,
            deployment: deployment,
            transcript: ChatTranscriptStore(conversationID: workspace.projectID),
            journal: TaskJournalStore(conversationID: workspace.projectID)
        )
        let offlineResult = await orchestrator.runTurn(request: offlineReq, context: ctx)
        #expect(offlineResult.route == .offlineDeterministic)
        #expect(offlineResult.stopReason == .completed)
        #expect(offlineResult.toolReceipts.first?.toolName == "project.list_files")

        // 2. .appleOnDevice when unavailable -> honest providerUnavailable notice, NEVER cloud fallback
        let localReq = AgentTurnRequest(
            prompt: "Inspect project",
            aiEnabled: true,
            deployment: deployment,
            transcript: ChatTranscriptStore(conversationID: workspace.projectID),
            journal: TaskJournalStore(conversationID: workspace.projectID)
        )
        let localResult = await orchestrator.runTurn(request: localReq, context: ctx)
        #expect(localResult.route == .appleOnDevice)
        #expect(localResult.stopReason == .providerUnavailable)
        #expect(localResult.error?.code == "chat.provider.local-unavailable")

        // 3. FoundationModelsToolFormatter truncates cleanly at <= 1,600 chars
        let huge = String(repeating: "A", count: 5_000)
        let truncated = FoundationModelsToolFormatter.truncateOutput(huge, toolName: "project.read_file")
        #expect(truncated.count <= FoundationModelsToolFormatter.maxToolOutputCharacters)
        #expect(truncated.contains("truncated"))
    }

    @Test("AgentTurnOrchestrator multi-turn BYOK loop executes tool calls, pauses for host approval, and feeds tool results back")
    func verifiesBYOKMultiTurnToolLoopAndApproval() async throws {
        let (tempDir, workspace) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = MockAppControlBridge(projectID: workspace.projectID)
        await bridge.setNextApprovalDecision(true)

        let expCtx = ToolExecutionContext(
            workspace: workspace,
            taskID: "t-byok-multi",
            scope: makeScope(mode: .experiment, projectID: workspace.projectID, taskID: "t-byok-multi"),
            appBridge: bridge
        )

        let turnCounter = MockTurnCounter()
        let orchestrator = AgentTurnOrchestrator(
            streamFactory: { _, _, _, _, _ in
                let turnNum = turnCounter.next()
                return AsyncThrowingStream { continuation in
                    if turnNum == 1 {
                        continuation.yield(.toolCallFinal(
                            messageID: "msg-1",
                            contentIndex: 0,
                            callID: "call-1",
                            toolName: "workbench.patch_source_text",
                            argumentsJSON: "{\"relativePath\":\"Source/Sources/AtlasCore/AtlasConfig.swift\",\"oldText\":\"embedDebugSymbolsBlob = true\",\"newText\":\"embedDebugSymbolsBlob = false\"}"
                        ))
                        continuation.yield(.completed(messageID: "msg-1", finishReason: "tool_calls"))
                    } else {
                        continuation.yield(.textDelta(messageID: "msg-2", contentIndex: 0, delta: "Patched AtlasConfig.swift successfully."))
                        continuation.yield(.completed(messageID: "msg-2", finishReason: "stop"))
                    }
                    continuation.finish()
                }
            }
        )

        let localOpenAIDeployment = ModelDeploymentRecord(
            id: "local-test",
            provider: .customOpenAICompatible,
            endpointURL: URL(string: "http://127.0.0.1:11434/v1/chat/completions"),
            exactModel: "qwen2.5-coder",
            streamingProtocol: .openAIChatCompletionsSSE,
            supportsTools: true,
            contextWindowTokens: 32_768,
            maxOutputTokens: 2_048,
            supportedEfforts: [.auto],
            supportsNativeCompaction: false,
            retentionPolicySummary: "Local loopback only",
            lastVerifiedDate: "2026-12-18",
            isLocal: true
        )

        let req = AgentTurnRequest(
            prompt: "Disable embedDebugSymbolsBlob in AtlasConfig.swift",
            aiEnabled: true,
            deployment: localOpenAIDeployment,
            transcript: ChatTranscriptStore(conversationID: workspace.projectID),
            journal: TaskJournalStore(conversationID: workspace.projectID),
            exposedToolNames: ["workbench.patch_source_text"]
        )

        let result = await orchestrator.runTurn(request: req, context: expCtx)
        #expect(result.route == .byokStreaming)
        #expect(result.stopReason == .completed)
        #expect(result.turnsExecuted == 2)
        #expect(result.toolReceipts.count == 1)
        #expect(result.toolReceipts.first?.succeeded == true)
        #expect(result.assistantText.contains("Patched AtlasConfig.swift"))
        #expect(await bridge.recordedApprovalRequests().count == 1)
    }
}
