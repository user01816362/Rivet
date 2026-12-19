import CryptoKit
import Foundation

/// Output of `PreFlightMessageNormalizer.normalize(_:isMistralTarget:)`.
public struct NormalizedMessagesResult: Equatable, Hashable, Sendable {
    public let messages: [OutgoingContextMessage]
    /// Bijective mapping from remapped wire tool-call ID back to original call ID (populated for Mistral).
    public let toolCallIDMap: [String: String]

    public init(messages: [OutgoingContextMessage], toolCallIDMap: [String: String] = [:]) {
        self.messages = messages
        self.toolCallIDMap = toolCallIDMap
    }
}

/// Pre-flight outgoing message normalizer executed before wire payload encoding:
/// 1. Strips lone UTF-16 surrogates, NUL, disallowed C0 control chars, DEL, and Unicode noncharacters.
/// 2. Repairs orphaned assistant `toolCalls` by inserting synthetic error `toolResult` turns,
///    and flattens orphaned `.tool` messages with no preceding `toolCall`.
/// 3. Bijectively remaps tool call IDs to 9-character Base62 strings for Mistral endpoints/models.
/// 4. Provides MIME sniffing and format conversion for multimodal base64 image attachments.
public enum PreFlightMessageNormalizer {
    private static let base62Alphabet: [Character] = Array(
        "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    )

    /// Runs all pre-flight normalization passes in deterministic order.
    public static func normalize(
        _ messages: [OutgoingContextMessage],
        isMistralTarget: Bool = false
    ) -> NormalizedMessagesResult {
        let scrubbed = scrubMessages(messages)
        let repaired = repairOrphanToolCalls(scrubbed)
        let flattened = BYOKWirePayloadBuilder.flattenOrphanToolTurns(repaired)
        if isMistralTarget {
            return remapMistralToolCallIDs(flattened)
        }
        return NormalizedMessagesResult(messages: flattened, toolCallIDMap: [:])
    }

    // MARK: - Pass 1: UTF-16 Lone Surrogate & C0 Control Scrubbing

    /// Removes lone UTF-16 surrogates (preserving valid pairs) and strips NUL, C0 controls
    /// (except `\t`, `\n`, `\r`), DEL (`0x7F`), and Unicode noncharacters (`0xFFFE`, `0xFFFF`).
    public static func scrubText(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        return scrubUTF16Units(Array(text.utf16))
    }

    /// Removes lone UTF-16 surrogates from raw UTF-16 code units before decoding to UTF-8,
    /// and strips NUL, C0 controls (except `\t`, `\n`, `\r`), DEL (`0x7F`), and noncharacters.
    public static func scrubUTF16Units(_ units: [UInt16]) -> String {
        guard !units.isEmpty else { return "" }

        var validUnits: [UInt16] = []
        validUnits.reserveCapacity(units.count)
        var idx = 0
        while idx < units.count {
            let unit = units[idx]
            if (0xD800...0xDBFF).contains(unit) {
                if idx + 1 < units.count, (0xDC00...0xDFFF).contains(units[idx + 1]) {
                    validUnits.append(unit)
                    validUnits.append(units[idx + 1])
                    idx += 2
                    continue
                }
                idx += 1
                continue
            } else if (0xDC00...0xDFFF).contains(unit) {
                idx += 1
                continue
            }
            validUnits.append(unit)
            idx += 1
        }

        let utf16Cleaned = String(decoding: validUnits, as: UTF16.self)
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(utf16Cleaned.unicodeScalars.count)
        for scalar in utf16Cleaned.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D {
                scalars.append(scalar)
            } else if v < 0x20 || v == 0x7F || v == 0xFFFE || v == 0xFFFF {
                continue
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    public static func scrubMessages(_ messages: [OutgoingContextMessage]) -> [OutgoingContextMessage] {
        messages.compactMap { msg -> OutgoingContextMessage? in
            let cleanedContent = scrubText(msg.content)
            let cleanedCalls = msg.toolCalls.map { call in
                let cleanedArgs = scrubText(call.argumentsJSON)
                return ToolCallRecord(
                    callID: call.callID,
                    name: call.name,
                    argumentsJSON: cleanedArgs.isEmpty ? "{}" : cleanedArgs
                )
            }
            let cleanedResults = msg.toolResults.map { res in
                ToolResultRecord(
                    callID: res.callID,
                    toolName: res.toolName,
                    output: scrubText(res.output),
                    isError: res.isError,
                    evidenceID: res.evidenceID
                )
            }
            let hasAttachments = !msg.attachments.isEmpty
            let hasContent = !cleanedContent.isEmpty || !cleanedCalls.isEmpty || !cleanedResults.isEmpty
                || !msg.opaqueContinuationItems.isEmpty || hasAttachments
            guard hasContent else { return nil }
            return OutgoingContextMessage(
                sourceMessageID: msg.sourceMessageID,
                role: msg.role,
                content: cleanedContent,
                attachments: msg.attachments,
                toolCalls: cleanedCalls,
                toolResults: cleanedResults,
                opaqueContinuationItems: msg.opaqueContinuationItems
            )
        }
    }

    // MARK: - Pass 2: Orphan Tool Call Synthetic Repair

    /// Ensures every assistant `toolCall` has a corresponding `toolResult` in the immediately following
    /// tool/result turns; inserts a synthetic interrupted error `toolResult` for any missing call IDs.
    public static func repairOrphanToolCalls(
        _ messages: [OutgoingContextMessage]
    ) -> [OutgoingContextMessage] {
        var repaired: [OutgoingContextMessage] = []
        repaired.reserveCapacity(messages.count)

        var i = 0
        while i < messages.count {
            let message = messages[i]
            repaired.append(message)

            guard message.role == .assistant, !message.toolCalls.isEmpty else {
                i += 1
                continue
            }

            var matchedResultIDs: Set<String> = []
            var j = i + 1
            while j < messages.count {
                let candidate = messages[j]
                let isToolResultTurn = candidate.role == .tool
                    || (candidate.role == .user && !candidate.toolResults.isEmpty)
                guard isToolResultTurn else { break }
                for res in candidate.toolResults {
                    matchedResultIDs.insert(res.callID)
                }
                repaired.append(candidate)
                j += 1
            }

            let missing = message.toolCalls.filter { !matchedResultIDs.contains($0.callID) }
            if !missing.isEmpty {
                let syntheticResults = missing.map { call in
                    ToolResultRecord(
                        callID: call.callID,
                        toolName: call.name,
                        output: "Tool execution was interrupted before completion.",
                        isError: true
                    )
                }
                repaired.append(OutgoingContextMessage(
                    sourceMessageID: nil,
                    role: .tool,
                    content: "",
                    toolResults: syntheticResults
                ))
            }
            i = j
        }

        return repaired
    }

    // MARK: - Pass 3: Mistral 9-Char Base62 Bijective Tool-ID Remapper

    public static func isMistralTarget(
        preset: ProviderPreset?,
        modelID: String,
        endpointURL: URL?
    ) -> Bool {
        if preset == .mistral { return true }
        if let host = endpointURL?.host?.lowercased(), host.contains("mistral.ai") {
            return true
        }
        let lower = modelID.lowercased()
        return lower.contains("mistral")
            || lower.contains("mixtral")
            || lower.contains("codestral")
            || lower.contains("devstral")
            || lower.contains("magistral")
    }

    public static func remapMistralToolCallIDs(
        _ messages: [OutgoingContextMessage]
    ) -> NormalizedMessagesResult {
        var forwardMap: [String: String] = [:]
        var inverseMap: [String: String] = [:]
        var usedMappedIDs: Set<String> = []

        func mapID(_ original: String) -> String {
            if let existing = forwardMap[original] {
                return existing
            }
            var salt = 0
            var candidate = deterministicBase62ID(from: original)
            while usedMappedIDs.contains(candidate) {
                salt += 1
                candidate = deterministicBase62ID(from: "\(original)#\(salt)")
            }
            forwardMap[original] = candidate
            inverseMap[candidate] = original
            usedMappedIDs.insert(candidate)
            return candidate
        }

        let mapped = messages.map { msg in
            let calls = msg.toolCalls.map { call in
                ToolCallRecord(
                    callID: mapID(call.callID),
                    name: call.name,
                    argumentsJSON: call.argumentsJSON
                )
            }
            let results = msg.toolResults.map { res in
                ToolResultRecord(
                    callID: mapID(res.callID),
                    toolName: res.toolName,
                    output: res.output,
                    isError: res.isError,
                    evidenceID: res.evidenceID
                )
            }
            return OutgoingContextMessage(
                sourceMessageID: msg.sourceMessageID,
                role: msg.role,
                content: msg.content,
                attachments: msg.attachments,
                toolCalls: calls,
                toolResults: results,
                opaqueContinuationItems: msg.opaqueContinuationItems
            )
        }
        return NormalizedMessagesResult(messages: mapped, toolCallIDMap: inverseMap)
    }

    public static func deterministicBase62ID(from input: String) -> String {
        let digest = Array(SHA256.hash(data: Data(input.utf8)))
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(digest[i])
        }
        var chars: [Character] = []
        chars.reserveCapacity(9)
        for _ in 0..<9 {
            chars.append(base62Alphabet[Int(value % 62)])
            value /= 62
        }
        return String(chars)
    }

    // MARK: - Multimodal Image Helpers

    /// Strips any `data:image/...;base64,` prefix and returns `(detectedMimeType, rawBase64)`.
    public static func stripDataURLPrefix(_ base64: String) -> (mimeType: String?, rawBase64: String) {
        let trimmed = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = trimmed.prefix(64)
        if head.count >= 20, let comma = head.firstIndex(of: ",") {
            let meta = head[..<comma].lowercased()
            if meta.hasPrefix("data:image/") && meta.hasSuffix(";base64") {
                let rawMime = String(meta.dropFirst(5).dropLast(7))
                let normalizedMime = (rawMime == "image/jpg") ? "image/jpeg" : rawMime
                let payload = String(trimmed[trimmed.index(after: comma)...])
                return (normalizedMime, payload)
            }
        }
        return (nil, trimmed)
    }

    /// Sniffs MIME type from a base64 image string or explicit MIME hint.
    public static func resolveImageMIMEType(base64: String, explicitMIME: String?) -> (mimeType: String, rawBase64: String) {
        let stripped = stripDataURLPrefix(base64)
        if let explicit = explicitMIME?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !explicit.isEmpty {
            let normalized = (explicit == "image/jpg") ? "image/jpeg" : explicit
            return (normalized, stripped.rawBase64)
        }
        if let fromDataURL = stripped.mimeType {
            return (fromDataURL, stripped.rawBase64)
        }
        let payload = stripped.rawBase64
        if payload.hasPrefix("/9j/") { return ("image/jpeg", payload) }
        if payload.hasPrefix("iVBOR") { return ("image/png", payload) }
        if payload.hasPrefix("R0lGOD") { return ("image/gif", payload) }
        if payload.hasPrefix("UklGR") { return ("image/webp", payload) }
        return ("image/png", payload)
    }

    /// Maps MIME type to AWS Bedrock Converse `image.format` (`jpeg`, `png`, `gif`, `webp`).
    public static func bedrockImageFormat(for mimeType: String) -> String {
        let lower = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("png") { return "png" }
        if lower.contains("gif") { return "gif" }
        if lower.contains("webp") { return "webp" }
        return "jpeg"
    }
}
