import Foundation
import RivetChat
import RivetCore

/// Registry of all deterministic typed tools available to local workflows, AI models, and MCP clients.
public struct TypedToolRegistry: Sendable {
    public let tools: [RivetToolDefinition]
    private let toolsByName: [String: RivetToolDefinition]

    public init(tools: [RivetToolDefinition] = TypedToolRegistry.builtInTools) {
        self.tools = tools
        var lookup: [String: RivetToolDefinition] = [:]
        lookup.reserveCapacity(tools.count)
        for tool in tools {
            lookup[tool.name] = tool
        }
        self.toolsByName = lookup
    }

    public static let `default` = TypedToolRegistry()

    public func tool(named name: String) -> RivetToolDefinition? {
        if let direct = toolsByName[name] {
            return direct
        }
        let decoded = MCPToolNameCodec.decode(name)
        return toolsByName[decoded]
    }

    public func tools(inDomain domain: String) -> [RivetToolDefinition] {
        tools.filter { $0.domain == domain }
    }

    /// Exports typed schema contracts compatible with `RivetChat`'s `StreamEventReconciler`.
    public func chatSchemaRequirements() -> [ToolSchemaRequirement] {
        tools.map { tool in
            ToolSchemaRequirement(
                toolName: tool.name,
                requiredKeys: tool.parameters.filter(\.isRequired).map(\.name),
                allowedKeys: Set(tool.parameters.map(\.name))
            )
        }
    }

    /// Exports provider-neutral JSON tool definitions accepted by `BYOKWirePayloadBuilder`.
    public func providerToolSchemasJSON(for subset: [RivetToolDefinition]? = nil) -> [String] {
        let targetTools = subset ?? tools
        return targetTools.compactMap { tool in
            var properties: [String: Any] = [:]
            var required: [String] = []
            for param in tool.parameters {
                var prop: [String: Any] = [
                    "type": param.type,
                    "description": param.description
                ]
                if let enumVals = param.enumValues {
                    prop["enum"] = enumVals
                }
                properties[param.name] = prop
                if param.isRequired {
                    required.append(param.name)
                }
            }
            let obj: [String: Any] = [
                "name": tool.name,
                "description": tool.summary,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": required
                ]
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8) else {
                return nil
            }
            return json
        }
    }

    /// Validates required parameters, enum constraints, and typed scalar syntax outside the model.
    public func validateArguments(
        _ arguments: [String: String],
        for tool: RivetToolDefinition
    ) -> RivetStructuredError? {
        let paramsByName = Dictionary(uniqueKeysWithValues: tool.parameters.map { ($0.name, $0) })

        for param in tool.parameters where param.isRequired {
            guard let raw = arguments[param.name],
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return RivetStructuredError(
                    code: "agent.tool.missing-required-parameter",
                    stage: "argument-validation",
                    message: "Tool '\(tool.name)' is missing required parameter '\(param.name)'.",
                    nextAction: "Supply '\(param.name)' (\(param.type)): \(param.description)"
                )
            }
        }

        for (key, value) in arguments {
            guard let param = paramsByName[key] else {
                return RivetStructuredError(
                    code: "agent.tool.unknown-parameter",
                    stage: "argument-validation",
                    message: "Tool '\(tool.name)' does not accept unknown parameter '\(key)'.",
                    nextAction: "Use only declared parameters: \(tool.parameters.map(\.name).joined(separator: ", "))."
                )
            }

            if let allowed = param.enumValues, !allowed.contains(value) {
                return RivetStructuredError(
                    code: "agent.tool.invalid-enum",
                    stage: "argument-validation",
                    message: "Parameter '\(key)' value '\(value)' is not in allowed set [\(allowed.joined(separator: ", "))].",
                    nextAction: "Choose one of the declared values for '\(key)'."
                )
            }

            switch param.type {
            case "integer":
                if Int64(value) == nil && UInt64(value) == nil {
                    return RivetStructuredError(
                        code: "agent.tool.invalid-integer",
                        stage: "argument-validation",
                        message: "Parameter '\(key)' expects an integer, received '\(value)'.",
                        nextAction: "Provide a base-10 integer string for '\(key)'."
                    )
                }
            case "boolean":
                let lower = value.lowercased()
                if lower != "true" && lower != "false" {
                    return RivetStructuredError(
                        code: "agent.tool.invalid-boolean",
                        stage: "argument-validation",
                        message: "Parameter '\(key)' expects 'true' or 'false', received '\(value)'.",
                        nextAction: "Provide 'true' or 'false' for '\(key)'."
                    )
                }
            default:
                break
            }
        }

        return nil
    }

    // MARK: - Complete Permission-Gated Tool Catalog

    public static let builtInTools: [RivetToolDefinition] =
        metaAndAppTools
        + projectTools
        + analysisTools
        + workbenchTools
        + runtimeAndChatTools
}
