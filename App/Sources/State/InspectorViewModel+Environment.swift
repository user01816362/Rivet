import Foundation
import RivetCore
import RivetEnvironment

extension InspectorViewModel {
    // MARK: - Environment Planner, Storage Budget & Crash-Recoverable Leases

    /// Reconciles interrupted deletion queues, expired `Keep Until` leases, and unknown directories on launch.
    func reconcileEnvironmentsOnLaunch() async {
        guard let coordinator = cleanupCoordinator else { return }
        do {
            _ = try await coordinator.reconcileOnRelaunch()
            _ = try await coordinator.collectExpiredKeepUntil(now: Date())
        } catch {
            lastError = error.localizedDescription
        }
        await refreshLeasesAndStorageNote()
    }

    /// Refreshes durable environment leases and live APFS storage measurements (reported explicitly as estimates).
    func refreshLeasesAndStorageNote() async {
        if let coordinator = cleanupCoordinator {
            let state = await coordinator.registry.snapshot()
            let projectID = boundLayout?.projectID
            let filtered = state.leases.values.filter { lease in
                guard let projectID else { return true }
                return lease.projectID == projectID
            }
            activeLeases = filtered.sorted { $0.updatedAt > $1.updatedAt }
        } else {
            activeLeases = []
        }

        let probeURL = boundLayout?.rootURL ?? RivetStorageDirectories.projectsRootURL
        let measurement = await Task.detached(priority: .utility) {
            APFSStorageHelper.measureDirectory(at: probeURL)
        }.value

        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let logical = formatter.string(fromByteCount: Int64(clamping: measurement.logicalBytes))
        let allocated = formatter.string(fromByteCount: Int64(clamping: measurement.allocatedBytes))
        if let avail = measurement.volumeAvailableBytes {
            let free = formatter.string(fromByteCount: avail)
            storageEstimateNote = "Estimate only (APFS clones share extents): Logical \(logical), Allocated \(allocated), Volume Available \(free)."
        } else {
            storageEstimateNote = "Estimate only (APFS clones share extents): Logical \(logical), Allocated \(allocated)."
        }
    }

    /// Runs `EnvironmentPlanner` for `selectedEnvRequirementKind` and `selectedRetention` against live volume capacity.
    func evaluateEnvironmentPlan(
        packages: [String] = ["python3", "file"],
        requiresNetwork: Bool = false
    ) async {
        let probeURL = boundLayout?.rootURL ?? RivetStorageDirectories.projectsRootURL
        let measurement = await Task.detached(priority: .utility) {
            APFSStorageHelper.measureDirectory(at: probeURL)
        }.value

        let availableBytes: UInt64
        if let rawAvail = measurement.volumeAvailableBytes, rawAvail > 0 {
            availableBytes = UInt64(rawAvail)
        } else {
            availableBytes = 10 * 1_073_741_824
        }

        let requirement: AgentTaskRequirement
        switch selectedEnvRequirementKind {
        case 1:
            requirement = .linuxTooling(packages: packages, requiresNetwork: requiresNetwork)
        case 2:
            requirement = .appleTargetBuild(hasLocalToolchain: false, hasRemoteRunner: false)
        case 3:
            requirement = .firmwareMetadataComparison
        default:
            requirement = .staticMetadataAnalysis
        }

        let context = EnvironmentPlanContext(
            availableDiskBytes: availableBytes,
            networkAllowed: !boundProjectNetworkOptOut,
            remoteRunnerConfiguredAndApproved: false,
            requestedRetentionPolicy: selectedRetention
        )

        latestEnvPlan = environmentPlanner.plan(requirement: requirement, context: context)
        await refreshLeasesAndStorageNote()
    }

    /// Registers a durable host-owned lease in Application Support before creating any task working files.
    func provisionPlannedLease(taskID: String? = nil) async {
        guard let coordinator = cleanupCoordinator, let layout = boundLayout else {
            lastError = "Environment coordinator is unavailable for the current workspace."
            return
        }
        let plan = latestEnvPlan ?? environmentPlanner.plan(requirement: .staticMetadataAnalysis)
        let resolvedTaskID = taskID ?? "env-\(String(UUID().uuidString.lowercased().prefix(8)))"
        let recipe = EnvironmentRecipe(
            projectID: layout.projectID,
            backend: plan.selectedBackend,
            distributionID: plan.pinnedImage?.id,
            imageDigest: plan.pinnedImage?.expectedSHA256
        )

        do {
            let lease = try await coordinator.registerAndProvisionLease(
                taskID: resolvedTaskID,
                projectID: layout.projectID,
                backend: plan.selectedBackend,
                baseImageDigest: plan.pinnedImage?.expectedSHA256,
                retentionPolicy: selectedRetention,
                recipe: recipe
            )
            await refreshLeasesAndStorageNote()
            lastStatusMessage = "Registered durable lease '\(lease.workingDirectoryName)' (\(lease.retentionPolicy.displayName))."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Updates a lease's retention policy (`Auto-delete OS`, `Save Recipe`, `Keep Offline`, `Keep Until`).
    func updateLeaseRetention(leaseID: String, policy: RetentionPolicy) async {
        guard let coordinator = cleanupCoordinator else { return }
        do {
            try await coordinator.updateRetentionPolicy(leaseID: leaseID, to: policy)
            await refreshLeasesAndStorageNote()
            lastStatusMessage = "Updated lease retention to \(policy.displayName)."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Executes the 6-step crash-recoverable cleanup transaction for `leaseID`.
    func cleanupLease(leaseID: String) async {
        guard let coordinator = cleanupCoordinator else { return }
        do {
            let report = try await coordinator.executeCleanup(leaseID: leaseID)
            await refreshLeasesAndStorageNote()
            lastStatusMessage = "Cleanup completed for lease \(report.leaseID.prefix(8)) (\(String(describing: report.outcome)))."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Interactive User Terminal (Isolated From Agent Sessions)

    /// Ensures at least one interactive user terminal session exists for the bound workspace.
    func ensureDefaultTerminalSession() async {
        guard let layout = boundLayout else { return }
        let existing = await terminalManager.userSessions().filter { $0.projectID == layout.projectID }
        if !existing.isEmpty {
            terminalSessions = existing
            if activeTerminalSessionID == nil || !existing.contains(where: { $0.id == activeTerminalSessionID }) {
                activeTerminalSessionID = existing.first?.id
            }
            return
        }
        await createTerminalSession(title: "Shell 1")
    }

    /// Creates a new workspace-scoped interactive user terminal session (`isAgentSession == false`).
    func createTerminalSession(title: String? = nil) async {
        guard let layout = boundLayout else { return }
        let existingForProject = await terminalManager.userSessions().filter { $0.projectID == layout.projectID }
        let resolvedTitle = title ?? "Shell \(existingForProject.count + 1)"
        let backend = latestEnvPlan?.selectedBackend ?? .nativeIOSWorkspace

        do {
            let created = try await terminalManager.createUserSession(
                title: resolvedTitle,
                projectID: layout.projectID,
                workspaceRoot: layout.rootURL,
                activeBackend: backend
            )
            await refreshTerminalSessions()
            activeTerminalSessionID = created.id
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Closes an interactive terminal session cleanly and cancels any running command inside it.
    func closeTerminalSession(id: String) async {
        await terminalManager.closeSession(id: id)
        await refreshTerminalSessions()
        if activeTerminalSessionID == id {
            activeTerminalSessionID = terminalSessions.first?.id
        }
    }

    /// Executes a workspace-scoped command in the active interactive user terminal session.
    func executeTerminalCommand(_ overrideCommand: String? = nil) async {
        await ensureDefaultTerminalSession()
        guard let sessionID = activeTerminalSessionID else { return }
        let command = (overrideCommand ?? terminalInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        if overrideCommand == nil {
            terminalInput = ""
        }

        do {
            _ = try await terminalManager.execute(
                command: command,
                inSession: sessionID,
                asAgent: false
            )
            await refreshTerminalSessions()
            if !terminalSearchQuery.isEmpty {
                await searchActiveTerminalScrollback()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            await refreshTerminalSessions()
        }
    }

    /// Cooperatively interrupts any running command in the active interactive user terminal session.
    func interruptActiveTerminalCommand() async {
        guard let sessionID = activeTerminalSessionID else { return }
        let didInterrupt = await terminalManager.interrupt(sessionID: sessionID)
        if didInterrupt {
            lastStatusMessage = "Sent interrupt to active terminal command."
        }
        await refreshTerminalSessions()
    }

    /// Searches the active terminal session's bounded scrollback buffer.
    func searchActiveTerminalScrollback() async {
        guard let sessionID = activeTerminalSessionID else {
            terminalSearchMatches = []
            return
        }
        let query = terminalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            terminalSearchMatches = []
            return
        }
        terminalSearchMatches = await terminalManager.searchScrollback(
            sessionID: sessionID,
            query: query,
            caseSensitive: false
        )
    }

    /// Refreshes the list of interactive user sessions scoped to the active project.
    func refreshTerminalSessions() async {
        let projectID = boundLayout?.projectID
        let allUser = await terminalManager.userSessions()
        if let projectID {
            terminalSessions = allUser.filter { $0.projectID == projectID }
        } else {
            terminalSessions = allUser
        }
    }
}
