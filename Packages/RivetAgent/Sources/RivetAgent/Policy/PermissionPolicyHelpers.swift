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
        "indexRelativePath"
    ]

    static let writeTargetArgumentKeys: [String] = [
        "targetPath",
        "destinationPath",
        "outputPath",
        "relativePath",
        "scratchDir",
        "scratchPath"
    ]

    static let safeBuildShellCommands: Set<String> = [
        "pwd", "ls", "cat", "head", "tail", "wc", "find", "grep",
        "stat", "sha256", "echo", "env", "cd", "clear", "mkdir", "touch", "cp", "mv"
    ]

    static let scriptExecutionTokens: [String] = [
        "sh ", "bash ", "zsh ", "python", "ruby ", "perl ", "node ",
        "curl ", "wget ", "chmod ", "./", "eval ", "exec "
    ]

    static func validatePathArguments(
        tool: RivetToolDefinition,
        arguments: [String: String]
    ) -> RivetStructuredError? {
        for key in pathArgumentKeys {
            guard let raw = arguments[key], !raw.isEmpty else { continue }
            if raw == "." { continue }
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
        }

        let isMutating = tool.sideEffect == .workspaceMutation
            || tool.sideEffect == .environmentMutation
            || tool.sideEffect == .irreversibleAction
        if isMutating {
            for key in writeTargetArgumentKeys {
                guard let raw = arguments[key], !raw.isEmpty else { continue }
                let normalized = normalizeRelativePath(raw)
                if normalized == "Originals" || normalized.hasPrefix("Originals/") {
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

    static func firstProjectPromotionPath(
        tool: RivetToolDefinition,
        arguments: [String: String]
    ) -> String? {
        guard tool.name == "workbench.apply_source_edit" || tool.name == "workbench.restore_checkpoint" else {
            return nil
        }
        for key in writeTargetArgumentKeys {
            guard let raw = arguments[key], !raw.isEmpty else { continue }
            let normalized = normalizeRelativePath(raw)
            if normalized == "Source" || normalized.hasPrefix("Source/") {
                return raw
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

    static func isScopeMutationAttempt(toolName: String, arguments: [String: String]) -> Bool {
        let lowerName = toolName.lowercased()
        if lowerName.hasPrefix("policy.") || lowerName.contains("grant_permission") || lowerName.contains("mutate_scope") {
            return true
        }
        let forbiddenKeys = ["grantPermission", "mutateScope", "overridePolicy", "bypassApproval"]
        return forbiddenKeys.contains { arguments[$0] != nil }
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
}
