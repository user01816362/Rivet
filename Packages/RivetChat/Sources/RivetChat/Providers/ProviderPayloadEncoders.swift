import Foundation

/// Protocol-specific payload encoders for Anthropic Messages, Gemini GenerateContent,
/// and AWS Bedrock ConverseStream.
enum ProviderPayloadEncoders {
    // MARK: - Anthropic Messages API

    static func buildAnthropicBody(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        mappedEffort: MappedEffortConfiguration,
        thinking: AnthropicThinkingConfiguration,
        maxTokens: Int,
        tools: [[String: Any]]
    ) throws -> ([String: Any], Int) {
        var messages: [[String: Any]] = []
        var opaqueCount = 0

        for msg in payload.messages {
            var contentBlocks: [[String: Any]] = []
            let opaqueItems = msg.opaqueContinuationItems
                .filter { $0.provider == .anthropic }
                .sorted { $0.sequenceIndex < $1.sequenceIndex }

            for item in opaqueItems {
                contentBlocks.append([
                    "type": "redacted_thinking",
                    "data": item.payload
                ])
                opaqueCount += 1
            }

            if !msg.content.isEmpty {
                contentBlocks.append(["type": "text", "text": msg.content])
            }
            for call in msg.toolCalls {
                let parsedInput = ProviderRequestBuilder.parseJSONObject(call.argumentsJSON) ?? [:]
                contentBlocks.append([
                    "type": "tool_use",
                    "id": call.callID,
                    "name": call.name,
                    "input": parsedInput
                ])
            }
            for result in msg.toolResults {
                contentBlocks.append([
                    "type": "tool_result",
                    "tool_use_id": result.callID,
                    "content": result.output,
                    "is_error": result.isError
                ])
            }

            guard !contentBlocks.isEmpty else { continue }
            let role = (msg.role == .assistant) ? "assistant" : "user"
            messages.append(["role": role, "content": contentBlocks])
        }

        var body: [String: Any] = [
            "model": deployment.exactModel,
            "max_tokens": maxTokens,
            "messages": messages,
            "stream": true
        ]
        if !payload.systemInstructions.isEmpty {
            body["system"] = payload.systemInstructions
        }
        // Independent effort configuration (`output_config.effort`) vs `thinking`.
        if let wireValue = mappedEffort.wireValue {
            body["output_config"] = ["effort": wireValue]
        }
        switch thinking {
        case .omitted:
            break
        case .adaptive:
            body["thinking"] = ["type": "adaptive"]
        case .enabled(let budgetTokens):
            guard budgetTokens >= 1_024 && budgetTokens < maxTokens else {
                throw RivetChatError.invalidThinkingConfiguration(
                    reason: "Anthropic thinking budget_tokens (\(budgetTokens)) must be >= 1024 and < max_tokens (\(maxTokens))."
                )
            }
            body["thinking"] = ["type": "enabled", "budget_tokens": budgetTokens]
        }
        if !tools.isEmpty {
            body["tools"] = tools
        }
        return (body, opaqueCount)
    }

    // MARK: - Gemini GenerateContent API

    static func buildGeminiBody(
        payload: OutgoingContextPayload,
        mappedEffort: MappedEffortConfiguration,
        geminiThinking: GeminiThinkingConfiguration,
        maxTokens: Int
    ) throws -> ([String: Any], Int) {
        var contents: [[String: Any]] = []
        var opaqueCount = 0

        for msg in payload.messages {
            var parts: [[String: Any]] = []
            // Preserve opaque Gemini thought signatures verbatim in their exact original sequence order.
            let geminiOpaque = msg.opaqueContinuationItems
                .filter { $0.provider == .gemini }
                .sorted { $0.sequenceIndex < $1.sequenceIndex }

            for item in geminiOpaque {
                parts.append(["thoughtSignature": item.payload])
                opaqueCount += 1
            }

            if !msg.content.isEmpty {
                parts.append(["text": msg.content])
            }
            for call in msg.toolCalls {
                let args = ProviderRequestBuilder.parseJSONObject(call.argumentsJSON) ?? [:]
                parts.append([
                    "functionCall": [
                        "name": call.name,
                        "args": args
                    ]
                ])
            }
            for res in msg.toolResults {
                parts.append([
                    "functionResponse": [
                        "name": res.toolName,
                        "response": ["output": res.output, "isError": res.isError]
                    ]
                ])
            }

            guard !parts.isEmpty else { continue }
            let role = (msg.role == .assistant) ? "model" : "user"
            contents.append(["role": role, "parts": parts])
        }

        var generationConfig: [String: Any] = ["maxOutputTokens": maxTokens]
        if let explicitBudget = geminiThinking.explicitBudgetTokens {
            guard explicitBudget >= 0 else {
                throw RivetChatError.invalidThinkingConfiguration(
                    reason: "Gemini thinkingBudget must be non-negative."
                )
            }
            generationConfig["thinkingConfig"] = ["thinkingBudget": explicitBudget]
        } else if let wireValue = mappedEffort.wireValue {
            generationConfig["thinkingConfig"] = ["thinkingLevel": wireValue]
        }

        var body: [String: Any] = [
            "contents": contents,
            "generationConfig": generationConfig
        ]
        if !payload.systemInstructions.isEmpty {
            body["systemInstruction"] = ["parts": [["text": payload.systemInstructions]]]
        }
        return (body, opaqueCount)
    }

    // MARK: - AWS Bedrock ConverseStream API

    static func buildBedrockConverseBody(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        mappedEffort: MappedEffortConfiguration,
        maxTokens: Int
    ) -> [String: Any] {
        var messages: [[String: Any]] = []
        for msg in payload.messages {
            var contentBlocks: [[String: Any]] = []
            if !msg.content.isEmpty {
                contentBlocks.append(["text": msg.content])
            }
            for call in msg.toolCalls {
                contentBlocks.append([
                    "toolUse": [
                        "toolUseId": call.callID,
                        "name": call.name,
                        "input": ProviderRequestBuilder.parseJSONObject(call.argumentsJSON) ?? [:]
                    ]
                ])
            }
            for res in msg.toolResults {
                contentBlocks.append([
                    "toolResult": [
                        "toolUseId": res.callID,
                        "content": [["text": res.output]],
                        "status": res.isError ? "error" : "success"
                    ]
                ])
            }
            guard !contentBlocks.isEmpty else { continue }
            let role = (msg.role == .assistant) ? "assistant" : "user"
            messages.append(["role": role, "content": contentBlocks])
        }

        var body: [String: Any] = [
            "modelId": deployment.exactModel,
            "messages": messages,
            "inferenceConfig": ["maxTokens": maxTokens]
        ]
        if !payload.systemInstructions.isEmpty {
            body["system"] = [["text": payload.systemInstructions]]
        }
        if let wireValue = mappedEffort.wireValue {
            body["additionalModelRequestFields"] = ["reasoning_effort": wireValue]
        }
        return body
    }
}
