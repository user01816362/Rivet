import CoreFoundation
import Foundation
import RivetChat
import RivetCore

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Platform-independent helpers for Apple Foundation Models tool argument decoding,
/// 4,096-token budget output truncation (1,600 chars), and taint/receipt tracking.
public enum FoundationModelsToolFormatter {
    /// Maximum characters returned from a single Foundation Models tool call so
    /// multi-turn reasoning fits cleanly inside the 4,096-token on-device context window.
    public static let maxToolOutputCharacters = 1_600

    /// Truncates raw tool output cleanly at `maxCharacters` with a pointer to inspect full evidence.
    public static func truncateOutput(
        _ raw: String,
        toolName: String,
        maxCharacters: Int = maxToolOutputCharacters
    ) -> String {
        let cap = max(128, maxCharacters)
        let scrubbed = SecretRedactor.redact(raw).redacted
        guard scrubbed.count > cap else { return scrubbed }
        let suffix = "\n...[truncated at \(cap) chars from \(toolName); inspect full evidence in Rivet workspace]"
        let bodyBudget = max(32, cap - suffix.count)
        return String(scrubbed.prefix(bodyBudget)) + suffix
    }

    /// Decodes a flat JSON object string (`{"key": "value"}`) into scalar `[String: String]` arguments.
    public static func decodeScalarArguments(from json: String) -> [String: String]? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "{}" {
            return [:]
        }
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var out: [String: String] = [:]
        for (key, value) in obj {
            if value is NSNull {
                continue
            } else if let str = value as? String {
                out[key] = str
            } else if let num = value as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    out[key] = num.boolValue ? "true" : "false"
                } else {
                    out[key] = num.stringValue
                }
            } else {
                return nil
            }
        }
        return out
    }
}

/// Actor tracking tool execution receipts and accumulated taint across a single on-device session turn.
public actor FoundationModelsToolSessionState {
    private var stepCounter: Int
    private var receipts: [RivetToolExecutionResult] = []
    private var accumulatedTaint: TaintInspectionResult?

    public init(initialStepIndex: Int = 0, initialTaint: TaintInspectionResult? = nil) {
        self.stepCounter = initialStepIndex
        self.accumulatedTaint = initialTaint
    }

    public func nextStepContext(from base: ToolExecutionContext) -> ToolExecutionContext {
        let idx = stepCounter
        stepCounter += 1
        return base.with(sourceTaint: accumulatedTaint, stepIndex: idx)
    }

    public func record(result: RivetToolExecutionResult) {
        receipts.append(result)
        let inspected = UntrustedInputTaintGuard.inspect(result.structuredJSON)
        if inspected.containsInjectionSignal {
            var signals = accumulatedTaint?.matchedSignals ?? []
            for s in inspected.matchedSignals where !signals.contains(s) {
                signals.append(s)
            }
            let excerpt = (accumulatedTaint?.quarantinedExcerpt.isEmpty == false)
                ? (accumulatedTaint?.quarantinedExcerpt ?? "")
                : inspected.quarantinedExcerpt
            accumulatedTaint = TaintInspectionResult(
                containsInjectionSignal: true,
                matchedSignals: signals,
                quarantinedExcerpt: excerpt
            )
        }
    }

    public func allReceipts() -> [RivetToolExecutionResult] {
        receipts
    }

    public func currentTaint() -> TaintInspectionResult? {
        accumulatedTaint
    }
}

/// Shared execution bridge used by all 5 compact `FoundationModels.Tool` adapters:
/// enforces `DeterministicToolExecutor`, pauses via `RivetAppControlBridge.requestUserApproval`,
/// never throws `ToolCallError` on denial, and bounds output at 1,600 chars.
enum FoundationModelsToolDispatcher {
    static func invoke(
        toolName: String,
        arguments: [String: String],
        executor: DeterministicToolExecutor,
        baseContext: ToolExecutionContext,
        state: FoundationModelsToolSessionState
    ) async -> String {
        let stepContext = await state.nextStepContext(from: baseContext)
        var result = await executor.execute(
            toolName: toolName,
            arguments: arguments,
            context: stepContext
        )

        if !result.succeeded, result.error?.code == "agent.policy.approval-required" {
            guard let bridge = stepContext.appBridge else {
                await state.record(result: result)
                return "Tool call denied by user."
            }
            let req = AppApprovalRequest(
                taskID: stepContext.taskID,
                toolName: toolName,
                reason: result.error?.message ?? result.summary,
                expandedAction: result.error?.nextAction ?? "Approve \(toolName)",
                mode: stepContext.scope.mode,
                argumentsSummary: arguments
            )
            let approved = await bridge.requestUserApproval(req)
            guard approved else {
                await state.record(result: result)
                return "Tool call denied by user."
            }
            let outcome = AppApprovalOutcome(requestID: req.id, approved: true, note: "Approved via host UI")
            result = await executor.execute(
                toolName: toolName,
                arguments: arguments,
                context: stepContext,
                hostApproval: outcome
            )
        }

        await state.record(result: result)
        if !result.succeeded {
            if let code = result.error?.code, code.hasPrefix("agent.policy.") {
                return "Tool call denied by user."
            }
            return FoundationModelsToolFormatter.truncateOutput(
                "Error (\(result.error?.code ?? "failed")): \(result.summary)",
                toolName: toolName
            )
        }
        return FoundationModelsToolFormatter.truncateOutput(
            "\(result.summary)\n\(result.structuredJSON)",
            toolName: toolName
        )
    }
}

/// Bridge running a single on-device Apple Foundation Models turn with Rivet's 5 compact tools.
/// Compiles cleanly on macOS 15 SwiftPM and iOS 27 archives; NEVER silently falls back to cloud.
public struct FoundationModelsSessionBridge: Sendable {
    public let executor: DeterministicToolExecutor

    public init(executor: DeterministicToolExecutor = DeterministicToolExecutor()) {
        self.executor = executor
    }

    public func runOnDeviceTurn(
        prompt: String,
        systemInstructions: String,
        context: ToolExecutionContext,
        onTextSnapshot: (@Sendable (String) -> Void)? = nil
    ) async throws -> (text: String, toolReceipts: [RivetToolExecutionResult], finalTaint: TaintInspectionResult?) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let availability = AppleOnDeviceAvailability.currentStatus()
            guard availability.isAvailable else {
                if case .unavailable(let reason, let nextStep) = availability {
                    throw RivetChatError.localModelUnavailable(reason: reason, nextStep: nextStep)
                }
                throw RivetChatError.localModelUnavailable(
                    reason: "Apple Foundation Models is unavailable on this device.",
                    nextStep: "Use deterministic offline diagnostics or explicitly choose another provider."
                )
            }

            let sessionState = FoundationModelsToolSessionState(
                initialStepIndex: context.stepIndex,
                initialTaint: context.sourceTaint
            )
            let tools: [any Tool] = [
                RivetDiscoverToolsFMTool(executor: executor, context: context, state: sessionState),
                RivetRunToolFMTool(executor: executor, context: context, state: sessionState),
                RivetReadFileFMTool(executor: executor, context: context, state: sessionState),
                RivetSearchEvidenceFMTool(executor: executor, context: context, state: sessionState),
                RivetOpenInspectorFMTool(executor: executor, context: context, state: sessionState)
            ]

            let session = LanguageModelSession(tools: tools, instructions: systemInstructions)
            var finalText = ""
            if let onTextSnapshot {
                let stream = session.streamResponse(to: prompt)
                for try await snapshot in stream {
                    try Task.checkCancellation()
                    finalText = snapshot.content
                    onTextSnapshot(snapshot.content)
                }
            } else {
                let response = try await session.respond(to: prompt)
                finalText = response.content
            }

            let receipts = await sessionState.allReceipts()
            let taint = await sessionState.currentTaint()
            return (text: finalText, toolReceipts: receipts, finalTaint: taint)
        }
        #endif

        throw RivetChatError.localModelUnavailable(
            reason: "Apple Foundation Models requires iOS 26.0+ or macOS 26.0+ with Apple Intelligence support.",
            nextStep: "Use deterministic offline diagnostics or explicitly configure and choose a cloud or local provider."
        )
    }
}
