import Foundation
import Testing
@testable import RivetChat

@Suite("Stream Event Reconciler")
struct StreamEventReconcilerTests {
    @Test("Mid-reply disconnect and EOF mark interrupted and never mark completed")
    func disconnectAndEOFMarkInterruptedNotCompleted() {
        var disconnectReconciler = StreamEventReconciler()
        disconnectReconciler.apply(.textDelta(messageID: "msg-1", contentIndex: 0, delta: "Comparing Atlas "))
        disconnectReconciler.apply(.textDelta(messageID: "msg-1", contentIndex: 0, delta: "build 48 vs 49"))
        disconnectReconciler.apply(.disconnected(messageID: "msg-1", reason: "TLS reset"))

        #expect(disconnectReconciler.assembledText == "Comparing Atlas build 48 vs 49")
        #expect(disconnectReconciler.state == .interrupted(
            partialText: "Comparing Atlas build 48 vs 49",
            canContinue: true,
            reason: "TLS reset"
        ))

        var eofReconciler = StreamEventReconciler()
        eofReconciler.apply(.textDelta(messageID: "msg-2", contentIndex: 0, delta: "Partial output"))
        eofReconciler.finishEOF()

        if case .interrupted(let partial, let canContinue, _) = eofReconciler.state {
            #expect(partial == "Partial output")
            #expect(canContinue == true)
        } else {
            Issue.record("EOF without explicit .completed MUST yield .interrupted, got \(eofReconciler.state)")
        }
    }

    @Test("Partial JSON tool arguments stay previewOnly until toolCallFinal and schema validation pass")
    func partialJSONStaysPreviewOnlyUntilFinalValidation() {
        let schema = ToolSchemaRequirement(
            toolName: "compare_builds",
            requiredKeys: ["baselinePath", "candidatePath"],
            allowedKeys: ["baselinePath", "candidatePath", "slice"]
        )
        var reconciler = StreamEventReconciler(toolSchemas: [schema])

        // Even if partial chunks happen to contain partial JSON fragments, phase MUST stay .previewOnly
        reconciler.apply(.toolCallDelta(
            messageID: "msg-3",
            contentIndex: 1,
            callID: "call-1",
            toolName: "compare_builds",
            argumentsDelta: "{\"baselinePath\":\"48.ipa\""
        ))
        #expect(reconciler.toolCall(for: "call-1")?.phase == .previewOnly)

        reconciler.apply(.toolCallDelta(
            messageID: "msg-3",
            contentIndex: 1,
            callID: "call-1",
            toolName: nil,
            argumentsDelta: ",\"candidatePath\":\"49.ipa\"}"
        ))
        // Still .previewOnly until explicit toolCallFinal arrives!
        #expect(reconciler.toolCall(for: "call-1")?.phase == .previewOnly)

        // Final event with valid schema promotes to .validatedReady
        reconciler.apply(.toolCallFinal(
            messageID: "msg-3",
            contentIndex: 1,
            callID: "call-1",
            toolName: "compare_builds",
            argumentsJSON: "{\"baselinePath\":\"48.ipa\",\"candidatePath\":\"49.ipa\"}"
        ))
        #expect(reconciler.toolCall(for: "call-1")?.phase == .validatedReady)
        #expect(reconciler.toolCall(for: "call-1")?.validationError == nil)

        // Missing required key in final event transitions to .validationFailed
        reconciler.apply(.toolCallFinal(
            messageID: "msg-3",
            contentIndex: 2,
            callID: "call-bad",
            toolName: "compare_builds",
            argumentsJSON: "{\"baselinePath\":\"48.ipa\"}"
        ))
        #expect(reconciler.toolCall(for: "call-bad")?.phase == .validationFailed)
        #expect(reconciler.toolCall(for: "call-bad")?.validationError?.contains("candidatePath") == true)
    }

    @Test("Duplicate tool call events by callID deduplicate idempotently into a single durable receipt")
    func duplicateToolCallIDIdempotency() {
        var reconciler = StreamEventReconciler()

        let firstFinal = reconciler.apply(.toolCallFinal(
            messageID: "msg-4",
            contentIndex: 0,
            callID: "call-dup",
            toolName: "inspect_macho",
            argumentsJSON: "{\"path\":\"Atlas\"}"
        ))
        let secondFinal = reconciler.apply(.toolCallFinal(
            messageID: "msg-4",
            contentIndex: 0,
            callID: "call-dup",
            toolName: "inspect_macho",
            argumentsJSON: "{\"path\":\"Atlas\"}"
        ))
        let lateDelta = reconciler.apply(.toolCallDelta(
            messageID: "msg-4",
            contentIndex: 0,
            callID: "call-dup",
            toolName: "inspect_macho",
            argumentsDelta: "corrupted"
        ))

        #expect(firstFinal == .applied)
        #expect(secondFinal == .deduplicatedToolEvent)
        #expect(lateDelta == .deduplicatedToolEvent)
        #expect(reconciler.toolCalls.count == 1)
        #expect(reconciler.toolCall(for: "call-dup")?.duplicateEventsIgnored == 2)

        // Matching tool result is also idempotent on replay
        let firstResult = reconciler.apply(.toolResultMatched(
            messageID: "msg-4",
            callID: "call-dup",
            toolName: "inspect_macho",
            output: "arm64 UUID=1234",
            isError: false,
            evidenceID: "ev-1"
        ))
        let secondResult = reconciler.apply(.toolResultMatched(
            messageID: "msg-4",
            callID: "call-dup",
            toolName: "inspect_macho",
            output: "duplicate replay",
            isError: false,
            evidenceID: "ev-1"
        ))
        #expect(firstResult == .applied)
        #expect(secondResult == .deduplicatedToolEvent)
        #expect(reconciler.toolCall(for: "call-dup")?.phase == .completedWithResult)
        #expect(reconciler.toolCall(for: "call-dup")?.matchedResult?.output == "arm64 UUID=1234")
    }

    @Test("Late events after stopGeneration are ignored without mutating text or state")
    func lateEventsIgnoredAfterStop() {
        var reconciler = StreamEventReconciler()
        reconciler.apply(.textDelta(messageID: "msg-5", contentIndex: 0, delta: "Initial verified finding."))
        reconciler.stopGeneration()

        #expect(reconciler.state == .stopped(partialText: "Initial verified finding."))

        let lateText = reconciler.apply(.textDelta(messageID: "msg-5", contentIndex: 0, delta: " Obsolete suffix"))
        let lateTool = reconciler.apply(.toolCallFinal(
            messageID: "msg-5",
            contentIndex: 1,
            callID: "call-late",
            toolName: "patch_binary",
            argumentsJSON: "{}"
        ))
        let lateCompleted = reconciler.apply(.completed(messageID: "msg-5", finishReason: "stop"))

        #expect(lateText == .ignoredLateEvent)
        #expect(lateTool == .ignoredLateEvent)
        #expect(lateCompleted == .ignoredLateEvent)
        #expect(reconciler.assembledText == "Initial verified finding.")
        #expect(reconciler.toolCalls.isEmpty)
        #expect(reconciler.state == .stopped(partialText: "Initial verified finding."))
        #expect(reconciler.ignoredLateEventCount == 3)
    }

    @Test("Preserves contentIndex order, isolates opaque continuation items from visible text, and rejects mismatched messageID")
    func contentIndexOrderingOpaqueIsolationAndMessageIDLock() {
        var reconciler = StreamEventReconciler(expectedMessageID: "msg-expected")
        let mismatched = reconciler.apply(.textDelta(messageID: "msg-other", contentIndex: 0, delta: "wrong"))
        #expect(mismatched == .ignoredMismatchedMessage)

        reconciler.apply(.textDelta(messageID: "msg-expected", contentIndex: 1, delta: " world"))
        reconciler.apply(.textDelta(messageID: "msg-expected", contentIndex: 0, delta: "Hello"))
        reconciler.apply(.reasoningSummaryDelta(messageID: "msg-expected", contentIndex: 0, delta: "Checked Mach-O segments."))
        reconciler.apply(.opaqueContinuation(
            messageID: "msg-expected",
            contentIndex: 0,
            item: OpaqueProviderContinuationItem(
                provider: .gemini,
                kind: "gemini.thoughtSignature",
                payload: "opaque-token-never-shown",
                sequenceIndex: 0
            )
        ))
        reconciler.apply(.usage(messageID: "msg-expected", inputTokens: 120, outputTokens: 45, isEstimated: false))
        reconciler.apply(.completed(messageID: "msg-expected", finishReason: "stop"))

        #expect(reconciler.assembledText == "Hello world")
        #expect(!reconciler.assembledText.contains("opaque-token-never-shown"))
        #expect(reconciler.reasoningSummaryText == "Checked Mach-O segments.")
        #expect(reconciler.opaqueContinuationItems.count == 1)
        #expect(reconciler.usage == StreamTurnUsage(inputTokens: 120, outputTokens: 45, isEstimated: false))
        #expect(reconciler.state == .completed(finishReason: "stop"))
    }
}
