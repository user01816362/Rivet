import Foundation

/// Independent Anthropic thinking configuration kept separate from `output_config.effort`.
public enum AnthropicThinkingConfiguration: Codable, Hashable, Sendable {
    case omitted
    case adaptive
    case enabled(budgetTokens: Int)
}

/// Optional explicit Gemini thinking budget override (defaults to `thinkingLevel` from `ReasoningEffort`).
public struct GeminiThinkingConfiguration: Codable, Hashable, Sendable {
    public let explicitBudgetTokens: Int?

    public init(explicitBudgetTokens: Int? = nil) {
        self.explicitBudgetTokens = explicitBudgetTokens
    }
}

/// Per-request configuration passed to `ProviderRequestBuilder` and `ModelProviderRouter`.
public struct ProviderRequestOptions: Codable, Hashable, Sendable {
    public let reasoningEffort: ReasoningEffort
    public let maxOutputTokens: Int?
    public let anthropicThinking: AnthropicThinkingConfiguration
    public let geminiThinking: GeminiThinkingConfiguration
    public let uploadConfirmed: Bool
    public let toolSchemasJSON: [String]
    public let anthropicPromptCaching: Bool
    public let authMode: ProviderAuthMode?
    public let customAuthHeaderName: String?
    public let extraHeaders: [String: String]
    public let isMistralTarget: Bool

    public init(
        reasoningEffort: ReasoningEffort = .auto,
        maxOutputTokens: Int? = nil,
        anthropicThinking: AnthropicThinkingConfiguration = .omitted,
        geminiThinking: GeminiThinkingConfiguration = GeminiThinkingConfiguration(),
        uploadConfirmed: Bool = false,
        toolSchemasJSON: [String] = [],
        anthropicPromptCaching: Bool = false,
        authMode: ProviderAuthMode? = nil,
        customAuthHeaderName: String? = nil,
        extraHeaders: [String: String] = [:],
        isMistralTarget: Bool = false
    ) {
        self.reasoningEffort = reasoningEffort
        self.maxOutputTokens = maxOutputTokens
        self.anthropicThinking = anthropicThinking
        self.geminiThinking = geminiThinking
        self.uploadConfirmed = uploadConfirmed
        self.toolSchemasJSON = toolSchemasJSON
        self.anthropicPromptCaching = anthropicPromptCaching
        self.authMode = authMode
        self.customAuthHeaderName = customAuthHeaderName
        self.extraHeaders = extraHeaders
        self.isMistralTarget = isMistralTarget
    }
}

/// Validated, deterministic HTTP request prepared for a remote model provider.
public struct BuiltProviderRequest: Codable, Hashable, Sendable {
    public let url: URL
    public let httpMethod: String
    public let headers: [String: String]
    public let bodyJSON: Data
    public let mappedEffort: MappedEffortConfiguration
    public let deployment: ModelDeploymentRecord
    public let preservedOpaqueItemCount: Int

    public init(
        url: URL,
        httpMethod: String = "POST",
        headers: [String: String],
        bodyJSON: Data,
        mappedEffort: MappedEffortConfiguration,
        deployment: ModelDeploymentRecord,
        preservedOpaqueItemCount: Int
    ) {
        self.url = url
        self.httpMethod = httpMethod
        self.headers = headers
        self.bodyJSON = bodyJSON
        self.mappedEffort = mappedEffort
        self.deployment = deployment
        self.preservedOpaqueItemCount = preservedOpaqueItemCount
    }
}

/// Builds validated JSON request payloads for OpenAI Responses, OpenAI Chat Completions,
/// Anthropic Messages, Gemini GenerateContent, and AWS Bedrock ConverseStream.
public enum ProviderRequestBuilder {
    public static func buildRequest(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        apiKey: String?,
        options: ProviderRequestOptions = ProviderRequestOptions()
    ) throws -> BuiltProviderRequest {
        if case .overflowRequiresUserAction(let est, let limit, let suggestion) = payload.status {
            throw RivetChatError.contextOverflowRequiresAction(
                estimatedTokens: est,
                limitTokens: limit,
                suggestion: suggestion
            )
        }
        if payload.requiresUploadReconfirmation && !options.uploadConfirmed {
            throw RivetChatError.uploadReconfirmationRequired(provider: deployment.provider)
        }

        guard let baseURL = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }

        let mappedEffort = ProviderCatalog.mapEffort(options.reasoningEffort, for: deployment)
        let resolvedMaxTokens = resolveMaxTokens(requested: options.maxOutputTokens, deployment: deployment)
        let parsedTools = deployment.supportsTools ? parseToolSchemas(options.toolSchemasJSON) : []

        let url = buildEndpointURL(baseURL: baseURL, deployment: deployment)
        let headers = buildHeaders(deployment: deployment, apiKey: apiKey, options: options)

        let bodyObject: [String: Any]
        let opaqueCount: Int

        switch deployment.streamingProtocol {
        case .openAIResponsesSSE:
            (bodyObject, opaqueCount) = buildOpenAIResponsesBody(
                payload: payload,
                deployment: deployment,
                mappedEffort: mappedEffort,
                maxTokens: resolvedMaxTokens,
                tools: parsedTools
            )
        case .openAIChatCompletionsSSE:
            bodyObject = buildOpenAIChatBody(
                payload: payload,
                deployment: deployment,
                mappedEffort: mappedEffort,
                maxTokens: resolvedMaxTokens,
                tools: parsedTools
            )
            opaqueCount = 0
        case .anthropicMessagesSSE:
            (bodyObject, opaqueCount) = try ProviderPayloadEncoders.buildAnthropicBody(
                payload: payload,
                deployment: deployment,
                mappedEffort: mappedEffort,
                thinking: options.anthropicThinking,
                maxTokens: resolvedMaxTokens,
                tools: parsedTools,
                enablePromptCaching: options.anthropicPromptCaching
            )
        case .geminiGenerateContentSSE:
            (bodyObject, opaqueCount) = try ProviderPayloadEncoders.buildGeminiBody(
                payload: payload,
                mappedEffort: mappedEffort,
                geminiThinking: options.geminiThinking,
                maxTokens: resolvedMaxTokens
            )
        case .bedrockConverseEventStream:
            guard let region = deployment.region, !region.isEmpty else {
                throw RivetChatError.missingRegion(provider: deployment.provider)
            }
            bodyObject = ProviderPayloadEncoders.buildBedrockConverseBody(
                payload: payload,
                deployment: deployment,
                mappedEffort: mappedEffort,
                maxTokens: resolvedMaxTokens,
                tools: parsedTools
            )
            opaqueCount = 0
        case .appleFoundationModels:
            throw RivetChatError.missingEndpoint(provider: .appleOnDevice)
        }

        guard JSONSerialization.isValidJSONObject(bodyObject) else {
            throw RivetChatError.requestEncodingFailed(reason: "Top-level request dictionary is not valid JSON.")
        }

        do {
            let data = try JSONSerialization.data(withJSONObject: bodyObject, options: [.sortedKeys])
            return BuiltProviderRequest(
                url: url,
                httpMethod: "POST",
                headers: headers,
                bodyJSON: data,
                mappedEffort: mappedEffort,
                deployment: deployment,
                preservedOpaqueItemCount: opaqueCount
            )
        } catch {
            throw RivetChatError.requestEncodingFailed(reason: error.localizedDescription)
        }
    }

    // MARK: - OpenAI Responses & Chat Completions

    private static func buildOpenAIResponsesBody(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        mappedEffort: MappedEffortConfiguration,
        maxTokens: Int,
        tools: [[String: Any]]
    ) -> ([String: Any], Int) {
        var inputItems: [[String: Any]] = []
        var opaqueCount = 0

        for msg in payload.messages {
            let opaqueForProvider = msg.opaqueContinuationItems
                .filter { $0.provider == deployment.provider }
                .sorted { $0.sequenceIndex < $1.sequenceIndex }

            for item in opaqueForProvider {
                inputItems.append([
                    "type": item.kind,
                    "encrypted_content": item.payload
                ])
                opaqueCount += 1
            }

            let imageAttachments = msg.attachments.filter { ($0.imageBase64?.isEmpty == false) }
            if !imageAttachments.isEmpty {
                var parts: [[String: Any]] = []
                if !msg.content.isEmpty {
                    parts.append(["type": "input_text", "text": msg.content])
                }
                for att in imageAttachments {
                    guard let b64 = att.imageBase64 else { continue }
                    let resolved = PreFlightMessageNormalizer.resolveImageMIMEType(base64: b64, explicitMIME: att.mimeType)
                    parts.append([
                        "type": "input_image",
                        "image_url": "data:\(resolved.mimeType);base64,\(resolved.rawBase64)"
                    ])
                }
                inputItems.append(["role": openAIRole(msg.role), "content": parts])
            } else if !msg.content.isEmpty {
                inputItems.append([
                    "role": openAIRole(msg.role),
                    "content": msg.content
                ])
            }
            for call in msg.toolCalls {
                inputItems.append([
                    "type": "function_call",
                    "call_id": call.callID,
                    "name": call.name,
                    "arguments": call.argumentsJSON
                ])
            }
            for result in msg.toolResults {
                inputItems.append([
                    "type": "function_call_output",
                    "call_id": result.callID,
                    "output": result.output
                ])
            }
        }

        var body: [String: Any] = [
            "model": deployment.exactModel,
            "input": inputItems,
            "stream": true,
            "max_output_tokens": maxTokens
        ]
        if !payload.systemInstructions.isEmpty {
            body["instructions"] = payload.systemInstructions
        }
        if let wireValue = mappedEffort.wireValue {
            body["reasoning"] = ["effort": wireValue]
        }
        if !tools.isEmpty {
            body["tools"] = tools
        }
        return (body, opaqueCount)
    }

    private static func buildOpenAIChatBody(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        mappedEffort: MappedEffortConfiguration,
        maxTokens: Int,
        tools: [[String: Any]]
    ) -> [String: Any] {
        var messages: [[String: Any]] = []
        if !payload.systemInstructions.isEmpty {
            messages.append(["role": "system", "content": payload.systemInstructions])
        }

        for msg in payload.messages {
            if msg.role == .tool, !msg.toolResults.isEmpty {
                for res in msg.toolResults {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": res.callID,
                        "content": res.output
                    ])
                }
                continue
            }
            let imageAttachments = msg.attachments.filter { ($0.imageBase64?.isEmpty == false) }
            var entry: [String: Any] = ["role": openAIRole(msg.role)]
            if !imageAttachments.isEmpty {
                var parts: [[String: Any]] = []
                if !msg.content.isEmpty {
                    parts.append(["type": "text", "text": msg.content])
                }
                for att in imageAttachments {
                    guard let b64 = att.imageBase64 else { continue }
                    let resolved = PreFlightMessageNormalizer.resolveImageMIMEType(base64: b64, explicitMIME: att.mimeType)
                    parts.append([
                        "type": "image_url",
                        "image_url": ["url": "data:\(resolved.mimeType);base64,\(resolved.rawBase64)"]
                    ])
                }
                entry["content"] = parts
            } else {
                entry["content"] = msg.content
            }
            if !msg.toolCalls.isEmpty {
                entry["tool_calls"] = msg.toolCalls.map { call in
                    [
                        "id": call.callID,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.argumentsJSON
                        ]
                    ] as [String: Any]
                }
            }
            messages.append(entry)
        }

        var body: [String: Any] = [
            "model": deployment.exactModel,
            "messages": messages,
            "stream": true,
            "max_completion_tokens": maxTokens
        ]
        if let wireValue = mappedEffort.wireValue {
            body["reasoning_effort"] = wireValue
        }
        if !tools.isEmpty {
            body["tools"] = tools
        }
        return body
    }

    // MARK: - URL, Headers, and JSON Helpers

    private static func buildEndpointURL(baseURL: URL, deployment: ModelDeploymentRecord) -> URL {
        guard deployment.provider == .azureOpenAI,
              let apiVersion = deployment.apiVersion,
              !apiVersion.isEmpty,
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL
        }
        var items = components.queryItems ?? []
        if !items.contains(where: { $0.name == "api-version" }) {
            items.append(URLQueryItem(name: "api-version", value: apiVersion))
            components.queryItems = items
        }
        return components.url ?? baseURL
    }

    private static func buildHeaders(
        deployment: ModelDeploymentRecord,
        apiKey: String?,
        options: ProviderRequestOptions
    ) -> [String: String] {
        var headers: [String: String] = ["Content-Type": "application/json"]
        if deployment.streamingProtocol == .anthropicMessagesSSE || deployment.provider == .anthropic {
            headers["anthropic-version"] = deployment.apiVersion ?? "2023-06-01"
        }

        if let authMode = options.authMode {
            if let apiKey, !apiKey.isEmpty {
                switch authMode {
                case .none, .awsSigV4:
                    break
                case .bearer:
                    headers["Authorization"] = "Bearer \(apiKey)"
                case .xAPIKey:
                    headers["x-api-key"] = apiKey
                case .customHeader:
                    let headerName = ProviderExtraHeader.sanitizeHeaderName(
                        options.customAuthHeaderName ?? "X-API-Key",
                        fallback: "X-API-Key"
                    )
                    headers[headerName] = apiKey
                }
            }
        } else {
            switch deployment.provider {
            case .anthropic:
                if let apiKey { headers["x-api-key"] = apiKey }
            case .gemini:
                if let apiKey { headers["x-goog-api-key"] = apiKey }
            case .azureOpenAI:
                if let apiKey { headers["api-key"] = apiKey }
            case .openAI, .customOpenAICompatible, .awsBedrock:
                if let apiKey { headers["Authorization"] = "Bearer \(apiKey)" }
            case .appleOnDevice:
                break
            }
        }

        for (rawName, rawValue) in options.extraHeaders {
            let name = ProviderExtraHeader.sanitizeHeaderName(rawName)
            let value = ProviderExtraHeader.sanitizeHeaderValue(rawValue)
            guard !name.isEmpty, !value.isEmpty else { continue }
            if name.lowercased() == "anthropic-beta", let existing = headers["anthropic-beta"] {
                headers["anthropic-beta"] = "\(existing),\(value)"
            } else {
                headers[name] = value
            }
        }
        return headers
    }

    private static func resolveMaxTokens(requested: Int?, deployment: ModelDeploymentRecord) -> Int {
        let cap = deployment.maxOutputTokens ?? 4_096
        if let requested, requested > 0 {
            return min(requested, cap)
        }
        return min(4_096, cap)
    }

    private static func openAIRole(_ role: ChatRole) -> String {
        switch role {
        case .system: return "system"
        case .developer: return "developer"
        case .user: return "user"
        case .assistant: return "assistant"
        case .tool: return "tool"
        }
    }

    static func parseJSONObject(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func parseToolSchemas(_ schemas: [String]) -> [[String: Any]] {
        schemas.compactMap { parseJSONObject($0) }
    }
}
