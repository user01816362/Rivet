import Foundation
import RivetCore

/// MCP 2026-07-28 JSON-RPC 2.0 policy bridge exposing Rivet's typed tools and workspace resources
/// strictly over loopback (`localhost` / `127.0.0.1` / `[::1]`), capped at 16 concurrent connections,
/// with bijective `.` <-> `__` tool-name encoding and full `PermissionPolicyEngine` inheritance.
public actor MCPPolicyBridge {
    public static let protocolVersion = "2026-07-28"
    public static let maxConcurrentConnections = 16
    public static let resourceURIPrefix = "rivet://workspace/"

    let executor: DeterministicToolExecutor
    private var activeConnections: Set<String> = []

    public init(executor: DeterministicToolExecutor = DeterministicToolExecutor()) {
        self.executor = executor
    }

    // MARK: - Connection Concurrency Tracking (Cap <= 16)

    /// Attempts to register a loopback connection. Returns `false` if the 16-connection cap is full.
    @discardableResult
    public func openConnection(id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if activeConnections.contains(trimmed) {
            return true
        }
        guard activeConnections.count < Self.maxConcurrentConnections else {
            return false
        }
        activeConnections.insert(trimmed)
        return true
    }

    /// Releases a previously registered connection slot.
    public func closeConnection(id: String) {
        activeConnections.remove(id)
    }

    /// Returns the number of currently active tracked MCP connections.
    public func activeConnectionCount() -> Int {
        activeConnections.count
    }

    // MARK: - JSON-RPC 2.0 Entry Points

    /// Parses raw JSON-RPC 2.0 request bytes and returns encoded JSON-RPC 2.0 response bytes.
    public func handleRawJSON(
        _ rawData: Data,
        metadata: MCPRequestMetadata,
        context: ToolExecutionContext
    ) async -> Data {
        let decoder = JSONDecoder()
        let response: MCPJSONRPCResponse
        do {
            let request = try decoder.decode(MCPJSONRPCRequest.self, from: rawData)
            response = await handleRequest(request, metadata: metadata, context: context)
        } catch {
            response = .failure(
                id: nil,
                code: -32700,
                message: "Parse error: invalid JSON-RPC 2.0 payload (\(error.localizedDescription))."
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(response)) ?? Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32603,\"message\":\"Internal encode error\"}}".utf8)
    }

    /// Handles a single MCP 2026-07-28 JSON-RPC 2.0 request enforcing loopback transport security,
    /// concurrent connection caps, and workspace permission policy.
    public func handleRequest(
        _ request: MCPJSONRPCRequest,
        metadata: MCPRequestMetadata,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
        // 1. Validate JSON-RPC version
        guard request.jsonrpc == "2.0" else {
            return .failure(
                id: request.id,
                code: -32600,
                message: "Invalid Request: expected jsonrpc '2.0'."
            )
        }

        // 2. Enforce strict loopback Host & Origin validation
        if let transportError = MCPLoopbackValidator.validate(metadata: metadata) {
            return .failure(
                id: request.id,
                code: -32001,
                message: transportError.message,
                data: structuredErrorJSON(transportError)
            )
        }

        // 3. Enforce max 16 concurrent connections cap
        guard openConnection(id: metadata.connectionID) else {
            let limitError = RivetStructuredError(
                code: "mcp.security.connection-limit-exceeded",
                stage: "mcp-transport",
                message: "Rejected MCP connection '\(metadata.connectionID)': maximum of \(Self.maxConcurrentConnections) concurrent loopback connections reached.",
                nextAction: "Close an idle MCP client connection before opening a new one."
            )
            return .failure(
                id: request.id,
                code: -32003,
                message: limitError.message,
                data: structuredErrorJSON(limitError)
            )
        }

        // 4. Route MCP 2026-07-28 methods
        switch request.method {
        case "initialize":
            return handleInitialize(request: request, context: context)
        case "tools/list":
            return handleToolsList(request: request)
        case "tools/call":
            return await handleToolsCall(request: request, context: context)
        case "resources/list":
            return await handleResourcesList(request: request, context: context)
        case "resources/templates/list":
            return handleResourcesTemplatesList(request: request)
        case "resources/read":
            return await handleResourcesRead(request: request, context: context)
        default:
            return .failure(
                id: request.id,
                code: -32601,
                message: "Method not found: '\(request.method)'."
            )
        }
    }

    // MARK: - Method Handlers

    private func handleInitialize(
        request: MCPJSONRPCRequest,
        context: ToolExecutionContext
    ) -> MCPJSONRPCResponse {
        let result: MCPJSONValue = .object([
            "protocolVersion": .string(Self.protocolVersion),
            "serverInfo": .object([
                "name": .string("Rivet"),
                "version": .string("1.0.0")
            ]),
            "capabilities": .object([
                "tools": .object(["listChanged": .bool(false)]),
                "resources": .object([
                    "subscribe": .bool(false),
                    "listChanged": .bool(false)
                ])
            ]),
            "workspacePolicy": .object([
                "projectID": .string(context.workspace.projectID),
                "mode": .string(context.scope.mode.rawValue),
                "networkOptOut": .bool(context.projectNetworkOptOut),
                "maxConcurrentConnections": .int(Int64(Self.maxConcurrentConnections))
            ])
        ])
        return .success(id: request.id, result: result)
    }

    private func handleToolsList(request: MCPJSONRPCRequest) -> MCPJSONRPCResponse {
        let encodeNames = request.params?["encodeDottedNames"]?.boolValue ?? true
        let toolObjects: [MCPJSONValue] = executor.registry.tools.map { tool in
            var properties: [String: MCPJSONValue] = [:]
            var required: [MCPJSONValue] = []
            for param in tool.parameters {
                var prop: [String: MCPJSONValue] = [
                    "type": .string(param.type),
                    "description": .string(param.description)
                ]
                if let enumVals = param.enumValues {
                    prop["enum"] = .array(enumVals.map { .string($0) })
                }
                properties[param.name] = .object(prop)
                if param.isRequired {
                    required.append(.string(param.name))
                }
            }

            let wireName = encodeNames ? MCPToolNameCodec.encode(tool.name) : tool.name
            return .object([
                "name": .string(wireName),
                "description": .string(tool.summary),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object(properties),
                    "required": .array(required)
                ]),
                "annotations": .object([
                    "canonicalName": .string(tool.name),
                    "domain": .string(tool.domain),
                    "version": .string(tool.version),
                    "sideEffect": .string(tool.sideEffect.rawValue),
                    "readOnlyHint": .bool(tool.sideEffect == .readOnly)
                ])
            ])
        }
        return .success(id: request.id, result: .object(["tools": .array(toolObjects)]))
    }

    private func handleToolsCall(
        request: MCPJSONRPCRequest,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
        guard let rawName = request.params?["name"]?.stringValue,
              !rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(
                id: request.id,
                code: -32602,
                message: "Invalid params: 'name' is required for tools/call."
            )
        }

        let canonicalName = MCPToolNameCodec.decode(rawName)
        var stringArgs: [String: String] = [:]
        if let rawArgs = request.params?["arguments"]?.objectValue {
            for (key, value) in rawArgs {
                guard let scalar = value.scalarStringRepresentation else {
                    return .failure(
                        id: request.id,
                        code: -32602,
                        message: "Invalid params: argument '\(key)' must be a scalar JSON value."
                    )
                }
                stringArgs[key] = scalar
            }
        }

        // Inspect MCP-supplied argument values for embedded prompt-injection signals.
        let combinedArgValues = stringArgs.values.joined(separator: "\n")
        let mcpTaint = UntrustedInputTaintGuard.inspect(combinedArgValues)
        let mergedTaint = mergeTaint(existing: context.sourceTaint, incoming: mcpTaint)
        let effectiveContext = context.with(sourceTaint: mergedTaint)

        var execResult = await executor.execute(
            toolName: canonicalName,
            arguments: stringArgs,
            context: effectiveContext
        )

        // Delegate `.requiresUserApproval` to host UI bridge when attached; hard denials are never delegated.
        if !execResult.succeeded,
           execResult.error?.code == "agent.policy.approval-required",
           let appBridge = effectiveContext.appBridge {
            var sanitizedArgs: [String: String] = [:]
            for (k, v) in stringArgs {
                let clipped = v.count > 160 ? String(v.prefix(160)) + "..." : v
                sanitizedArgs[k] = SecretRedactor.redact(clipped).redacted
            }
            let approvalRequest = AppApprovalRequest(
                taskID: effectiveContext.taskID,
                toolName: canonicalName,
                reason: execResult.error?.message ?? execResult.summary,
                expandedAction: execResult.error?.nextAction ?? "Approve \(canonicalName)",
                mode: effectiveContext.scope.mode,
                argumentsSummary: sanitizedArgs
            )
            let approved = await appBridge.requestUserApproval(approvalRequest)
            if approved {
                let outcome = AppApprovalOutcome(
                    requestID: approvalRequest.id,
                    approved: true,
                    note: "Approved via host UI for MCP tools/call"
                )
                execResult = await executor.execute(
                    toolName: canonicalName,
                    arguments: stringArgs,
                    context: effectiveContext,
                    hostApproval: outcome
                )
            }
        }

        if !execResult.succeeded {
            let err = execResult.error ?? RivetStructuredError(
                code: "mcp.tool.failed",
                stage: "tools/call",
                message: execResult.summary,
                nextAction: "Inspect tool arguments and workspace permissions."
            )
            let rpcCode = err.code.hasPrefix("agent.policy.") ? -32004 : -32602
            return .failure(
                id: request.id,
                code: rpcCode,
                message: err.message,
                data: structuredErrorJSON(err)
            )
        }

        let result: MCPJSONValue = .object([
            "toolName": .string(canonicalName),
            "wireName": .string(MCPToolNameCodec.encode(canonicalName)),
            "isError": .bool(false),
            "summary": .string(execResult.summary),
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(execResult.structuredJSON)
                ])
            ])
        ])
        return .success(id: request.id, result: result)
    }
}
