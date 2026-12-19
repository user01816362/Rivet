import Foundation

/// Stateful translator converting decoded Bedrock ConverseStream binary frames into `StreamProtocolEvent`s.
public struct BedrockConverseStreamMapper: Sendable {
    private struct PendingToolUse: Sendable {
        var callID: String
        var toolName: String
        var inputJSON: String
        var finalized: Bool
    }

    public let messageID: String
    public let toolNameMap: [String: String]
    public private(set) var lastUsage: StreamTurnUsage?
    public private(set) var sawMessageStop: Bool = false

    private var pendingTools: [Int: PendingToolUse] = [:]
    private var opaqueSequence: Int = 0

    public init(
        messageID: String = "bedrock-\(UUID().uuidString.lowercased())",
        toolNameMap: [String: String] = [:]
    ) {
        self.messageID = messageID
        self.toolNameMap = toolNameMap
    }

    public mutating func map(frame: BedrockEventStreamFrame) -> [StreamProtocolEvent] {
        let msgType = frame.messageType?.lowercased() ?? "event"
        if msgType == "exception" || msgType == "error" {
            let code = frame.exceptionType ?? frame.errorCode ?? "bedrock_stream_exception"
            let payloadText = String(decoding: frame.payload, as: UTF8.self)
            let msg = frame.errorMessage ?? (payloadText.isEmpty ? code : payloadText)
            let isQuota = code.lowercased().contains("throttl") || code.lowercased().contains("limit")
            return [.failed(messageID: messageID, code: code, message: msg, isQuotaError: isQuota)]
        }

        guard let eventType = frame.eventType, !eventType.isEmpty else { return [] }
        if eventType.lowercased().hasSuffix("exception") {
            let payloadText = String(decoding: frame.payload, as: UTF8.self)
            let isQuota = eventType.lowercased().contains("throttl")
            return [.failed(messageID: messageID, code: eventType, message: payloadText.isEmpty ? eventType : payloadText, isQuotaError: isQuota)]
        }

        let json = (try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any]) ?? [:]
        switch eventType {
        case "messageStart":
            return []

        case "contentBlockStart":
            let index = intValue(json["contentBlockIndex"]) ?? 0
            guard let start = json["start"] as? [String: Any] else { return [] }
            if let toolUse = start["toolUse"] as? [String: Any] {
                let rawID = (toolUse["toolUseId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let id = (rawID?.isEmpty == false) ? (rawID ?? "tooluse-\(index)") : "tooluse-\(index)"
                let wireName = (toolUse["name"] as? String) ?? ""
                let toolName = toolNameMap[wireName] ?? BYOKWirePayloadBuilder.decodeToolName(wireName)
                pendingTools[index] = PendingToolUse(callID: id, toolName: toolName, inputJSON: "", finalized: false)
                return [.toolCallDelta(messageID: messageID, contentIndex: index, callID: id, toolName: toolName, argumentsDelta: "")]
            }
            if let text = start["text"] as? String, !text.isEmpty {
                return [.textDelta(messageID: messageID, contentIndex: index, delta: text)]
            }
            if let reasoning = start["reasoningContent"] as? [String: Any],
               let text = reasoning["text"] as? String, !text.isEmpty {
                return [.reasoningSummaryDelta(messageID: messageID, contentIndex: index, delta: text)]
            }
            return []

        case "contentBlockDelta":
            let index = intValue(json["contentBlockIndex"]) ?? 0
            guard let delta = json["delta"] as? [String: Any] else { return [] }
            var events: [StreamProtocolEvent] = []

            if let text = delta["text"] as? String, !text.isEmpty {
                events.append(.textDelta(messageID: messageID, contentIndex: index, delta: text))
            }
            if let reasoning = delta["reasoningContent"] as? [String: Any] {
                if let text = reasoning["text"] as? String, !text.isEmpty {
                    events.append(.reasoningSummaryDelta(messageID: messageID, contentIndex: index, delta: text))
                }
                if let redacted = reasoning["redactedContent"] as? String, !redacted.isEmpty {
                    let seq = opaqueSequence
                    opaqueSequence += 1
                    events.append(.opaqueContinuation(
                        messageID: messageID,
                        contentIndex: index,
                        item: OpaqueProviderContinuationItem(
                            provider: .awsBedrock,
                            kind: "bedrock.redactedReasoning",
                            payload: redacted,
                            sequenceIndex: seq
                        )
                    ))
                }
            }
            if let toolDelta = delta["toolUse"] as? [String: Any] {
                let partial: String
                if let str = toolDelta["input"] as? String {
                    partial = str
                } else if let obj = toolDelta["input"],
                          JSONSerialization.isValidJSONObject(obj),
                          let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                          let str = String(data: data, encoding: .utf8) {
                    partial = str
                } else {
                    partial = ""
                }
                var pending = pendingTools[index] ?? PendingToolUse(callID: "tooluse-\(index)", toolName: "", inputJSON: "", finalized: false)
                pending.inputJSON.append(partial)
                pendingTools[index] = pending
                if !partial.isEmpty {
                    events.append(.toolCallDelta(
                        messageID: messageID,
                        contentIndex: index,
                        callID: pending.callID,
                        toolName: pending.toolName.isEmpty ? nil : pending.toolName,
                        argumentsDelta: partial
                    ))
                }
            }
            return events

        case "contentBlockStop":
            let index = intValue(json["contentBlockIndex"]) ?? 0
            guard var pending = pendingTools[index], !pending.finalized else { return [] }
            pending.finalized = true
            pendingTools[index] = pending
            let trimmed = pending.inputJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            return [.toolCallFinal(
                messageID: messageID,
                contentIndex: index,
                callID: pending.callID,
                toolName: pending.toolName,
                argumentsJSON: trimmed.isEmpty ? "{}" : trimmed
            )]

        case "metadata":
            guard let rawUsage = json["usage"] as? [String: Any] else { return [] }
            let uncachedInput = intValue(rawUsage["inputTokens"]) ?? 0
            let output = intValue(rawUsage["outputTokens"]) ?? 0
            let cacheRead = intValue(rawUsage["cacheReadInputTokens"]) ?? 0
            let cacheWrite = intValue(rawUsage["cacheWriteInputTokens"]) ?? 0
            let totalInput = uncachedInput + cacheRead + cacheWrite
            lastUsage = StreamTurnUsage(
                inputTokens: totalInput,
                outputTokens: output,
                isEstimated: false,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite
            )
            return [.usage(messageID: messageID, inputTokens: totalInput, outputTokens: output, isEstimated: false)]

        case "messageStop":
            sawMessageStop = true
            var events: [StreamProtocolEvent] = []
            for idx in pendingTools.keys.sorted() {
                if var pending = pendingTools[idx], !pending.finalized {
                    pending.finalized = true
                    pendingTools[idx] = pending
                    let trimmed = pending.inputJSON.trimmingCharacters(in: .whitespacesAndNewlines)
                    events.append(.toolCallFinal(
                        messageID: messageID,
                        contentIndex: idx,
                        callID: pending.callID,
                        toolName: pending.toolName,
                        argumentsJSON: trimmed.isEmpty ? "{}" : trimmed
                    ))
                }
            }
            let reason = (json["stopReason"] as? String) ?? "end_turn"
            events.append(.completed(messageID: messageID, finishReason: reason))
            return events

        default:
            return []
        }
    }

    private func intValue(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let num = raw as? NSNumber { return num.intValue }
        if let str = raw as? String { return Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
