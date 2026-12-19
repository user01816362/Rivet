import Foundation

/// Anthropic Messages SSE and Gemini `streamGenerateContent?alt=sse` protocol translators
/// extending `BYOKSSEProtocolParser`.
extension BYOKSSEProtocolParser {
    // MARK: - Anthropic Messages SSE

    mutating func parseAnthropicMessages(event: String?, data: String) -> [StreamProtocolEvent] {
        guard let json = parseJSONDictionary(data) else { return [] }
        let eventType = (json["type"] as? String) ?? event ?? ""

        switch eventType {
        case "message_start":
            if let message = json["message"] as? [String: Any] {
                if let id = message["id"] as? String, !id.isEmpty { messageID = id }
                if let usage = message["usage"] as? [String: Any] {
                    let uncached = (usage["input_tokens"] as? Int) ?? 0
                    let cacheRead = (usage["cache_read_input_tokens"] as? Int) ?? 0
                    let cacheCreate = (usage["cache_creation_input_tokens"] as? Int) ?? 0
                    let totalInput = uncached + cacheRead + cacheCreate
                    if totalInput > 0 || usage["input_tokens"] != nil {
                        anthropicInputTokens = totalInput
                        return [.usage(messageID: messageID, inputTokens: totalInput, outputTokens: 0, isEstimated: false)]
                    }
                }
            }
            return []

        case "content_block_start":
            let index = (json["index"] as? Int) ?? 0
            guard let block = json["content_block"] as? [String: Any],
                  let blockType = block["type"] as? String else { return [] }
            if blockType == "tool_use" {
                let callID = (block["id"] as? String) ?? "toolu-\(index)"
                let toolName = resolveOriginalToolName((block["name"] as? String) ?? "")
                pendingToolsByIndex[index] = PendingToolCall(
                    callID: callID,
                    toolName: toolName,
                    argumentsBuffer: "",
                    contentIndex: index,
                    finalized: false
                )
                return [.toolCallDelta(
                    messageID: messageID,
                    contentIndex: index,
                    callID: callID,
                    toolName: toolName,
                    argumentsDelta: ""
                )]
            } else if blockType == "redacted_thinking", let payload = block["data"] as? String {
                let seq = opaqueSequence
                opaqueSequence += 1
                return [.opaqueContinuation(
                    messageID: messageID,
                    contentIndex: index,
                    item: OpaqueProviderContinuationItem(
                        provider: .anthropic,
                        kind: "redacted_thinking",
                        payload: payload,
                        sequenceIndex: seq
                    )
                )]
            }
            return []

        case "content_block_delta":
            let index = (json["index"] as? Int) ?? 0
            guard let delta = json["delta"] as? [String: Any],
                  let deltaType = delta["type"] as? String else { return [] }
            switch deltaType {
            case "text_delta":
                guard let text = delta["text"] as? String, !text.isEmpty else { return [] }
                return [.textDelta(messageID: messageID, contentIndex: index, delta: text)]
            case "thinking_delta":
                guard let thinking = delta["thinking"] as? String, !thinking.isEmpty else { return [] }
                return [.reasoningSummaryDelta(messageID: messageID, contentIndex: index, delta: thinking)]
            case "input_json_delta":
                let partial = (delta["partial_json"] as? String) ?? ""
                guard var pending = pendingToolsByIndex[index] else { return [] }
                pending.argumentsBuffer.append(partial)
                pendingToolsByIndex[index] = pending
                return [.toolCallDelta(
                    messageID: messageID,
                    contentIndex: index,
                    callID: pending.callID,
                    toolName: pending.toolName,
                    argumentsDelta: partial
                )]
            default:
                return []
            }

        case "content_block_stop":
            let index = (json["index"] as? Int) ?? 0
            guard var pending = pendingToolsByIndex[index], !pending.finalized else { return [] }
            pending.finalized = true
            pendingToolsByIndex[index] = pending
            let args = pending.argumentsBuffer.isEmpty ? "{}" : pending.argumentsBuffer
            return [.toolCallFinal(
                messageID: messageID,
                contentIndex: index,
                callID: pending.callID,
                toolName: pending.toolName,
                argumentsJSON: args
            )]

        case "message_delta":
            if let delta = json["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String {
                anthropicStopReason = reason
            }
            if let usage = json["usage"] as? [String: Any], let outTokens = usage["output_tokens"] as? Int {
                return [.usage(messageID: messageID, inputTokens: anthropicInputTokens, outputTokens: outTokens, isEstimated: false)]
            }
            return []

        case "message_stop":
            didEmitCompleted = true
            return [.completed(messageID: messageID, finishReason: anthropicStopReason ?? "end_turn")]

        case "error":
            let errObj = (json["error"] as? [String: Any]) ?? json
            let code = (errObj["type"] as? String) ?? "anthropic_error"
            let msg = (errObj["message"] as? String) ?? "Anthropic stream failed."
            let isQuota = code.lowercased().contains("rate_limit") || code.lowercased().contains("overloaded")
            return [.failed(messageID: messageID, code: code, message: msg, isQuotaError: isQuota)]

        default:
            return []
        }
    }

    // MARK: - Gemini streamGenerateContent?alt=sse

    mutating func parseGeminiGenerateContent(data: String) -> [StreamProtocolEvent] {
        guard let json = parseJSONDictionary(data) else { return [] }
        if let responseID = json["responseId"] as? String, !responseID.isEmpty {
            messageID = responseID
        }
        if let errObj = json["error"] as? [String: Any] {
            let status = (errObj["status"] as? String) ?? String((errObj["code"] as? Int) ?? 500)
            let msg = (errObj["message"] as? String) ?? "Gemini stream failed."
            let isQuota = status.lowercased().contains("resource_exhausted") || status == "429"
            return [.failed(messageID: messageID, code: status, message: msg, isQuotaError: isQuota)]
        }

        var events: [StreamProtocolEvent] = []
        if let candidates = json["candidates"] as? [[String: Any]], let first = candidates.first {
            if let content = first["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                for (idx, part) in parts.enumerated() {
                    if let sig = part["thoughtSignature"] as? String, !sig.isEmpty {
                        let seq = opaqueSequence
                        opaqueSequence += 1
                        events.append(.opaqueContinuation(
                            messageID: messageID,
                            contentIndex: idx,
                            item: OpaqueProviderContinuationItem(
                                provider: .gemini,
                                kind: "gemini.thoughtSignature",
                                payload: sig,
                                sequenceIndex: seq
                            )
                        ))
                    }
                    if let text = part["text"] as? String, !text.isEmpty {
                        if (part["thought"] as? Bool) == true {
                            events.append(.reasoningSummaryDelta(messageID: messageID, contentIndex: idx, delta: text))
                        } else {
                            events.append(.textDelta(messageID: messageID, contentIndex: idx, delta: text))
                        }
                    }
                    if let fnCall = part["functionCall"] as? [String: Any],
                       let rawName = fnCall["name"] as? String, !rawName.isEmpty {
                        geminiCallSequence += 1
                        let callID = (fnCall["id"] as? String) ?? "gemini-call-\(geminiCallSequence)"
                        let decodedName = resolveOriginalToolName(rawName)
                        let argsObj = fnCall["args"] ?? [String: Any]()
                        let argsJSON: String
                        if JSONSerialization.isValidJSONObject(argsObj),
                           let data = try? JSONSerialization.data(withJSONObject: argsObj, options: [.sortedKeys]),
                           let str = String(data: data, encoding: .utf8) {
                            argsJSON = str
                        } else {
                            argsJSON = "{}"
                        }
                        events.append(.toolCallFinal(
                            messageID: messageID,
                            contentIndex: idx,
                            callID: callID,
                            toolName: decodedName,
                            argumentsJSON: argsJSON
                        ))
                    }
                }
            }

            if let usage = json["usageMetadata"] as? [String: Any] {
                let prompt = (usage["promptTokenCount"] as? Int) ?? 0
                let cand = (usage["candidatesTokenCount"] as? Int) ?? 0
                if prompt > 0 || cand > 0 {
                    events.append(.usage(messageID: messageID, inputTokens: prompt, outputTokens: cand, isEstimated: false))
                }
            }

            if let finishReason = first["finishReason"] as? String, !finishReason.isEmpty, !didEmitCompleted {
                didEmitCompleted = true
                events.append(.completed(messageID: messageID, finishReason: finishReason))
            }
        }
        return events
    }
}
