import Foundation

/// Internal tool-schema normalization and Gemini streaming finalization helpers for `BYOKWirePayloadBuilder`.
enum BYOKToolSchemaNormalizer {
    /// Recursively transforms a JSON Schema object into OpenAI strict-mode form:
    /// sets `additionalProperties = false`, lists every property in `required`, and marks
    /// originally optional properties nullable (e.g. `"type": ["string", "null"]`).
    static func normalizeOpenAIStrictParameters(_ schema: [String: Any]) -> [String: Any] {
        var out = schema
        let schemaType = out["type"] as? String
        if schemaType == "object" || out["properties"] is [String: Any] {
            out["type"] = "object"
            out["additionalProperties"] = false

            let originalRequired = Set((out["required"] as? [String]) ?? [])
            if let rawProps = out["properties"] as? [String: Any] {
                var normalizedProps: [String: Any] = [:]
                let sortedKeys = rawProps.keys.sorted()
                for key in sortedKeys {
                    guard let propDict = rawProps[key] as? [String: Any] else {
                        normalizedProps[key] = rawProps[key]
                        continue
                    }
                    var normalizedProp = normalizeOpenAIStrictParameters(propDict)
                    if !originalRequired.contains(key) {
                        normalizedProp = makeSchemaNullable(normalizedProp)
                    }
                    normalizedProps[key] = normalizedProp
                }
                out["properties"] = normalizedProps
                out["required"] = sortedKeys
            } else {
                out["properties"] = [String: Any]()
                out["required"] = [String]()
            }
        } else if let items = out["items"] as? [String: Any] {
            out["items"] = normalizeOpenAIStrictParameters(items)
        }
        return out
    }

    static func encodeToolSchemas(
        _ rawSchemas: [String],
        for proto: StreamingProtocol
    ) -> (schemas: [String], toolMap: [String: String]) {
        var encodedJSONs: [String] = []
        var toolMap: [String: String] = [:]

        for raw in rawSchemas {
            guard let obj = ProviderRequestBuilder.parseJSONObject(raw),
                  let extracted = extractToolDefinition(from: obj) else {
                continue
            }
            let wireName = BYOKWirePayloadBuilder.encodeToolName(extracted.name)
            toolMap[wireName] = extracted.name

            let wireObj: [String: Any]
            switch proto {
            case .openAIResponsesSSE:
                var entry: [String: Any] = [
                    "type": "function",
                    "name": wireName,
                    "parameters": normalizeOpenAIStrictParameters(extracted.parameters),
                    "strict": true
                ]
                if let desc = extracted.description { entry["description"] = desc }
                wireObj = entry

            case .openAIChatCompletionsSSE:
                var fn: [String: Any] = [
                    "name": wireName,
                    "parameters": normalizeOpenAIStrictParameters(extracted.parameters),
                    "strict": true
                ]
                if let desc = extracted.description { fn["description"] = desc }
                wireObj = ["type": "function", "function": fn]

            case .anthropicMessagesSSE:
                var entry: [String: Any] = [
                    "name": wireName,
                    "input_schema": extracted.parameters
                ]
                if let desc = extracted.description { entry["description"] = desc }
                wireObj = entry

            case .geminiGenerateContentSSE:
                var entry: [String: Any] = [
                    "name": wireName,
                    "parameters": extracted.parameters
                ]
                if let desc = extracted.description { entry["description"] = desc }
                wireObj = entry

            case .bedrockConverseEventStream:
                var params = extracted.parameters
                if params["type"] == nil { params["type"] = "object" }
                wireObj = [
                    "toolSpec": [
                        "name": wireName,
                        "description": extracted.description ?? extracted.name,
                        "inputSchema": ["json": params]
                    ]
                ]

            case .appleFoundationModels:
                wireObj = obj
            }

            if let data = try? JSONSerialization.data(withJSONObject: wireObj, options: [.sortedKeys]),
               let jsonString = String(data: data, encoding: .utf8) {
                encodedJSONs.append(jsonString)
            }
        }

        return (encodedJSONs, toolMap)
    }

    static func finalizeGeminiStreamingRequest(
        _ built: BuiltProviderRequest,
        encodedToolSchemas: [String],
        supportsTools: Bool
    ) throws -> BuiltProviderRequest {
        var components = URLComponents(url: built.url, resolvingAgainstBaseURL: false)
        if let path = components?.path, path.hasSuffix(":generateContent") {
            components?.path = String(path.dropLast(":generateContent".count)) + ":streamGenerateContent"
        }
        var items = components?.queryItems ?? []
        if !items.contains(where: { $0.name == "alt" }) {
            items.append(URLQueryItem(name: "alt", value: "sse"))
            components?.queryItems = items
        }
        let streamURL = components?.url ?? built.url

        var bodyData = built.bodyJSON
        if supportsTools && !encodedToolSchemas.isEmpty,
           var bodyObj = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
            let declarations = encodedToolSchemas.compactMap { ProviderRequestBuilder.parseJSONObject($0) }
            if !declarations.isEmpty {
                bodyObj["tools"] = [["functionDeclarations": declarations]]
                bodyData = try JSONSerialization.data(withJSONObject: bodyObj, options: [.sortedKeys])
            }
        }

        return BuiltProviderRequest(
            url: streamURL,
            httpMethod: built.httpMethod,
            headers: built.headers,
            bodyJSON: bodyData,
            mappedEffort: built.mappedEffort,
            deployment: built.deployment,
            preservedOpaqueItemCount: built.preservedOpaqueItemCount
        )
    }

    // MARK: - Private Helpers

    private static func extractToolDefinition(
        from object: [String: Any]
    ) -> (name: String, description: String?, parameters: [String: Any])? {
        let source = (object["function"] as? [String: Any]) ?? object
        guard let name = source["name"] as? String, !name.isEmpty else {
            return nil
        }
        let description = source["description"] as? String
        let params = (source["parameters"] as? [String: Any])
            ?? (source["input_schema"] as? [String: Any])
            ?? ["type": "object", "properties": [String: Any]()]
        return (name, description, params)
    }

    private static func makeSchemaNullable(_ prop: [String: Any]) -> [String: Any] {
        var updated = prop
        if let typeStr = updated["type"] as? String {
            if typeStr != "null" {
                updated["type"] = [typeStr, "null"]
            }
        } else if var typeArr = updated["type"] as? [String] {
            if !typeArr.contains("null") {
                typeArr.append("null")
                updated["type"] = typeArr
            }
        } else if var anyOf = updated["anyOf"] as? [[String: Any]] {
            if !anyOf.contains(where: { ($0["type"] as? String) == "null" }) {
                anyOf.append(["type": "null"])
                updated["anyOf"] = anyOf
            }
        }
        return updated
    }
}
