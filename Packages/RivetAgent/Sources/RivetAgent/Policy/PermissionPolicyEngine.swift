import Foundation
import RivetCore

/// Deterministic policy engine enforcing `START-HERE.md` mode boundaries, scope limits,
/// network opt-outs, immutable `Originals/` protection, and untrusted-input taint guards.
/// Executed strictly outside the AI model so model output can never grant itself permissions.
public enum PermissionPolicyEngine {
    /// Evaluates whether `tool` with `arguments` may run automatically under `scope`,
    /// must pause for explicit user approval, or must be denied with a structured error.
    public static func evaluate(
        tool: RivetToolDefinition,
        arguments: [String: String],
        scope: TaskAuthorizationScope,
        projectNetworkOptOut: Bool = false,
        sourceTaint: TaintInspectionResult? = nil
    ) -> PermissionDecision {
        // 1. Revoked task scope always denies immediately.
        if scope.isRevoked {
            return .denied(
                RivetStructuredError(
                    code: "agent.policy.scope-revoked",
                    stage: "permission-check",
                    message: "Task authorization scope '\(scope.id)' has been revoked; '\(tool.name)' cannot execute.",
                    nextAction: "Start a new authorized task or re-authorize the task scope before continuing."
                )
            )
        }

        // 2. Reject any attempt to mutate authorization scope or policy via tool calls.
        if isScopeMutationAttempt(toolName: tool.name, arguments: arguments) {
            return .denied(
                RivetStructuredError(
                    code: "agent.policy.immutable-scope",
                    stage: "permission-check",
                    message: "Tools and model output cannot mutate TaskAuthorizationScope or grant permissions.",
                    nextAction: "Only direct user confirmation in the host UI may grant or expand task scope."
                )
            )
        }

        // 3. Enforce UntrustedInputTaintGuard: prompt-injection signals can NEVER escalate privileges.
        if let taint = sourceTaint, taint.containsInjectionSignal {
            let isNonReadOnly = tool.sideEffect != .readOnly
            let isTerminalOrScript = tool.name == "terminal.run_agent_command"
                || arguments["executeBinary"] == "true"
                || arguments["runScript"] == "true"
            if isNonReadOnly || isTerminalOrScript {
                let signals = taint.matchedSignals.joined(separator: ", ")
                return .denied(
                    RivetStructuredError(
                        code: "agent.policy.taint-injection-blocked",
                        stage: "taint-guard",
                        message: "Blocked '\(tool.name)' because triggering untrusted content contained prompt-injection signals (\(signals)). Untrusted data can never grant permissions or trigger mutations.",
                        nextAction: "Inspect the quarantined excerpt manually; authorize any workspace action directly."
                    )
                )
            }
        }

        // 4. Project network opt-out hard-blocks network access, remote runners, and external uploads.
        let requestsNetwork = tool.sideEffect == .networkAccess
            || tool.sideEffect == .externalUpload
            || arguments["requiresNetwork"]?.lowercased() == "true"
            || arguments["executionLocation"] == "remoteRunner"
            || arguments["remoteRunner"]?.lowercased() == "true"
            || hasNonEmpty(arguments["host"])
            || hasNonEmpty(arguments["uploadURL"])

        if projectNetworkOptOut && requestsNetwork {
            return .denied(
                RivetStructuredError(
                    code: "agent.policy.network-opt-out",
                    stage: "permission-check",
                    message: "Project has opted out of network access; '\(tool.name)' cannot access the network or perform external uploads.",
                    nextAction: "Keep analysis offline or disable project network opt-out in project settings."
                )
            )
        }

        // 5. Validate path syntax and protect immutable Originals/ outside the model.
        if let pathError = validatePathArguments(tool: tool, arguments: arguments) {
            return .denied(pathError)
        }

        // 6. Always-pause categories (sensitive data, external upload, paid resources, irreversible actions).
        if tool.sideEffect == .sensitiveData {
            return .requiresUserApproval(
                reason: "Accessing sensitive data via '\(tool.name)' always requires explicit user approval.",
                expandedAction: "Approve sensitive data access for \(tool.name)"
            )
        }

        if tool.sideEffect == .externalUpload {
            let destination = arguments["host"] ?? arguments["uploadURL"] ?? "external destination"
            return .requiresUserApproval(
                reason: "External uploads always pause for explicit user confirmation and redacted preview before sending data to '\(destination)'.",
                expandedAction: "Confirm external upload to \(destination) via \(tool.name)"
            )
        }

        if arguments["paidResource"]?.lowercased() == "true"
            || arguments["isPaidResource"]?.lowercased() == "true" {
            return .requiresUserApproval(
                reason: "Using a paid or metered resource via '\(tool.name)' always requires explicit user approval.",
                expandedAction: "Approve paid resource usage for \(tool.name)"
            )
        }

        if tool.sideEffect == .irreversibleAction {
            if scope.mode == .inspect {
                return .denied(
                    RivetStructuredError(
                        code: "agent.policy.inspect-forbids-irreversible",
                        stage: "mode-boundary",
                        message: "Inspect mode forbids irreversible action '\(tool.name)'.",
                        nextAction: "Switch mode with explicit user authorization and confirm the irreversible operation."
                    )
                )
            }
            return .requiresUserApproval(
                reason: "Irreversible action '\(tool.name)' always requires explicit user confirmation before proceeding.",
                expandedAction: "Confirm irreversible action '\(tool.name)'"
            )
        }

        // 7. Enforce mode-specific boundaries from START-HERE.md.
        switch scope.mode {
        case .inspect:
            return evaluateInspectMode(tool: tool, arguments: arguments, scope: scope)
        case .build:
            return evaluateBuildMode(tool: tool, arguments: arguments, scope: scope)
        case .experiment:
            return evaluateExperimentMode(tool: tool, arguments: arguments, scope: scope)
        }
    }

    // MARK: - Mode Evaluators

    private static func evaluateInspectMode(
        tool: RivetToolDefinition,
        arguments: [String: String],
        scope: TaskAuthorizationScope
    ) -> PermissionDecision {
        if tool.name == "terminal.run_agent_command"
            || arguments["executeBinary"]?.lowercased() == "true"
            || arguments["runScript"]?.lowercased() == "true" {
            return .denied(
                RivetStructuredError(
                    code: "agent.policy.inspect-no-execution",
                    stage: "mode-boundary",
                    message: "Inspect mode prohibits executing imported binaries, project scripts, or terminal commands ('\(tool.name)').",
                    nextAction: "Switch to Build or Experiment mode with explicit authorization to execute commands."
                )
            )
        }

        switch tool.sideEffect {
        case .readOnly, .uiNavigation:
            if let outsidePath = firstPathOutsideScope(arguments: arguments, allowedRoots: scope.allowedRelativeRoots) {
                return .requiresUserApproval(
                    reason: "Path '\(outsidePath)' is outside the authorized Inspect roots (\(scope.allowedRelativeRoots.joined(separator: ", "))).",
                    expandedAction: "Expand allowed roots to include '\(outsidePath)'"
                )
            }
            return .allowed

        case .networkAccess:
            return evaluateNetworkAndBudgets(tool: tool, arguments: arguments, scope: scope)

        case .workspaceMutation, .environmentMutation:
            if tool.name == "project.notes",
               arguments["action"]?.lowercased() == "read" {
                return .allowed
            }
            return .denied(
                RivetStructuredError(
                    code: "agent.policy.inspect-read-only",
                    stage: "mode-boundary",
                    message: "Inspect mode allows read-only analysis, indexing, comparison, and report preparation only; '\(tool.name)' (\(tool.sideEffect.rawValue)) is denied.",
                    nextAction: "Authorize Build mode to edit a checkpointed working copy or Experiment mode for disposable scratch tests."
                )
            )

        case .externalUpload, .sensitiveData, .irreversibleAction:
            return .requiresUserApproval(
                reason: "Action '\(tool.name)' requires explicit user approval.",
                expandedAction: "Approve \(tool.name)"
            )
        }
    }

    private static func evaluateBuildMode(
        tool: RivetToolDefinition,
        arguments: [String: String],
        scope: TaskAuthorizationScope
    ) -> PermissionDecision {
        if let outsidePath = firstPathOutsideScope(arguments: arguments, allowedRoots: scope.allowedRelativeRoots) {
            return .requiresUserApproval(
                reason: "Path '\(outsidePath)' is outside the authorized Build scope (\(scope.allowedRelativeRoots.joined(separator: ", "))).",
                expandedAction: "Expand Build scope to include '\(outsidePath)'"
            )
        }

        if let budgetDecision = checkResourceBudgetsAndSources(tool: tool, arguments: arguments, scope: scope) {
            return budgetDecision
        }

        if tool.sideEffect == .networkAccess
            || hasNonEmpty(arguments["host"])
            || arguments["requiresNetwork"]?.lowercased() == "true" {
            let netDecision = evaluateNetworkAndBudgets(tool: tool, arguments: arguments, scope: scope)
            if !netDecision.isAllowed {
                return netDecision
            }
        }

        if isUnfamiliarScriptRequest(tool: tool, arguments: arguments) {
            let cmd = arguments["command"] ?? arguments["script"] ?? tool.name
            return .requiresUserApproval(
                reason: "Build mode pauses before running an unfamiliar project script or shell command ('\(cmd)').",
                expandedAction: "Review and approve executing '\(cmd)'"
            )
        }

        return .allowed
    }

    private static func evaluateExperimentMode(
        tool: RivetToolDefinition,
        arguments: [String: String],
        scope: TaskAuthorizationScope
    ) -> PermissionDecision {
        if arguments["promoteToProject"]?.lowercased() == "true" {
            return .requiresUserApproval(
                reason: "Experiment mode requires an explicit user choice before promoting scratch changes back to the project.",
                expandedAction: "Promote experiment changes to project workspace"
            )
        }

        if tool.sideEffect == .workspaceMutation,
           let projectWritePath = firstProjectPromotionPath(tool: tool, arguments: arguments) {
            return .requiresUserApproval(
                reason: "Experiment mode modifies disposable scratch copies only; writing to '\(projectWritePath)' requires explicit user approval to promote changes.",
                expandedAction: "Promote or write change to '\(projectWritePath)'"
            )
        }

        if let outsidePath = firstPathOutsideScope(arguments: arguments, allowedRoots: scope.allowedRelativeRoots) {
            return .requiresUserApproval(
                reason: "Path '\(outsidePath)' is outside the authorized Experiment scope.",
                expandedAction: "Expand Experiment scope to include '\(outsidePath)'"
            )
        }

        if let budgetDecision = checkResourceBudgetsAndSources(tool: tool, arguments: arguments, scope: scope) {
            return budgetDecision
        }

        if tool.sideEffect == .networkAccess
            || hasNonEmpty(arguments["host"])
            || arguments["requiresNetwork"]?.lowercased() == "true" {
            return evaluateNetworkAndBudgets(tool: tool, arguments: arguments, scope: scope)
        }

        return .allowed
    }
}
