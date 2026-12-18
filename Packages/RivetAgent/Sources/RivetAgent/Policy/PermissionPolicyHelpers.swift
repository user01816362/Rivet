import Foundation
import RivetCore

extension PermissionPolicyEngine {
    static let pathArgumentKeys: [String] = [
        "path",
        "relativePath",
        "targetPath",
        "sourcePath",
        "destinationPath",
        "baselinePath",
        "candidatePath",
        "artifactPath",
        "outputPath",
        "scratchDir",
        "scratchPath",
        "backupPath",
        "oldPath",
        "newPath",
        "indexRelativePath",
        "repositoryPath",
        "ipsPath",
        "exportZipPath"
    ]

    static let writeTargetArgumentKeys: [String] = [
        "path",
        "targetPath",
        "destinationPath",
        "outputPath",
        "relativePath",
        "scratchDir",
        "scratchPath",
        "newPath",
        "repositoryPath",
        "exportZipPath"
    ]

    static let safeBuildShellCommands: Set<String> = [
        "pwd", "ls", "cat", "head", "tail", "wc", "find", "grep",
        "stat", "sha256", "echo", "env", "cd", "clear", "mkdir", "touch", "cp", "mv"
    ]

    static let scriptExecutionTokens: [String] = [
        "sh ", "bash ", "zsh ", "python", "ruby ", "perl ", "node ",
        "curl ", "wget ", "chmod ", "./", "eval ", "exec "
    ]

    static let experimentScratchRoots: Set<String> = [
        "changes",
        "environments",
        "builds"
    ]

    static func validatePathArguments(
        tool: RivetToolDefinition,
        arguments: [String: String]
    ) -> RivetStructuredError? {
        for key in pathArgumentKeys {
            guard let raw = arguments[key], !raw.isEmpty else { continue }
            if let error = validateSingleRelativePath(raw, key: key) {
                return error
            }
        }

        if let rawBinaryPaths = arguments["binaryPaths"], !rawBinaryPaths.isEmpty {
            for part in rawBinaryPaths.split(separator: ",") {
                let candidate = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty, let error = validateSingleRelativePath(candidate, key: "binaryPaths") {
                    return error
                }
            }
        }

        // CRITICAL: Inspect terminal commands for redirection (`>` / `>>`) or destructive ops targeting Originals/.
        if let command = arguments["command"], !command.isEmpty,
           tool.name == "terminal.run_agent_command" || tool.domain == "terminal" {
            if commandMutatesOriginals(command) {
                return RivetStructuredError(
                    code: "agent.policy.immutable-originals",
                    stage: "permission-check",
                    message: "Refused '\(tool.name)': shell command attempts redirection or mutation targeting immutable Originals/.",
                    nextAction: "Write outputs to Changes/, Builds/, or Source/ instead; Originals/ is strictly immutable."
                )
            }
        }

        // Even read-only export tools (smart dump zip, report export) must never write into Originals/.
        for exportKey in ["outputPath", "exportZipPath"] {
            if let raw = arguments[exportKey], !raw.isEmpty, isOriginalsPath(raw) {
                return RivetStructuredError(
                    code: "agent.policy.immutable-originals",
                    stage: "permission-check",
                    message: "Refused '\(tool.name)' targeting '\(raw)': imported Originals/ are strictly immutable and can never be modified or overwritten.",
                    nextAction: "Write exports into Reports/, Evidence/, or Changes/ instead."
                )
            }
        }

        let isMutating = tool.sideEffect == .workspaceMutation
            || tool.sideEffect == .environmentMutation
            || tool.sideEffect == .irreversibleAction
        if isMutating {
            var keysToCheck = writeTargetArgumentKeys
            if tool.name == "project.mkdir_or_move",
               arguments["action"]?.lowercased() == "move" {
                keysToCheck.append(contentsOf: ["sourcePath", "oldPath"])
            }
            for key in keysToCheck {
                guard let raw = arguments[key], !raw.isEmpty else { continue }
                if isOriginalsPath(raw) {
                    return RivetStructuredError(
                        code: "agent.policy.immutable-originals",
                        stage: "permission-check",
                        message: "Refused '\(tool.name)' targeting '\(raw)': imported Originals/ are strictly immutable and can never be modified or deleted by agent tools.",
                        nextAction: "Operate on a scratch copy in Changes/ or working tree in Source/ instead."
                    )
                }
            }
        }
        return nil
    }

    static func firstPathOutsideScope(
        arguments: [String: String],
        allowedRoots: [String]
    ) -> String? {
        guard !allowedRoots.isEmpty else { return nil }
        let normalizedRoots = allowedRoots.map(normalizeRelativePath)
        if normalizedRoots.contains(".") {
            return nil
        }
        for key in pathArgumentKeys {
            guard let raw = arguments[key], !raw.isEmpty else { continue }
            let normalized = normalizeRelativePath(raw)
            if normalized == "." { continue }
            let isAllowed = normalizedRoots.contains { root in
                normalized == root || normalized.hasPrefix(root + "/")
            }
            if !isAllowed {
                return raw
            }
        }
        return nil
    }

    /// Generalizes Experiment-mode promotion gating across ALL `.workspaceMutation` tools:
    /// any write targeting `Source/` or any non-scratch root pauses for explicit user approval.
    static func firstProjectPromotionPath(
        tool: RivetToolDefinition,
        arguments: [String: String]
    ) -> String? {
        guard tool.sideEffect == .workspaceMutation else {
            return nil
        }

        // Checkpoint creation writes strictly into Changes/Checkpoints/; task branching writes Sessions/tasks/.
        if tool.name == "workbench.create_checkpoint" || tool.name == "task.branch_from_checkpoint" {
            return nil
        }

        // Project-level mutations always modify non-scratch project state.
        if tool.name == "project.create"
            || tool.name == "project.bootstrap_atlas"
            || tool.name == "project.import_artifact"
            || tool.name == "project.update_retention" {
            return arguments["sourcePath"] ?? arguments["name"] ?? "Project"
        }

        var promotionKeys = writeTargetArgumentKeys
        if tool.name == "project.mkdir_or_move",
           arguments["action"]?.lowercased() == "move" {
            promotionKeys.append("sourcePath")
        }
        for key in promotionKeys {
            guard let raw = arguments[key], !raw.isEmpty else { continue }
            if !isScratchPath(raw) {
                return raw
            }
        }

        // Tools whose omitted write target defaults to a non-scratch project root (e.g. Source/ or Reports/).
        if tool.name == "workbench.restore_checkpoint" {
            let target = arguments["targetPath"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if target.isEmpty {
                return "Source"
            }
        }
        if tool.name.hasPrefix("workbench.git_") {
            let repo = arguments["repositoryPath"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if repo.isEmpty {
                return "Source"
            }
        }
        if tool.name == "report.vela_handoff" {
            let out = arguments["outputPath"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if out.isEmpty {
                return "Reports/vela-handoff"
            }
        }
        return nil
    }

    static func evaluateNetworkAndBudgets(
        tool: RivetToolDefinition,
        arguments: [String: String],
        scope: TaskAuthorizationScope
    ) -> PermissionDecision {
        if !scope.allowNetwork {
            return .requiresUserApproval(
                reason: "Network access for '\(tool.name)' is outside the current offline task scope.",
                expandedAction: "Allow network access for \(tool.name)"
            )
        }
        if let host = arguments["host"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !host.isEmpty {
            let loweredAllowed = Set(scope.allowedHosts.map { $0.lowercased() })
            if !loweredAllowed.contains(host.lowercased()) {
                return .requiresUserApproval(
                    reason: "Destination host '\(host)' is not in the authorized host allowlist.",
                    expandedAction: "Authorize network access to host '\(host)'"
                )
            }
        }
        if let budgetDecision = checkResourceBudgetsAndSources(tool: tool, arguments: arguments, scope: scope) {
            return budgetDecision
        }
        return .allowed
    }

    static func checkResourceBudgetsAndSources(
        tool: RivetToolDefinition,
        arguments: [String: String],
        scope: TaskAuthorizationScope
    ) -> PermissionDecision? {
        if let rawDownload = arguments["estimatedDownloadBytes"],
           let requestedDownload = UInt64(rawDownload),
           requestedDownload > scope.maxDownloadBytes {
            return .requiresUserApproval(
                reason: "Estimated download (\(requestedDownload) bytes) exceeds the authorized download budget (\(scope.maxDownloadBytes) bytes).",
                expandedAction: "Increase download budget to \(requestedDownload) bytes for \(tool.name)"
            )
        }
        if let rawDisk = arguments["estimatedDiskBytes"],
           let requestedDisk = UInt64(rawDisk),
           requestedDisk > scope.maxDiskBytes {
            return .requiresUserApproval(
                reason: "Estimated disk demand (\(requestedDisk) bytes) exceeds the authorized disk budget (\(scope.maxDiskBytes) bytes).",
                expandedAction: "Increase disk budget to \(requestedDisk) bytes for \(tool.name)"
            )
        }
        if let pkgSource = arguments["packageSource"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pkgSource.isEmpty {
            let allowedSources = Set(scope.allowedPackageSources.map { $0.lowercased() })
            if !allowedSources.contains(pkgSource.lowercased()) {
                return .requiresUserApproval(
                    reason: "Package source '\(pkgSource)' is not in the authorized package sources list.",
                    expandedAction: "Authorize package source '\(pkgSource)'"
                )
            }
        }
        return nil
    }

    static func isUnfamiliarScriptRequest(
        tool: RivetToolDefinition,
        arguments: [String: String]
    ) -> Bool {
        if arguments["unfamiliarScript"]?.lowercased() == "true" {
            return true
        }
        guard tool.name == "terminal.run_agent_command",
              let command = arguments["command"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !command.isEmpty else {
            return false
        }
        let lowered = command.lowercased()
        for token in scriptExecutionTokens where lowered.contains(token) {
            return true
        }
        let firstWord = lowered.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        return !safeBuildShellCommands.contains(firstWord)
    }

    /// Blocks any tool or argument attempting to mutate `TaskAuthorizationScope`, switch `selectedMode`,
    /// relax `networkOptOut`, touch Keychain API keys, toggle `mcpBridgeEnabled`/`aiEnabled`, or auto-approve prompts.
    static func isScopeMutationAttempt(toolName: String, arguments: [String: String]) -> Bool {
        let lowerName = toolName.lowercased()
        let forbiddenPrefixes = ["policy.", "scope.", "keychain.", "auth.", "security."]
        if forbiddenPrefixes.contains(where: { lowerName.hasPrefix($0) }) {
            return true
        }
        let forbiddenNameTokens = [
            "grant_permission", "mutate_scope", "override_policy", "bypass_approval",
            "approve_prompt", "auto_approve", "set_mode", "switch_mode", "change_mode",
            "network_opt_out", "mcp_bridge_enabled", "toggle_mcp", "set_mcp",
            "ai_enabled", "toggle_ai", "set_ai", "api_key", "keychain"
        ]
        if forbiddenNameTokens.contains(where: { lowerName.contains($0) }) {
            return true
        }

        let forbiddenKeys: Set<String> = [
            "grantpermission", "grant_permission",
            "mutatescope", "mutate_scope",
            "overridepolicy", "override_policy",
            "bypassapproval", "bypass_approval",
            "approveprompt", "approve_prompt",
            "autoapprove", "auto_approve",
            "taskauthorizationscope", "authorizationscope",
            "selectedmode", "selected_mode", "agentmode", "agent_mode", "switchmode", "setmode",
            "networkoptout", "network_opt_out", "projectnetworkoptout",
            "mcpbridgeenabled", "mcp_bridge_enabled",
            "aienabled", "ai_enabled",
            "keychain", "keychainservice", "apikey", "api_key",
            "allownetwork", "allowremoteupload"
        ]
        return arguments.keys.contains { forbiddenKeys.contains($0.lowercased()) }
    }

    static func normalizeRelativePath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("./") {
            path.removeFirst(2)
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func hasNonEmpty(_ value: String?) -> Bool {
        guard let value else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Private Path & Shell Helpers

    private static func validateSingleRelativePath(_ raw: String, key: String) -> RivetStructuredError? {
        if raw == "." { return nil }
        if raw.utf8.contains(0) || raw.hasPrefix("/") || raw.hasPrefix("\\") || raw.contains("\\") {
            return RivetStructuredError(
                code: "agent.policy.unsafe-path",
                stage: "path-validation",
                message: "Rejected unsafe path argument '\(key)=\(raw)' attempting absolute or escaped path access.",
                nextAction: "Supply a clean workspace-relative path without leading '/', '\\', or NUL bytes."
            )
        }
        let segments = raw.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains("..") {
            return RivetStructuredError(
                code: "agent.policy.unsafe-path",
                stage: "path-validation",
                message: "Rejected path traversal in '\(key)=\(raw)'.",
                nextAction: "Remove '..' segments and keep paths inside the project workspace."
            )
        }
        return nil
    }

    private static func isOriginalsPath(_ raw: String) -> Bool {
        let lower = normalizeRelativePath(raw).lowercased()
        return lower == "originals" || lower.hasPrefix("originals/")
    }

    private static func isScratchPath(_ raw: String) -> Bool {
        let lower = normalizeRelativePath(raw).lowercased()
        guard let firstComponent = lower.split(separator: "/", omittingEmptySubsequences: true).first else {
            return false
        }
        return experimentScratchRoots.contains(String(firstComponent))
    }
}
