import Foundation

/// A single decoded Server-Sent Events (SSE) frame separated by a blank line.
public struct BYOKSSEFrame: Equatable, Hashable, Sendable {
    public let event: String?
    public let data: String

    public init(event: String?, data: String) {
        self.event = event
        self.data = data
    }
}

/// Incremental WHATWG Server-Sent Events line-to-frame decoder.
/// Handles `\r\n` and `\n`, skips comment lines (`:`), joins multi-line `data:` payloads,
/// and flushes frames strictly on blank lines or EOF.
public struct BYOKSSELineDecoder: Sendable {
    private var currentEvent: String?
    private var dataLines: [String] = []

    public init() {}

    /// Feeds one line (with trailing CR/LF stripped or intact) and returns a completed frame
    /// when a blank delimiter line is reached.
    public mutating func feed(line rawLine: String) -> BYOKSSEFrame? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            return flushFrame()
        }
        if line.hasPrefix(":") {
            return nil
        }

        let field: Substring
        var value: Substring
        if let colonIndex = line.firstIndex(of: ":") {
            field = line[..<colonIndex]
            value = line[line.index(after: colonIndex)...]
            if value.first == " " {
                value = value.dropFirst()
            }
        } else {
            field = Substring(line)
            value = ""
        }

        switch field {
        case "event":
            currentEvent = String(value)
        case "data":
            dataLines.append(String(value))
        default:
            break
        }
        return nil
    }

    /// Flushes any buffered trailing frame at stream EOF.
    public mutating func finish() -> BYOKSSEFrame? {
        flushFrame()
    }

    private mutating func flushFrame() -> BYOKSSEFrame? {
        guard !dataLines.isEmpty else {
            currentEvent = nil
            return nil
        }
        let frame = BYOKSSEFrame(
            event: currentEvent,
            data: dataLines.joined(separator: "\n")
        )
        currentEvent = nil
        dataLines.removeAll(keepingCapacity: true)
        return frame
    }
}

/// Stateful provider-specific SSE translator converting raw SSE lines/frames from
/// OpenAI Responses, OpenAI Chat Completions (including Ollama / LM Studio), Anthropic Messages,
/// and Gemini `streamGenerateContent?alt=sse` into `StreamProtocolEvent`s for `StreamEventReconciler`.
public struct BYOKSSEProtocolParser: Sendable {
    struct PendingToolCall: Sendable {
        var callID: String
        var toolName: String
        var argumentsBuffer: String
        var contentIndex: Int
        var finalized: Bool
    }

    public let streamingProtocol: StreamingProtocol
    public let toolNameMap: [String: String]

    var lineDecoder = BYOKSSELineDecoder()
    var messageID: String
    var didEmitCompleted = false
    var anthropicStopReason: String?
    var anthropicInputTokens: Int = 0
    var openAIChatLastFinishReason: String?
    var pendingToolsByIndex: [Int: PendingToolCall] = [:]
    var geminiCallSequence: Int = 0
    var opaqueSequence: Int = 0

    public init(
        streamingProtocol: StreamingProtocol,
        toolNameMap: [String: String] = [:],
        fallbackMessageID: String = "stream-\(UUID().uuidString.lowercased())"
    ) {
        self.streamingProtocol = streamingProtocol
        self.toolNameMap = toolNameMap
        self.messageID = fallbackMessageID
    }

    /// Feeds one raw SSE line and returns zero or more normalized `StreamProtocolEvent` values.
    public mutating func feed(line: String) -> [StreamProtocolEvent] {
        guard let frame = lineDecoder.feed(line: line) else {
            return []
        }
        return feed(frame: frame)
    }

    /// Feeds a complete SSE frame and translates it into normalized `StreamProtocolEvent` values.
    public mutating func feed(frame: BYOKSSEFrame) -> [StreamProtocolEvent] {
        let trimmedData = frame.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedData.isEmpty else { return [] }

        switch streamingProtocol {
        case .openAIResponsesSSE:
            return parseOpenAIResponses(event: frame.event, data: trimmedData)
        case .openAIChatCompletionsSSE:
            return parseOpenAIChatCompletions(data: trimmedData)
        case .anthropicMessagesSSE:
            return parseAnthropicMessages(event: frame.event, data: trimmedData)
        case .geminiGenerateContentSSE:
            return parseGeminiGenerateContent(data: trimmedData)
        case .bedrockConverseEventStream, .appleFoundationModels:
            return []
        }
    }

    /// Flushes any trailing buffered frame at EOF without synthesizing `.completed` on an incomplete stream.
    public mutating func finish() -> [StreamProtocolEvent] {
        guard let frame = lineDecoder.finish() else {
            return []
        }
        return feed(frame: frame)
    }

    // MARK: - OpenAI Responses API SSE

    private mutating func parseOpenAIResponses(event: String?, data: String) -> [StreamProtocolEvent] {
        if data == "[DONE]" { return [] }
        guard let json = parseJSONDictionary(data) else { return [] }
        let eventType = (json["type"] as? String) ?? event ?? ""

        if let response = json["response"] as? [String: Any], let id = response["id"] as? String, !id.isEmpty {
            messageID = id
        } else if let id = json["response_id"] as? String, !id.isEmpty {
            messageID = id
        }

        switch eventType {
        case "response.output_text.delta":
            guard let delta = json["delta"] as? String, !delta.isEmpty else { return [] }
            let idx = (json["content_index"] as? Int) ?? (json["output_index"] as? Int) ?? 0
            return [.textDelta(messageID: messageID, contentIndex: idx, delta: delta)]

        case "response.reasoning_summary_text.delta":
            guard let delta = json["delta"] as? String, !delta.isEmpty else { return [] }
            let idx = (json["summary_index"] as? Int) ?? (json["output_index"] as? Int) ?? 0
            return [.reasoningSummaryDelta(messageID: messageID, contentIndex: idx, delta: delta)]

        case "response.output_item.added":
            guard let item = json["item"] as? [String: Any],
                  (item["type"] as? String) == "function_call" else { return [] }
            let outputIndex = (json["output_index"] as? Int) ?? 0
            let callID = (item["call_id"] as? String) ?? (item["id"] as? String) ?? "call-\(outputIndex)"
            let decodedName = resolveOriginalToolName((item["name"] as? String) ?? "")
            pendingToolsByIndex[outputIndex] = PendingToolCall(
                callID: callID,
                toolName: decodedName,
                argumentsBuffer: "",
                contentIndex: outputIndex,
                finalized: false
            )
            return []

        case "response.function_call_arguments.delta":
            let outputIndex = (json["output_index"] as? Int) ?? 0
            let delta = (json["delta"] as? String) ?? ""
            var pending = pendingToolsByIndex[outputIndex] ?? PendingToolCall(
                callID: (json["call_id"] as? String) ?? (json["item_id"] as? String) ?? "call-\(outputIndex)",
                toolName: resolveOriginalToolName((json["name"] as? String) ?? ""),
                argumentsBuffer: "",
                contentIndex: outputIndex,
                finalized: false
            )
            pending.argumentsBuffer.append(delta)
            pendingToolsByIndex[outputIndex] = pending
            return [.toolCallDelta(
                messageID: messageID,
                contentIndex: outputIndex,
                callID: pending.callID,
                toolName: pending.toolName.isEmpty ? nil : pending.toolName,
                argumentsDelta: delta
            )]

        case "response.function_call_arguments.done":
            let outputIndex = (json["output_index"] as? Int) ?? 0
            let args = (json["arguments"] as? String) ?? pendingToolsByIndex[outputIndex]?.argumentsBuffer ?? "{}"
            let callID = (json["call_id"] as? String) ?? pendingToolsByIndex[outputIndex]?.callID ?? "call-\(outputIndex)"
            let rawName = (json["name"] as? String) ?? ""
            let toolName = rawName.isEmpty ? (pendingToolsByIndex[outputIndex]?.toolName ?? "") : resolveOriginalToolName(rawName)
            pendingToolsByIndex[outputIndex]?.finalized = true
            return [.toolCallFinal(
                messageID: messageID,
                contentIndex: outputIndex,
                callID: callID,
                toolName: toolName,
                argumentsJSON: args
            )]

        case "response.output_item.done":
            guard let item = json["item"] as? [String: Any],
                  (item["type"] as? String) == "reasoning",
                  let encrypted = item["encrypted_content"] as? String, !encrypted.isEmpty else {
                return []
            }
            let seq = opaqueSequence
            opaqueSequence += 1
            let idx = (json["output_index"] as? Int) ?? 0
            return [.opaqueContinuation(
                messageID: messageID,
                contentIndex: idx,
                item: OpaqueProviderContinuationItem(
                    provider: .openAI,
                    kind: "reasoning",
                    payload: encrypted,
                    sequenceIndex: seq
                )
            )]

        case "response.completed":
            var events: [StreamProtocolEvent] = []
            if let response = json["response"] as? [String: Any],
               let usage = response["usage"] as? [String: Any] {
                let inputTokens = (usage["input_tokens"] as? Int) ?? 0
                let outputTokens = (usage["output_tokens"] as? Int) ?? 0
                events.append(.usage(messageID: messageID, inputTokens: inputTokens, outputTokens: outputTokens, isEstimated: false))
            }
            didEmitCompleted = true
            events.append(.completed(messageID: messageID, finishReason: "stop"))
            return events

        case "response.failed", "error":
            let errObj = (json["error"] as? [String: Any])
                ?? ((json["response"] as? [String: Any])?["error"] as? [String: Any])
                ?? json
            let code = (errObj["code"] as? String) ?? "provider_error"
            let msg = (errObj["message"] as? String) ?? "OpenAI Responses stream failed."
            let isQuota = code.lowercased().contains("quota") || code.lowercased().contains("rate_limit")
            return [.failed(messageID: messageID, code: code, message: msg, isQuotaError: isQuota)]

        default:
            return []
        }
    }

    // MARK: - OpenAI Chat Completions SSE (OpenAI, Azure, Ollama, LM Studio)

    private mutating func parseOpenAIChatCompletions(data: String) -> [StreamProtocolEvent] {
        if data == "[DONE]" {
            var events = flushPendingOpenAIChatTools()
            if !didEmitCompleted {
                didEmitCompleted = true
                events.append(.completed(messageID: messageID, finishReason: openAIChatLastFinishReason ?? "stop"))
            }
            return events
        }

        guard let json = parseJSONDictionary(data) else { return [] }
        if let id = json["id"] as? String, !id.isEmpty {
            messageID = id
        }
        if let errObj = json["error"] as? [String: Any] {
            let code = (errObj["code"] as? String) ?? (errObj["type"] as? String) ?? "provider_error"
            let msg = (errObj["message"] as? String) ?? "Chat completions stream failed."
            let isQuota = code.lowercased().contains("quota") || code.lowercased().contains("rate_limit")
            return [.failed(messageID: messageID, code: code, message: msg, isQuotaError: isQuota)]
        }

        var events: [StreamProtocolEvent] = []
        if let usage = json["usage"] as? [String: Any] {
            let prompt = (usage["prompt_tokens"] as? Int) ?? 0
            let completion = (usage["completion_tokens"] as? Int) ?? 0
            if prompt > 0 || completion > 0 {
                events.append(.usage(messageID: messageID, inputTokens: prompt, outputTokens: completion, isEstimated: false))
            }
        }

        guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else {
            return events
        }

        if let delta = first["delta"] as? [String: Any] {
            if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                events.append(.reasoningSummaryDelta(messageID: messageID, contentIndex: 0, delta: reasoning))
            }
            if let content = delta["content"] as? String, !content.isEmpty {
                events.append(.textDelta(messageID: messageID, contentIndex: 0, delta: content))
            }
            if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                for callObj in toolCalls {
                    let index = (callObj["index"] as? Int) ?? 0
                    let fn = callObj["function"] as? [String: Any]
                    let rawName = fn?["name"] as? String
                    let argDelta = (fn?["arguments"] as? String) ?? ""
                    var pending = pendingToolsByIndex[index] ?? PendingToolCall(
                        callID: (callObj["id"] as? String) ?? "call-\(index)",
                        toolName: "",
                        argumentsBuffer: "",
                        contentIndex: index,
                        finalized: false
                    )
                    if let explicitID = callObj["id"] as? String, !explicitID.isEmpty {
                        pending.callID = explicitID
                    }
                    if let rawName, !rawName.isEmpty {
                        pending.toolName = resolveOriginalToolName(rawName)
                    }
                    pending.argumentsBuffer.append(argDelta)
                    pendingToolsByIndex[index] = pending

                    events.append(.toolCallDelta(
                        messageID: messageID,
                        contentIndex: index,
                        callID: pending.callID,
                        toolName: pending.toolName.isEmpty ? nil : pending.toolName,
                        argumentsDelta: argDelta
                    ))
                }
            }
        }

        if let finishReason = first["finish_reason"] as? String, !finishReason.isEmpty {
            openAIChatLastFinishReason = finishReason
            events.append(contentsOf: flushPendingOpenAIChatTools())
            if !didEmitCompleted {
                didEmitCompleted = true
                events.append(.completed(messageID: messageID, finishReason: finishReason))
            }
        }

        return events
    }

    private mutating func flushPendingOpenAIChatTools() -> [StreamProtocolEvent] {
        var events: [StreamProtocolEvent] = []
        for idx in pendingToolsByIndex.keys.sorted() {
            guard var pending = pendingToolsByIndex[idx], !pending.finalized else { continue }
            pending.finalized = true
            pendingToolsByIndex[idx] = pending
            let args = pending.argumentsBuffer.isEmpty ? "{}" : pending.argumentsBuffer
            events.append(.toolCallFinal(
                messageID: messageID,
                contentIndex: pending.contentIndex,
                callID: pending.callID,
                toolName: pending.toolName,
                argumentsJSON: args
            ))
        }
        return events
    }

    // MARK: - Internal Helpers

    func resolveOriginalToolName(_ wireName: String) -> String {
        if let mapped = toolNameMap[wireName] {
            return mapped
        }
        return BYOKWirePayloadBuilder.decodeToolName(wireName)
    }

    func parseJSONDictionary(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }
}
