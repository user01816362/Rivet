import Foundation
import RivetCore

extension MCPPolicyBridge {
    func handleResourcesList(
        request: MCPJSONRPCRequest,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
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
        let resources: [MCPJSONValue] = entries
            .filter { !$0.isDirectory }
            .map { entry in
                .object([
                    "uri": .string("\(Self.resourceURIPrefix)\(entry.relativePath)"),
                    "name": .string((entry.relativePath as NSString).lastPathComponent),
                    "mimeType": .string(inferMimeType(for: entry.relativePath)),
                    "size": .int(Int64(clamping: entry.byteSize))
                ])
            }
        return .success(id: request.id, result: .object(["resources": .array(resources)]))
    }

    func handleResourcesRead(
        request: MCPJSONRPCRequest,
        context: ToolExecutionContext
    ) async -> MCPJSONRPCResponse {
        guard let uri = request.params?["uri"]?.stringValue,
              uri.hasPrefix(Self.resourceURIPrefix) else {
            return .failure(
                id: request.id,
                code: -32602,
                message: "Invalid params: 'uri' must start with '\(Self.resourceURIPrefix)'."
            )
        }

        let relPath = String(uri.dropFirst(Self.resourceURIPrefix.count))
        let readResult = await executor.execute(
            toolName: "project.read_file",
            arguments: ["relativePath": relPath],
            context: context
        )
        guard readResult.succeeded else {
            let err = readResult.error ?? RivetStructuredError(
                code: "mcp.resources.read-failed",
                stage: "resources/read",
                message: readResult.summary
            )
            let code = err.code.hasPrefix("agent.policy.") ? -32004 : -32602
            return .failure(id: request.id, code: code, message: err.message, data: structuredErrorJSON(err))
        }

        struct DecodedRead: Decodable {
            let content: String
            let sha256: String
        }
        let decoded = try? JSONDecoder().decode(DecodedRead.self, from: Data(readResult.structuredJSON.utf8))
        let text = decoded?.content ?? readResult.structuredJSON
        return .success(
            id: request.id,
            result: .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string(inferMimeType(for: relPath)),
                        "text": .string(text)
                    ])
                ])
            ])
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
