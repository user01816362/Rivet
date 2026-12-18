import Foundation

/// Script-aware token estimation accounting for Arabic/RTL multibyte scripts, CJK, emoji,
/// image attachments, large files/logs, and JSON tool schemas without naive `chars / 4`.
public enum ContextTokenEstimator {
    /// Estimates tokens for UTF-8 text using integer milli-token weights per Unicode scalar:
    /// - ASCII prose letters/spaces: ~3.85 chars/token (260 milli-tokens)
    /// - ASCII digits & code punctuation: ~2.5 chars/token (400 milli-tokens)
    /// - Arabic / Hebrew / Syriac / Thaana scripts: ~1.89 chars/token (530 milli-tokens)
    /// - CJK / Kana / Hangul: ~1.18 chars/token (850 milli-tokens)
    /// - Emoji & supplementary plane scalars: 1.50 tokens/scalar (1500 milli-tokens)
    /// - Other non-ASCII UTF-8 scripts: ~2.0 chars/token (500 milli-tokens)
    public static func estimateTokens(for text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var milliTokens: UInt64 = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            let weight: UInt64
            if v <= 0x7F {
                if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || v == 0x20 || v == 0x0A || v == 0x09 {
                    weight = 260
                } else {
                    weight = 400
                }
            } else if isArabicOrRTLScript(v) {
                weight = 530
            } else if isCJKOrKanaOrHangul(v) {
                weight = 850
            } else if v > 0xFFFF || (v >= 0x2600 && v <= 0x27BF) {
                weight = 1_500
            } else {
                weight = 500
            }

            let (sum, overflow) = milliTokens.addingReportingOverflow(weight)
            milliTokens = overflow ? UInt64.max : sum
        }

        let (rounded, overflow) = milliTokens.addingReportingOverflow(999)
        let tokensU64 = (overflow ? UInt64.max : rounded) / 1_000
        return max(1, Int(min(tokensU64, UInt64(Int.max))))
    }

    /// Estimates explicit token cost for an attached file, screenshot, or substituted log reference.
    public static func estimateTokens(for attachment: ChatAttachment) -> Int {
        if attachment.isSubstitutedReference {
            return max(24, estimateTokens(for: attachment.textPreview ?? attachment.filename) + 12)
        }

        switch attachment.kind {
        case .screenshot:
            if let width = attachment.imagePixelWidth, let height = attachment.imagePixelHeight, width > 0, height > 0 {
                let tilesX = max(1, (width + 511) / 512)
                let tilesY = max(1, (height + 511) / 512)
                let (tileCount, mulOverflow) = tilesX.multipliedReportingOverflow(by: tilesY)
                guard !mulOverflow else { return 1_000_000 }
                let (tileCost, costOverflow) = tileCount.multipliedReportingOverflow(by: 170)
                guard !costOverflow else { return 1_000_000 }
                let (total, addOverflow) = tileCost.addingReportingOverflow(85)
                return addOverflow ? 1_000_000 : total
            }
            // Fallback when pixel dimensions are omitted: estimate from compressed byte size.
            return max(512, attachment.byteCount / 250)

        case .sourceFile, .diagnosticLog, .binaryExcerpt, .buildReport, .diffPatch, .other:
            let previewTokens = attachment.textPreview.map { estimateTokens(for: $0) } ?? 0
            // Byte-based lower bound catches large non-previewed attachments safely.
            let byteTokens = attachment.byteCount > 0 ? max(1, (attachment.byteCount + 2) / 3) : 0
            return max(previewTokens, byteTokens) + 16
        }
    }

    /// Estimates explicit token cost for tool schema JSON definitions sent to the model.
    public static func estimateTokens(forToolSchemasJSON schemas: [String]) -> Int {
        var total = 0
        for schema in schemas {
            let cost = estimateTokens(for: schema) + 24
            let (next, overflow) = total.addingReportingOverflow(cost)
            total = overflow ? Int.max : next
        }
        return total
    }

    /// Estimates total tokens for an outgoing message including role overhead, tool calls, tool results, and attachments.
    public static func estimateTokens(for message: OutgoingContextMessage) -> (messageTokens: Int, attachmentTokens: Int) {
        var msgTokens = 8 + estimateTokens(for: message.content)

        for call in message.toolCalls {
            let callCost = 16 + estimateTokens(for: call.name) + estimateTokens(for: call.argumentsJSON)
            let (next, overflow) = msgTokens.addingReportingOverflow(callCost)
            msgTokens = overflow ? Int.max : next
        }

        for result in message.toolResults {
            let resCost = 16 + estimateTokens(for: result.toolName) + estimateTokens(for: result.output)
            let (next, overflow) = msgTokens.addingReportingOverflow(resCost)
            msgTokens = overflow ? Int.max : next
        }

        var attTokens = 0
        for attachment in message.attachments {
            let cost = estimateTokens(for: attachment)
            let (next, overflow) = attTokens.addingReportingOverflow(cost)
            attTokens = overflow ? Int.max : next
        }

        return (msgTokens, attTokens)
    }

    /// Estimates provider reasoning overhead when NOT already counted inside the provider's output allowance.
    public static func estimateReasoningReserve(
        effort: ReasoningEffort,
        countedInsideOutputLimit: Bool
    ) -> Int {
        guard !countedInsideOutputLimit else { return 0 }
        switch effort {
        case .auto: return 0
        case .low: return 512
        case .medium: return 1_536
        case .high: return 4_096
        case .max: return 8_192
        }
    }

    private static func isArabicOrRTLScript(_ v: UInt32) -> Bool {
        (v >= 0x0590 && v <= 0x077F)
            || (v >= 0x08A0 && v <= 0x08FF)
            || (v >= 0xFB50 && v <= 0xFDFF)
            || (v >= 0xFE70 && v <= 0xFEFF)
    }

    private static func isCJKOrKanaOrHangul(_ v: UInt32) -> Bool {
        (v >= 0x3000 && v <= 0x30FF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0xAC00 && v <= 0xD7AF)
    }
}
