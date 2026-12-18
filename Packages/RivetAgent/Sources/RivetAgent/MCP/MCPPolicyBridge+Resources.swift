import Foundation
import RivetAnalysis
import RivetCore
import RivetEnvironment

extension MCPPolicyBridge {
    static let liveResourceDescriptors: [(uri: String, name: String, description: String)] = [
        (
            uri: "rivet://app/state",
            name: "App State",
            description: "Live Rivet UI navigation, appearance, agent mode, active project, and MCP bridge status."
        ),
        (
            uri: "rivet://project/overview",
            name: "Project Overview",
            description: "Active project descriptor, immutable Originals/, active comparison digests, and pinned findings."
        ),
        (
            uri: "rivet://evidence/index",
            name: "Evidence Index",
            description: "Indexed artifacts under Evidence/, comparison digests, and active search summary."
        ),
        (
            uri: "rivet://tasks/active",
            name: "Active Tasks",
            description: "Durable agent tasks, step receipts, and pending approval status."
        ),
        (
            uri: "rivet://environment/leases",
            name: "Environment Leases",
            description: "Execution backends, retention policies, active environment leases, recipes, and storage notes."
        ),
        (
            uri: "rivet://chat/context",
            name: "Chat Context",
            description: "Active model deployment, Store 3 token usage, retained context report, and attachments."
        )
    ]

    func handleResourcesList(
        request: MCPJSONRPCRequest,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
        var resources: [MCPJSONValue] = Self.liveResourceDescriptors.map { item in
            .object([
                "uri": .string(item.uri),
                "name": .string(item.name),
                "description": .string(item.description),
                "mimeType": .string("application/json")
            ])
        }

        let rootRel = request.params?["relativePath"]?.stringValue ?? "."
        let listResult = await executor.execute(
            toolName: "project.list_files",
            arguments: ["relativePath": rootRel, "maxEntries": "200"],
            context: context
        )
        guard listResult.succeeded else {
            let err = listResult.error ?? RivetStructuredError(
                code: "mcp.resources.list-failed",
                stage: "resources/list",
                message: listResult.summary
            )
            return .failure(id: request.id, code: -32004, message: err.message, data: structuredErrorJSON(err))
        }

        struct DecodedEntry: Decodable {
            let relativePath: String
            let isDirectory: Bool
            let byteSize: UInt64
        }
        struct DecodedList: Decodable {
            let entries: [DecodedEntry]
        }

        let entries = (try? JSONDecoder().decode(DecodedList.self, from: Data(listResult.structuredJSON.utf8)))?.entries ?? []
        let fileResources: [MCPJSONValue] = entries
            .filter { !$0.isDirectory }
            .map { entry in
                .object([
                    "uri": .string("\(Self.resourceURIPrefix)\(entry.relativePath)"),
                    "name": .string((entry.relativePath as NSString).lastPathComponent),
                    "mimeType": .string(inferMimeType(for: entry.relativePath)),
                    "size": .int(Int64(clamping: entry.byteSize))
                ])
            }
        resources.append(contentsOf: fileResources)
        return .success(id: request.id, result: .object(["resources": .array(resources)]))
    }

    func handleResourcesTemplatesList(request: MCPJSONRPCRequest) -> MCPJSONRPCResponse {
        let templates: [MCPJSONValue] = [
            .object([
                "uriTemplate": .string("rivet://workspace/{relativePath}"),
                "name": .string("Workspace File"),
                "description": .string("Read a bounded UTF-8 file inside the active Rivet project workspace."),
                "mimeType": .string("text/plain")
            ]),
            .object([
                "uriTemplate": .string("rivet://evidence/{artifactDigest}"),
                "name": .string("Artifact Evidence Index"),
                "description": .string("Query indexed FTS5/JSONL evidence records for a 64-character SHA-256 artifact digest."),
                "mimeType": .string("application/json")
            ]),
            .object([
                "uriTemplate": .string("rivet://tasks/{taskID}"),
                "name": .string("Durable Agent Task"),
                "description": .string("Read durable task status, scope summary, and verified step receipts by task ID."),
                "mimeType": .string("application/json")
            ])
        ]
        return .success(id: request.id, result: .object(["resourceTemplates": .array(templates)]))
    }

    func handleResourcesRead(
        request: MCPJSONRPCRequest,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
        guard let uri = request.params?["uri"]?.stringValue, !uri.isEmpty else {
            return .failure(
                id: request.id,
                code: -32602,
                message: "Invalid params: 'uri' is required for resources/read."
            )
        }

        // 1. Live structured JSON resources (6)
        switch uri {
        case "rivet://app/state":
            let snapshot: AppStateSnapshot
            if let bridge = context.appBridge {
                snapshot = await bridge.appStateSnapshot()
            } else {
                let descriptor = try? context.workspace.loadDescriptor()
                snapshot = AppStateSnapshot(
                    selectedMode: context.scope.mode,
                    activeProjectID: context.workspace.projectID,
                    activeProjectName: descriptor?.name ?? context.workspace.projectID,
                    mcpBridge: MCPBridgeStatusSnapshot(enabled: true, activeConnectionCount: activeConnectionCount())
                )
            }
            return encodeLiveJSONResource(uri: uri, requestID: request.id, value: snapshot)

        case "rivet://project/overview":
            let snapshot = await executor.resolveProjectOverview(context: context)
            return encodeLiveJSONResource(uri: uri, requestID: request.id, value: snapshot)

        case "rivet://evidence/index":
            let snapshot: EvidenceIndexSnapshot
            if let bridge = context.appBridge {
                snapshot = await bridge.evidenceIndexSnapshot()
            } else {
                snapshot = buildFallbackEvidenceIndexSnapshot(context: context)
            }
            return encodeLiveJSONResource(uri: uri, requestID: request.id, value: snapshot)

        case "rivet://tasks/active":
            let snapshot: TasksActiveSnapshot
            if let bridge = context.appBridge {
                snapshot = await bridge.tasksActiveSnapshot()
            } else {
                let store = context.taskStore ?? DurableTaskStore(workspace: context.workspace)
                let tasks = (try? await store.listTasks(projectID: context.workspace.projectID)) ?? []
                let runningCount = tasks.filter { $0.status == .running || $0.status == .queued || $0.status == .waiting }.count
                snapshot = TasksActiveSnapshot(
                    projectID: context.workspace.projectID,
                    activeTaskID: tasks.first?.id,
                    runningCount: runningCount,
                    tasks: tasks
                )
            }
            return encodeLiveJSONResource(uri: uri, requestID: request.id, value: snapshot)

        case "rivet://environment/leases":
            let snapshot = await executor.resolveEnvironmentSnapshot(context: context)
            return encodeLiveJSONResource(uri: uri, requestID: request.id, value: snapshot)

        case "rivet://chat/context":
            let snapshot: ChatContextSnapshot
            if let bridge = context.appBridge {
                snapshot = await bridge.chatContextSnapshot()
            } else {
                snapshot = ChatContextSnapshot(
                    projectID: context.workspace.projectID,
                    selectedMode: context.scope.mode
                )
            }
            return encodeLiveJSONResource(uri: uri, requestID: request.id, value: snapshot)

        default:
            break
        }

        // 2. Parameterized URI templates
        if uri.hasPrefix(Self.resourceURIPrefix) {
            let relPath = String(uri.dropFirst(Self.resourceURIPrefix.count))
            return await readWorkspaceFileResource(uri: uri, relativePath: relPath, requestID: request.id, context: context)
        }

        if uri.hasPrefix("rivet://evidence/") {
            let digest = String(uri.dropFirst("rivet://evidence/".count))
            return await readToolBackedJSONResource(
                uri: uri,
                toolName: "artifact.search_evidence",
                arguments: ["artifactDigest": digest, "limit": "50"],
                requestID: request.id,
                context: context
            )
        }

        if uri.hasPrefix("rivet://tasks/") {
            let taskID = String(uri.dropFirst("rivet://tasks/".count))
            return await readToolBackedJSONResource(
                uri: uri,
                toolName: "task.inspect",
                arguments: ["taskID": taskID],
                requestID: request.id,
                context: context
            )
        }

        return .failure(
            id: request.id,
            code: -32602,
            message: "Unsupported resource URI '\(uri)'. Use one of the listed rivet:// resources or templates."
        )
    }

    // MARK: - Private Resource Helpers

    private func encodeLiveJSONResource<T: Encodable>(
        uri: String,
        requestID: MCPJSONValue?,
        value: T
    ) -> MCPJSONRPCResponse {
        guard let jsonText = try? DeterministicToolExecutor.encodeJSON(value) else {
            return .failure(id: requestID, code: -32603, message: "Failed to encode live resource '\(uri)'.")
        }
        return .success(
            id: requestID,
            result: .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string("application/json"),
                        "text": .string(jsonText)
                    ])
                ])
            ])
        )
    }

    private func readWorkspaceFileResource(
        uri: String,
        relativePath: String,
        requestID: MCPJSONValue?,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
        let readResult = await executor.execute(
            toolName: "project.read_file",
            arguments: ["relativePath": relativePath],
            context: context
        )
        guard readResult.succeeded else {
            let err = readResult.error ?? RivetStructuredError(
                code: "mcp.resources.read-failed",
                stage: "resources/read",
                message: readResult.summary
            )
            let code = err.code.hasPrefix("agent.policy.") ? -32004 : -32602
            return .failure(id: requestID, code: code, message: err.message, data: structuredErrorJSON(err))
        }

        struct DecodedRead: Decodable {
            let content: String
            let sha256: String
        }
        let decoded = try? JSONDecoder().decode(DecodedRead.self, from: Data(readResult.structuredJSON.utf8))
        let text = decoded?.content ?? readResult.structuredJSON
        return .success(
            id: requestID,
            result: .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string(inferMimeType(for: relativePath)),
                        "text": .string(text)
                    ])
                ])
            ])
        )
    }

    private func readToolBackedJSONResource(
        uri: String,
        toolName: String,
        arguments: [String: String],
        requestID: MCPJSONValue?,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
        let result = await executor.execute(toolName: toolName, arguments: arguments, context: context)
        guard result.succeeded else {
            let err = result.error ?? RivetStructuredError(
                code: "mcp.resources.read-failed",
                stage: "resources/read",
                message: result.summary
            )
            let code = err.code.hasPrefix("agent.policy.") ? -32004 : -32602
            return .failure(id: requestID, code: code, message: err.message, data: structuredErrorJSON(err))
        }
        return .success(
            id: requestID,
            result: .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string("application/json"),
                        "text": .string(result.structuredJSON)
                    ])
                ])
            ])
        )
    }

    private func buildFallbackEvidenceIndexSnapshot(context: ToolExecutionContext) -> EvidenceIndexSnapshot {
        let evidenceRoot = context.workspace.url(for: .evidence)
        let fm = FileManager.default
        let originals = (try? context.workspace.listOriginals()) ?? []
        let originalsByDigest = Dictionary(uniqueKeysWithValues: originals.map { ($0.digest, $0) })
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        var summaries: [IndexedArtifactSummary] = []

        if fm.fileExists(atPath: evidenceRoot.path),
           let dirs = try? fm.contentsOfDirectory(atPath: evidenceRoot.path) {
            for digest in dirs.sorted() where SafePath.isSafeSingleComponent(digest) && !digest.hasPrefix(".") {
                let parserDir = evidenceRoot
                    .appendingPathComponent(digest, isDirectory: true)
                    .appendingPathComponent(parserSlug, isDirectory: true)
                let hasIndex = fm.fileExists(atPath: parserDir.appendingPathComponent("all.jsonl").path)
                    || fm.fileExists(atPath: parserDir.appendingPathComponent("manifest.json").path)
                let orig = originalsByDigest[digest]
                summaries.append(
                    IndexedArtifactSummary(
                        artifactDigest: digest,
                        artifactName: orig?.originalFilename ?? digest,
                        artifactKind: "artifact",
                        hasSearchIndex: hasIndex
                    )
                )
            }
        }
        let descriptor = try? context.workspace.loadDescriptor()
        return EvidenceIndexSnapshot(
            projectID: context.workspace.projectID,
            indexedArtifacts: summaries,
            latestComparisonBaselineDigest: descriptor?.activeBaselineDigest,
            latestComparisonCandidateDigest: descriptor?.activeCandidateDigest
        )
    }

    func mergeTaint(
        existing: TaintInspectionResult?,
        incoming: TaintInspectionResult
    ) -> TaintInspectionResult? {
        let baseContains = existing?.containsInjectionSignal ?? false
        if !baseContains && !incoming.containsInjectionSignal {
            return existing
        }
        var signals = existing?.matchedSignals ?? []
        for s in incoming.matchedSignals where !signals.contains(s) {
            signals.append(s)
        }
        let excerpt = (existing?.quarantinedExcerpt.isEmpty == false)
            ? (existing?.quarantinedExcerpt ?? "")
            : incoming.quarantinedExcerpt
        return TaintInspectionResult(
            containsInjectionSignal: true,
            matchedSignals: signals,
            quarantinedExcerpt: excerpt
        )
    }

    func structuredErrorJSON(_ error: RivetStructuredError) -> MCPJSONValue {
        var dict: [String: MCPJSONValue] = [
            "code": .string(error.code),
            "stage": .string(error.stage),
            "message": .string(error.message)
        ]
        if let next = error.nextAction {
            dict["nextAction"] = .string(next)
        }
        return .object(dict)
    }

    func inferMimeType(for relativePath: String) -> String {
        switch (relativePath as NSString).pathExtension.lowercased() {
        case "swift": return "text/x-swift"
        case "json", "jsonl": return "application/json"
        case "md": return "text/markdown"
        case "plist", "xml", "xcprivacy": return "application/xml"
        case "txt", "strings": return "text/plain"
        default: return "application/octet-stream"
        }
    }
}
