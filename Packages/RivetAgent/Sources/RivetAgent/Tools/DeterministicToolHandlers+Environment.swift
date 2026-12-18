import Foundation
import RivetCore
import RivetEnvironment

extension DeterministicToolExecutor {
    // MARK: - Environment & Terminal Router

    func dispatchEnvironmentAndTerminal(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "environment.plan":
            return try handleEnvironmentPlan(arguments: arguments, context: context)
        case "environment.inspect":
            return try await handleEnvironmentInspect(context: context)
        case "environment.verify_image":
            return try handleEnvironmentVerifyImage(arguments: arguments, context: context)
        case "environment.provision_lease":
            return try await handleEnvironmentProvisionLease(arguments: arguments, context: context)
        case "environment.update_lease_retention":
            return try await handleEnvironmentUpdateLeaseRetention(arguments: arguments, context: context)
        case "environment.cleanup_lease":
            return try await handleEnvironmentCleanupLease(arguments: arguments, context: context)
        case "environment.reconcile":
            return try await handleEnvironmentReconcile(context: context)
        case "terminal.run_agent_command":
            return try await handleRunAgentCommand(arguments: arguments, context: context)
        case "terminal.list_agent_sessions":
            return try await handleTerminalListAgentSessions(context: context)
        case "terminal.read_agent_scrollback":
            return try await handleTerminalReadAgentScrollback(arguments: arguments, context: context)
        case "terminal.interrupt_agent_session":
            return try await handleTerminalInterruptAgentSession(arguments: arguments, context: context)
        case "terminal.close_agent_session":
            return try await handleTerminalCloseAgentSession(arguments: arguments, context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    // MARK: - Environment & Storage Handlers

    func handleEnvironmentInspect(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        struct InspectPayload: Encodable {
            let snapshot: EnvironmentLeasesSnapshot
            let curatedImages: [VerifiedLinuxImage]
            let toolingPresets: [LinuxToolingRecipePreset]
        }

        let snapshot = await resolveEnvironmentSnapshot(context: context)
        let payload = InspectPayload(
            snapshot: snapshot,
            curatedImages: LinuxImageCatalog.curatedImages,
            toolingPresets: LinuxImageCatalog.curatedToolingPresets
        )
        return ToolHandlerOutput(
            summary: "Environment inspect: backend=\(snapshot.activeBackend.rawValue), \(snapshot.leases.count) lease(s), \(snapshot.savedRecipes.count) recipe(s), \(snapshot.quarantinedDirectories.count) quarantined.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func resolveEnvironmentSnapshot(context: ToolExecutionContext) async -> EnvironmentLeasesSnapshot {
        if let bridge = context.appBridge {
            return await bridge.environmentLeasesSnapshot()
        }
        if let coordinator = context.cleanupCoordinator {
            let state = await coordinator.registry.snapshot()
            let workingRoot = await coordinator.layout.workingRoot
            let measurement = APFSStorageHelper.measureDirectory(at: workingRoot)
            let note = "Working logical=\(measurement.logicalBytes) B, allocated=\(measurement.allocatedBytes) B"
            return EnvironmentLeasesSnapshot(
                activeBackend: context.activeBackend,
                defaultRetentionPolicy: .autoDeleteOS,
                latestPlan: nil,
                leases: state.leases.values.sorted { $0.createdAt > $1.createdAt },
                savedRecipes: state.savedRecipes.values.sorted { $0.createdAt > $1.createdAt },
                quarantinedDirectories: state.quarantinedDirectories.sorted(),
                storageEstimateNote: note,
                curatedImageCount: LinuxImageCatalog.curatedImages.count
            )
        }
        return EnvironmentLeasesSnapshot(activeBackend: context.activeBackend)
    }

    func handleEnvironmentVerifyImage(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct VerifyPayload: Encodable {
            let relativePath: String
            let isVerified: Bool
            let sha256: String?
            let byteCount: UInt64?
            let blockerReason: String?
        }

        let rel = arguments["relativePath"] ?? ""
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)

        let result: ImageVerificationResult
        if let imageID = arguments["imageID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !imageID.isEmpty {
            let catalog = LinuxImageCatalog()
            guard let image = catalog.image(withID: imageID) else {
                result = .blocked(reason: "Image ID '\(imageID)' was not found in the curated ARM64 Linux catalog.")
                let payload = VerifyPayload(relativePath: rel, isVerified: false, sha256: nil, byteCount: nil, blockerReason: "Image ID '\(imageID)' not found.")
                return ToolHandlerOutput(summary: "Image verification blocked: unknown catalog ID '\(imageID)'.", structuredJSON: try Self.encodeJSON(payload), evidenceCoordinates: [])
            }
            result = LinuxImageCatalog.verifyImageDigest(at: fileURL, expected: image)
        } else {
            let expected = arguments["expectedSHA256"] ?? ""
            result = LinuxImageCatalog.verifyImageDigest(at: fileURL, expected: expected)
        }

        switch result {
        case .verified(let sha, let bytes):
            let payload = VerifyPayload(relativePath: rel, isVerified: true, sha256: sha, byteCount: bytes, blockerReason: nil)
            return ToolHandlerOutput(
                summary: "Verified Linux image '\(rel)' (\(bytes) bytes, SHA-256 \(sha.prefix(12))).",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )
        case .blocked(let reason):
            let payload = VerifyPayload(relativePath: rel, isVerified: false, sha256: nil, byteCount: nil, blockerReason: reason)
            return ToolHandlerOutput(
                summary: "Linux image verification blocked for '\(rel)': \(reason)",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )
        }
    }

    func handleEnvironmentProvisionLease(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let coordinator = try resolveCleanupCoordinator(context: context)
        let backend = ExecutionBackend(rawValue: arguments["backend"] ?? "") ?? .nativeIOSWorkspace
        let retention = try parseRetentionPolicy(
            raw: arguments["retentionPolicy"],
            keepUntilISO: arguments["keepUntilISO8601"],
            toolName: "environment.provision_lease"
        )
        let outputs = (arguments["expectedOutputs"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let rawDigest = arguments["baseImageDigest"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = (rawDigest?.isEmpty == false) ? rawDigest : nil

        let lease = try await coordinator.registerAndProvisionLease(
            taskID: context.taskID,
            projectID: context.workspace.projectID,
            backend: backend,
            baseImageDigest: digest,
            retentionPolicy: retention,
            expectedOutputPaths: outputs
        )
        return ToolHandlerOutput(
            summary: "Provisioned environment lease '\(lease.id.prefix(8))' (\(lease.backend.rawValue), state=\(lease.state.rawValue)).",
            structuredJSON: try Self.encodeJSON(lease),
            evidenceCoordinates: []
        )
    }

    func handleEnvironmentUpdateLeaseRetention(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct UpdatePayload: Encodable {
            let leaseID: String
            let retentionPolicy: RetentionPolicy
        }
        let coordinator = try resolveCleanupCoordinator(context: context)
        let leaseID = arguments["leaseID"] ?? ""
        let policy = try parseRetentionPolicy(
            raw: arguments["retentionPolicy"],
            keepUntilISO: arguments["keepUntilISO8601"],
            toolName: "environment.update_lease_retention"
        )
        try await coordinator.updateRetentionPolicy(leaseID: leaseID, to: policy)
        let payload = UpdatePayload(leaseID: leaseID, retentionPolicy: policy)
        return ToolHandlerOutput(
            summary: "Updated retention policy for lease '\(leaseID.prefix(8))' to \(policy.displayName).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleEnvironmentCleanupLease(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let coordinator = try resolveCleanupCoordinator(context: context)
        let leaseID = arguments["leaseID"] ?? ""
        let shutdownVerified = (arguments["shutdownVerified"]?.lowercased() ?? "true") != "false"
        let options = CleanupExecutionOptions(shutdownVerified: shutdownVerified)
        let report = try await coordinator.executeCleanup(leaseID: leaseID, options: options)
        return ToolHandlerOutput(
            summary: "Executed cleanup transaction for lease '\(leaseID.prefix(8))' (saved \(report.savedArtifacts.count) artifact(s)).",
            structuredJSON: try Self.encodeJSON(report),
            evidenceCoordinates: []
        )
    }

    func handleEnvironmentReconcile(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        let coordinator = try resolveCleanupCoordinator(context: context)
        let report = try await coordinator.reconcileOnRelaunch()
        return ToolHandlerOutput(
            summary: "Reconciled environments: replayed=\(report.replayedQueueLeaseIDs.count), resumed=\(report.resumedCleanupReports.count), quarantined=\(report.quarantinedDirectories.count).",
            structuredJSON: try Self.encodeJSON(report),
            evidenceCoordinates: []
        )
    }

    // MARK: - Isolated Agent Terminal Handlers

    func handleTerminalListAgentSessions(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        struct SessionSummary: Encodable {
            let id: String
            let title: String
            let projectID: String
            let activeBackend: String
            let currentWorkingDirectory: String
            let isRunningCommand: Bool
            let lineCount: Int
        }
        struct ListPayload: Encodable {
            let sessions: [SessionSummary]
        }

        let agentSessions = await context.terminalManager.agentSessions()
        let summaries = agentSessions.map { s in
            SessionSummary(
                id: s.id,
                title: s.title,
                projectID: s.projectID,
                activeBackend: s.activeBackend.rawValue,
                currentWorkingDirectory: s.currentWorkingDirectory,
                isRunningCommand: s.isRunningCommand,
                lineCount: s.lines.count
            )
        }
        let payload = ListPayload(sessions: summaries)
        return ToolHandlerOutput(
            summary: "Listed \(summaries.count) isolated agent terminal session(s).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleTerminalReadAgentScrollback(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct ScrollbackPayload: Encodable {
            let sessionID: String
            let lineCount: Int
            let content: String
            let taintInspection: TaintInspectionResult
        }

        let sessionID = arguments["sessionID"] ?? ""
        let session = try await requireIsolatedAgentSession(id: sessionID, manager: context.terminalManager)
        let tailLines = min(500, max(1, Int(arguments["tailLines"] ?? "") ?? 100))

        let rawText: String
        let lineCount: Int
        if let query = arguments["query"]?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            let hits = await context.terminalManager.searchScrollback(sessionID: sessionID, query: query)
            let clipped = Array(hits.suffix(tailLines))
            lineCount = clipped.count
            rawText = clipped.map { "[\($0.lineIndex)] \($0.text)" }.joined(separator: "\n")
        } else {
            let clipped = Array(session.lines.suffix(tailLines))
            lineCount = clipped.count
            rawText = clipped.map { "[\($0.stream.rawValue)] \($0.text)" }.joined(separator: "\n")
        }

        let envelope = UntrustedInputTaintGuard.wrap(
            rawText,
            sourceKind: .terminalOutput,
            sourceLabel: "terminal-\(sessionID)"
        )
        let payload = ScrollbackPayload(
            sessionID: sessionID,
            lineCount: lineCount,
            content: envelope.sanitizedContent,
            taintInspection: envelope.inspection
        )
        return ToolHandlerOutput(
            summary: "Read \(lineCount) scrollback line(s) from isolated agent session '\(sessionID)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleTerminalInterruptAgentSession(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct InterruptPayload: Encodable {
            let sessionID: String
            let interrupted: Bool
        }
        let sessionID = arguments["sessionID"] ?? ""
        _ = try await requireIsolatedAgentSession(id: sessionID, manager: context.terminalManager)
        let interrupted = await context.terminalManager.interrupt(sessionID: sessionID)
        let payload = InterruptPayload(sessionID: sessionID, interrupted: interrupted)
        return ToolHandlerOutput(
            summary: interrupted ? "Interrupted active command in agent session '\(sessionID)'." : "Agent session '\(sessionID)' had no active command.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleTerminalCloseAgentSession(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct ClosePayload: Encodable {
            let sessionID: String
            let closed: Bool
        }
        let sessionID = arguments["sessionID"] ?? ""
        _ = try await requireIsolatedAgentSession(id: sessionID, manager: context.terminalManager)
        await context.terminalManager.closeSession(id: sessionID)
        let payload = ClosePayload(sessionID: sessionID, closed: true)
        return ToolHandlerOutput(
            summary: "Closed isolated agent session '\(sessionID)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    // MARK: - Private Helpers

    private func requireIsolatedAgentSession(
        id: String,
        manager: TerminalSessionManager
    ) async throws -> TerminalSession {
        guard let session = await manager.session(id: id) else {
            throw RivetEnvironmentError.terminalSessionNotFound(sessionID: id)
        }
        guard session.isAgentSession else {
            throw RivetEnvironmentError.sessionIsolationViolation(
                sessionID: id,
                requestedAgentRole: true,
                sessionIsAgent: false
            )
        }
        return session
    }

    private func resolveCleanupCoordinator(
        context: ToolExecutionContext
    ) throws -> CleanupTransactionCoordinator {
        if let coordinator = context.cleanupCoordinator {
            return coordinator
        }
        let layout = EnvironmentStorageLayout.under(containerRoot: context.workspace.url(for: .environments))
        return try CleanupTransactionCoordinator(layout: layout)
    }

    private func parseRetentionPolicy(
        raw: String?,
        keepUntilISO: String?,
        toolName: String
    ) throws -> RetentionPolicy {
        switch raw ?? "autoDeleteOS" {
        case "autoDeleteOS":
            return .autoDeleteOS
        case "saveRecipe":
            return .saveRecipe
        case "keepOffline":
            return .keepOffline
        case "keepUntil":
            let formatter = ISO8601DateFormatter()
            if let iso = keepUntilISO, let date = formatter.date(from: iso) {
                return .keepUntil(date)
            }
            return .keepUntil(Date().addingTimeInterval(7 * 86_400))
        default:
            throw RivetAgentError.invalidToolArguments(
                toolName: toolName,
                reason: "Unsupported retention policy '\(raw ?? "")'."
            )
        }
    }
}
