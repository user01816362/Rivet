import Foundation
import RivetCore

/// Internal atomic grouping, deduplication, log-reference substitution, and tool-pair safety helpers.
enum ContextCompactionPipeline {
    struct AtomicTurnUnit: Sendable {
        let messages: [ChatMessage]
        let isProtected: Bool
        let startTurnIndex: Int
        let endTurnIndex: Int
    }

    struct ProjectionOutput: Sendable {
        let messages: [OutgoingContextMessage]
        let handoffSummary: String?
        let substitutedLogRefs: [String]
        let retrievalLinks: [String]
        let redactionCount: Int
    }

    static func deduplicateStaleDiagnostics(
        messages: [ChatMessage],
        conversationID: String,
        omittedRanges: inout [OmittedTurnRange],
        retrievalLinks: inout [String]
    ) -> [ChatMessage] {
        var seenSignatures: Set<String> = []
        var keptReversed: [ChatMessage] = []

        for message in messages.reversed() {
            if let sig = message.diagnosticSignature, !sig.isEmpty {
                if !seenSignatures.insert(sig).inserted {
                    let anchor = "rivet://transcript/\(conversationID)/message/\(message.id)"
                    omittedRanges.append(OmittedTurnRange(
                        startTurnIndex: message.turnIndex,
                        endTurnIndex: message.turnIndex,
                        omittedMessageIDs: [message.id],
                        retrievalAnchor: anchor
                    ))
                    retrievalLinks.append(anchor)
                    continue
                }
            }
            keptReversed.append(message)
        }
        return keptReversed.reversed()
    }

    /// Groups messages so that every assistant tool-call message and all matching tool-result messages
    /// belong to ONE indivisible `AtomicTurnUnit`.
    static func buildAtomicTurnUnits(from messages: [ChatMessage]) -> [AtomicTurnUnit] {
        var units: [AtomicTurnUnit] = []
        var i = 0
        while i < messages.count {
            let first = messages[i]
            var group: [ChatMessage] = [first]
            var openCallIDs = Set(first.toolCalls.map(\.callID))
            i += 1

            while i < messages.count && !openCallIDs.isEmpty {
                let next = messages[i]
                let matchingResults = next.toolResults.filter { openCallIDs.contains($0.callID) }
                if !matchingResults.isEmpty || next.role == .tool {
                    group.append(next)
                    for result in matchingResults {
                        openCallIDs.remove(result.callID)
                    }
                    i += 1
                } else {
                    break
                }
            }

            let hasOutstandingUnresolvedToolCall = !openCallIDs.isEmpty
            let isProtected = hasOutstandingUnresolvedToolCall || group.contains { msg in
                msg.isPinned
                    || msg.isUserCorrection
                    || !msg.inlineCards.isEmpty
                    || msg.attachments.contains(where: { $0.evidenceID != nil })
            }
            let startTurn = group.map(\.turnIndex).min() ?? 0
            let endTurn = group.map(\.turnIndex).max() ?? startTurn
            units.append(AtomicTurnUnit(
                messages: group,
                isProtected: isProtected,
                startTurnIndex: startTurn,
                endTurnIndex: endTurn
            ))
        }
        return units
    }

    static func project(
        units: [AtomicTurnUnit],
        selectedIndices: [Int],
        compactedUnits: [AtomicTurnUnit],
        targetProvider: ProviderID,
        stripOpaque: Bool,
        substituteAllLargeLogs: Bool,
        largeLogByteThreshold: Int,
        forceRedactSecrets: Bool
    ) -> ProjectionOutput {
        var localLogRefs: [String] = []
        var localLinks: [String] = []
        var outgoing: [OutgoingContextMessage] = []
        var redactionCount = 0

        func sanitize(_ text: String) -> String {
            guard forceRedactSecrets else { return text }
            let result = SecretRedactor.redact(text)
            redactionCount += result.redactionCount
            return result.redacted
        }

        let handoffSummary = buildFactualHandoffSummary(from: compactedUnits, sanitize: sanitize)
        if let handoffSummary {
            outgoing.append(OutgoingContextMessage(
                sourceMessageID: nil,
                role: .developer,
                content: handoffSummary
            ))
        }

        let lastSelectedIdx = selectedIndices.last
        for unitIdx in selectedIndices {
            let unit = units[unitIdx]
            let allowLogSubstitution = substituteAllLargeLogs || (unitIdx != lastSelectedIdx)
            for msg in unit.messages {
                outgoing.append(convertMessage(
                    msg,
                    targetProvider: targetProvider,
                    stripOpaque: stripOpaque,
                    substituteLargeLogs: allowLogSubstitution,
                    largeLogByteThreshold: largeLogByteThreshold,
                    sanitize: sanitize,
                    substitutedLogRefs: &localLogRefs,
                    retrievalLinks: &localLinks
                ))
            }
        }

        let pairSafe = enforceZeroOrphanToolResults(outgoing)
        return ProjectionOutput(
            messages: pairSafe,
            handoffSummary: handoffSummary,
            substitutedLogRefs: localLogRefs,
            retrievalLinks: localLinks,
            redactionCount: redactionCount
        )
    }

    private static func convertMessage(
        _ message: ChatMessage,
        targetProvider: ProviderID,
        stripOpaque: Bool,
        substituteLargeLogs: Bool,
        largeLogByteThreshold: Int,
        sanitize: (String) -> String,
        substitutedLogRefs: inout [String],
        retrievalLinks: inout [String]
    ) -> OutgoingContextMessage {
        let content = sanitize(message.text)
        let convertedAttachments: [ChatAttachment] = message.attachments.map { att in
            let isLogKind = (att.kind == .diagnosticLog || att.kind == .buildReport)
            if substituteLargeLogs && isLogKind && att.byteCount > largeLogByteThreshold {
                let refLabel = "[Log Reference: \(att.filename) (\(att.byteCount) bytes, evidence: \(att.evidenceID ?? att.id))]"
                substitutedLogRefs.append(refLabel)
                retrievalLinks.append("rivet://evidence/\(att.evidenceID ?? att.id)")
                return ChatAttachment(
                    id: att.id,
                    filename: att.filename,
                    kind: att.kind,
                    byteCount: att.byteCount,
                    textPreview: refLabel,
                    imagePixelWidth: nil,
                    imagePixelHeight: nil,
                    evidenceID: att.evidenceID,
                    sha256Digest: att.sha256Digest,
                    isSubstitutedReference: true
                )
            }
            return ChatAttachment(
                id: att.id,
                filename: att.filename,
                kind: att.kind,
                byteCount: att.byteCount,
                textPreview: att.textPreview.map(sanitize),
                imagePixelWidth: att.imagePixelWidth,
                imagePixelHeight: att.imagePixelHeight,
                evidenceID: att.evidenceID,
                sha256Digest: att.sha256Digest,
                isSubstitutedReference: att.isSubstitutedReference
            )
        }

        let sanitizedCalls = message.toolCalls.map {
            ToolCallRecord(callID: $0.callID, name: $0.name, argumentsJSON: sanitize($0.argumentsJSON))
        }
        let sanitizedResults = message.toolResults.map {
            ToolResultRecord(
                callID: $0.callID,
                toolName: $0.toolName,
                output: sanitize($0.output),
                isError: $0.isError,
                evidenceID: $0.evidenceID
            )
        }

        // Preserve opaque items verbatim ONLY for the same provider; never edit them.
        let preservedOpaque: [OpaqueProviderContinuationItem] = stripOpaque
            ? []
            : message.opaqueContinuationItems
                .filter { $0.provider == targetProvider }
                .sorted { $0.sequenceIndex < $1.sequenceIndex }

        return OutgoingContextMessage(
            sourceMessageID: message.id,
            role: message.role,
            content: content,
            attachments: convertedAttachments,
            toolCalls: sanitizedCalls,
            toolResults: sanitizedResults,
            opaqueContinuationItems: preservedOpaque
        )
    }

    /// Post-filter invariant: guarantees zero orphaned tool results in the outgoing payload.
    static func enforceZeroOrphanToolResults(_ messages: [OutgoingContextMessage]) -> [OutgoingContextMessage] {
        var declaredCallIDs: Set<String> = []
        var cleaned: [OutgoingContextMessage] = []
        cleaned.reserveCapacity(messages.count)

        for msg in messages {
            for call in msg.toolCalls {
                declaredCallIDs.insert(call.callID)
            }
            if !msg.toolResults.isEmpty {
                let matched = msg.toolResults.filter { declaredCallIDs.contains($0.callID) }
                if matched.isEmpty && msg.role == .tool {
                    continue
                }
                if matched.count != msg.toolResults.count {
                    cleaned.append(OutgoingContextMessage(
                        sourceMessageID: msg.sourceMessageID,
                        role: msg.role,
                        content: msg.content,
                        attachments: msg.attachments,
                        toolCalls: msg.toolCalls,
                        toolResults: matched,
                        opaqueContinuationItems: msg.opaqueContinuationItems
                    ))
                    continue
                }
            }
            cleaned.append(msg)
        }
        return cleaned
    }

    private static func buildFactualHandoffSummary(
        from units: [AtomicTurnUnit],
        sanitize: (String) -> String
    ) -> String? {
        guard !units.isEmpty else { return nil }
        var lines: [String] = [
            "Non-authoritative compacted turn summary (consult Verified Task Journal and local transcript for authority):"
        ]
        for unit in units {
            let turnLabel = unit.startTurnIndex == unit.endTurnIndex
                ? "Turn \(unit.startTurnIndex)"
                : "Turns \(unit.startTurnIndex)–\(unit.endTurnIndex)"
            let snippet = unit.messages
                .map { msg in
                    let body = sanitize(msg.text).replacingOccurrences(of: "\n", with: " ")
                    let truncated = body.count > 120 ? String(body.prefix(120)) + "…" : body
                    return "\(msg.role.rawValue): \(truncated)"
                }
                .joined(separator: " | ")
            lines.append("- \(turnLabel): \(snippet)")
        }
        return lines.joined(separator: "\n")
    }

    static func selectCompactionPlan(
        atomicUnits: [AtomicTurnUnit],
        projectedMessages: [OutgoingContextMessage],
        initialTotalTokens: Int,
        targetTokens: Int
    ) -> (keptIndices: [Int], compactedUnits: [AtomicTurnUnit], didCompact: Bool) {
        guard initialTotalTokens > targetTokens, atomicUnits.count > 1 else {
            return (Array(atomicUnits.indices), [], false)
        }

        var unitIndexByMessageID: [String: Int] = [:]
        unitIndexByMessageID.reserveCapacity(projectedMessages.count)
        for (unitIdx, unit) in atomicUnits.enumerated() {
            for message in unit.messages {
                unitIndexByMessageID[message.id] = unitIdx
            }
        }

        var unitCosts = Array(repeating: 0, count: atomicUnits.count)
        for msg in projectedMessages {
            guard let sourceID = msg.sourceMessageID,
                  let unitIdx = unitIndexByMessageID[sourceID] else {
                continue
            }
            let est = ContextTokenEstimator.estimateTokens(for: msg)
            let msgTotal = saturatingAdd(est.messageTokens, est.attachmentTokens)
            unitCosts[unitIdx] = saturatingAdd(unitCosts[unitIdx], msgTotal)
        }

        let summaryHeaderTokens = 8 + ContextTokenEstimator.estimateTokens(
            for: "Non-authoritative compacted turn summary (consult Verified Task Journal and local transcript for authority):"
        )

        var droppedMask = Array(repeating: false, count: atomicUnits.count)
        var compactedUnits: [AtomicTurnUnit] = []
        var estimatedTotal = initialTotalTokens
        var summaryHeaderAdded = false

        for idx in 0..<(atomicUnits.count - 1) {
            guard estimatedTotal > targetTokens else { break }
            let unit = atomicUnits[idx]
            guard !unit.isProtected else { continue }

            droppedMask[idx] = true
            compactedUnits.append(unit)
            estimatedTotal = max(0, estimatedTotal - unitCosts[idx])
            if !summaryHeaderAdded {
                estimatedTotal = saturatingAdd(estimatedTotal, summaryHeaderTokens)
                summaryHeaderAdded = true
            }
            estimatedTotal = saturatingAdd(estimatedTotal, estimateSummaryLineTokens(for: unit))
        }

        guard !compactedUnits.isEmpty else {
            return (Array(atomicUnits.indices), [], false)
        }
        let keptIndices = atomicUnits.indices.filter { !droppedMask[$0] }
        return (keptIndices, compactedUnits, true)
    }

    private static func estimateSummaryLineTokens(for unit: AtomicTurnUnit) -> Int {
        let turnLabel = unit.startTurnIndex == unit.endTurnIndex
            ? "Turn \(unit.startTurnIndex)"
            : "Turns \(unit.startTurnIndex)–\(unit.endTurnIndex)"
        let snippet = unit.messages
            .map { msg in
                let preview = String(msg.text.prefix(120)).replacingOccurrences(of: "\n", with: " ")
                return "\(msg.role.rawValue): \(preview)"
            }
            .joined(separator: " | ")
        return ContextTokenEstimator.estimateTokens(for: "- \(turnLabel): \(snippet)\n")
    }

    static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : sum
    }

    static func orderedUnique(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}
