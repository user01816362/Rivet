import Foundation
import RivetCore
import RivetEnvironment
import RivetWorkbench

extension DeterministicToolExecutor {
    // MARK: - Build Preflight, Environment Planner & Agent Terminal

    func handleBuildPreflight(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let targetKind = BuildTargetKind(rawValue: arguments["targetKind"] ?? "") ?? .framework
        let config = BuildConfigurationMode(rawValue: arguments["configuration"] ?? "") ?? .debug
        let location = BuildExecutionLocation(rawValue: arguments["executionLocation"] ?? "") ?? .localNative
        let spec = BuildConfigurationSpec(
            targetKind: targetKind,
            languages: ["Swift"],
            sdkName: arguments["sdkName"] ?? "iPhoneOS27.0",
            architecture: arguments["architecture"] ?? "arm64",
            targetTriple: arguments["targetTriple"] ?? "arm64-apple-ios27.0",
            minimumOS: arguments["minimumOS"] ?? "27.0",
            configuration: config,
            signingState: "Unsigned (explicit Vela handoff or user signing)",
            executionLocation: location,
            dependencyLockSummary: []
        )

        let result = BuildPipelineEngine.preflightPlan(
            for: spec,
            installedSDKs: context.installedSDKs,
            hasLocalCompilerToolchain: context.hasLocalCompilerToolchain
        )
        let compileStage = result.stages.first(where: { $0.stage == .compile })
        return ToolHandlerOutput(
            summary: "Build preflight for \(spec.targetKind.rawValue) (\(spec.targetTriple)): compile=\(compileStage?.status.rawValue ?? "unknown"), isRemote=\(result.isRemote).",
            structuredJSON: try Self.encodeJSON(result),
            evidenceCoordinates: []
        )
    }

    func handleEnvironmentPlan(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let reqName = arguments["requirement"] ?? "staticMetadataAnalysis"
        let packages = (arguments["packages"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let requiresNet = arguments["requiresNetwork"]?.lowercased() == "true"
        let availableDisk = UInt64(arguments["availableDiskBytes"] ?? "") ?? (10 * 1_073_741_824)

        let requirement: AgentTaskRequirement
        switch reqName {
        case "linuxTooling":
            requirement = .linuxTooling(packages: packages, requiresNetwork: requiresNet)
        case "appleTargetBuild":
            requirement = .appleTargetBuild(
                hasLocalToolchain: context.hasLocalCompilerToolchain,
                hasRemoteRunner: false
            )
        case "firmwareMetadataComparison":
            requirement = .firmwareMetadataComparison
        default:
            requirement = .staticMetadataAnalysis
        }

        let planContext = EnvironmentPlanContext(
            availableDiskBytes: availableDisk,
            networkAllowed: context.scope.allowNetwork && !context.projectNetworkOptOut
        )
        let decision = EnvironmentPlanner().plan(requirement: requirement, context: planContext)
        return ToolHandlerOutput(
            summary: "Planned backend '\(decision.selectedBackend.displayName)' (\(decision.blockers.count) blocker(s)): \(decision.oneSentenceRationale)",
            structuredJSON: try Self.encodeJSON(decision),
            evidenceCoordinates: []
        )
    }

    func handleRunAgentCommand(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct TerminalPayload: Encodable {
            let sessionID: String
            let commandResult: TerminalCommandResult
            let stdoutTaint: TaintInspectionResult
            let stderrTaint: TaintInspectionResult
        }

        let command = arguments["command"] ?? ""
        let requestedSessionID = arguments["sessionID"]?.isEmpty == false
            ? (arguments["sessionID"] ?? "agent-\(context.taskID)")
            : "agent-\(context.taskID)"

        if await context.terminalManager.session(id: requestedSessionID) == nil {
            _ = try await context.terminalManager.createAgentSession(
                id: requestedSessionID,
                title: "Agent Task \(context.taskID.prefix(8))",
                projectID: context.workspace.projectID,
                workspaceRoot: context.workspace.rootURL,
                activeBackend: context.activeBackend
            )
        }

        let result = try await context.terminalManager.execute(
            command: command,
            inSession: requestedSessionID,
            asAgent: true
        )
        let stdoutTaint = UntrustedInputTaintGuard.inspect(result.stdout)
        let stderrTaint = UntrustedInputTaintGuard.inspect(result.stderr)

        let payload = TerminalPayload(
            sessionID: requestedSessionID,
            commandResult: result,
            stdoutTaint: stdoutTaint,
            stderrTaint: stderrTaint
        )
        return ToolHandlerOutput(
            summary: "Executed agent command (exit \(result.exitCode)) in isolated session '\(requestedSessionID)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }
}
