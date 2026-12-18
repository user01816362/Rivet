import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import RivetEnvironment
import RivetWorkbench

/// Errors thrown by `LiveRivetAppControlBridge` when an action argument is invalid or host state is unavailable.
enum LiveAppBridgeError: Error, LocalizedError, Sendable {
    case appUnavailable
    case invalidArgument(parameter: String, value: String)
    case projectNotFound(String)
    case noActiveProject

    var errorDescription: String? {
        switch self {
        case .appUnavailable:
            return "Rivet host UI state is no longer attached."
        case .invalidArgument(let parameter, let value):
            return "Unsupported value '\(value)' for parameter '\(parameter)'."
        case .projectNotFound(let id):
            return "No Rivet project matching '\(id)' was found."
        case .noActiveProject:
            return "No active Rivet project is selected."
        }
    }
}

extension LiveRivetAppControlBridge {
    // MARK: - UI Navigation & Appearance

    func selectSegment(_ segment: String) async throws -> AppActionReceipt {
        let normalized = segment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let target = WorkspaceSegment(rawValue: normalized) else {
            throw LiveAppBridgeError.invalidArgument(parameter: "segment", value: segment)
        }
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            appState.selectedSegment = target
        }
        return AppActionReceipt(
            summary: "Selected workspace segment '\(target.title)'.",
            detail: ["segment": target.rawValue]
        )
    }

    func openInspector(kind: String, target: String?) async throws -> AppActionReceipt {
        let normalized = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            let trimmedTarget = target?.trimmingCharacters(in: .whitespacesAndNewlines)

            if normalized == "none" || normalized == "clear" || normalized == "close" {
                appState.inspectorViewModel.selection = nil
                return AppActionReceipt(summary: "Cleared active inspector selection.")
            }

            let selection: InspectorSelection
            switch normalized {
            case "comparison", "compare":
                let compID = nonEmpty(trimmedTarget)
                    ?? appState.workspaceStore.latestComparison?.candidateDigest
                    ?? appState.workspaceStore.activeProject?.activeCandidateDigest
                    ?? "latest"
                selection = .comparison(comparisonID: compID)

            case "macho", "mach_o", "mach-o":
                guard let digest = nonEmpty(trimmedTarget)
                    ?? appState.workspaceStore.activeProject?.activeCandidateDigest
                    ?? appState.workspaceStore.activeProject?.activeBaselineDigest
                    ?? appState.workspaceStore.originals.first?.digest else {
                    throw LiveAppBridgeError.invalidArgument(parameter: "target", value: "missing artifact digest")
                }
                selection = .machO(artifactDigest: digest)

            case "hexpatch", "hex_patch", "hex-patch", "hex":
                let relPath = nonEmpty(trimmedTarget)
                    ?? nonEmpty(appState.inspectorViewModel.hexRelativePath)
                    ?? "Builds/MathProof/Builds/libRivetMath.dylib"
                selection = .hexPatch(relativePath: relPath)

            case "codeeditor", "code_editor", "code-editor", "editor", "code":
                let relPath = nonEmpty(trimmedTarget)
                    ?? nonEmpty(appState.inspectorViewModel.editorRelativePath)
                    ?? "Source/Sources/AtlasCore/AtlasConfig.swift"
                selection = .codeEditor(relativePath: relPath)

            case "buildandsdk", "build_and_sdk", "build-and-sdk", "build", "sdk":
                selection = .buildAndSDK

            case "environment", "env", "environments":
                selection = .environment

            case "terminal", "shell":
                selection = .terminal

            case "report", "reports":
                let reportID = nonEmpty(trimmedTarget)
                    ?? appState.workspaceStore.exportedReports.first?.directoryURL.lastPathComponent
                    ?? "latest"
                selection = .report(reportID: reportID)

            default:
                throw LiveAppBridgeError.invalidArgument(parameter: "kind", value: kind)
            }

            appState.openInspector(selection)
            return AppActionReceipt(
                summary: "Opened inspector '\(selection.title)'.",
                detail: ["selectionID": selection.id]
            )
        }
    }

    func presentSheet(_ sheet: String?) async throws -> AppActionReceipt {
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            guard let raw = sheet?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  raw.lowercased() != "none",
                  raw.lowercased() != "dismiss" else {
                appState.presentedSheet = nil
                return AppActionReceipt(summary: "Dismissed active modal sheet.")
            }

            let resolved: AppModalSheet
            switch raw.lowercased() {
            case "activitycenter", "activity_center", "activity":
                resolved = .activityCenter
            case "settings":
                resolved = .settings
            case "reportexport", "report_export", "report":
                resolved = .reportExport
            case "retainedcontext", "retained_context", "retained":
                resolved = .retainedContext
            case "providersetup", "provider_setup", "providers":
                resolved = .providerSetup
            default:
                throw LiveAppBridgeError.invalidArgument(parameter: "sheet", value: raw)
            }
            appState.presentedSheet = resolved
            return AppActionReceipt(
                summary: "Presented sheet '\(resolved.rawValue)'.",
                detail: ["sheet": resolved.rawValue]
            )
        }
    }

    func openDeepLink(_ urlString: String) async throws -> AppActionReceipt {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "rivet" else {
            throw LiveAppBridgeError.invalidArgument(parameter: "url", value: urlString)
        }
        guard let appState = await MainActor.run(body: { box.appState }) else {
            throw LiveAppBridgeError.appUnavailable
        }
        await appState.handleIncomingURL(url)
        return AppActionReceipt(
            summary: "Routed deep link '\(trimmed)'.",
            detail: ["url": trimmed]
        )
    }

    func setAppearance(_ mode: String) async throws -> AppActionReceipt {
        let normalized = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let target = RivetAppearanceMode(rawValue: normalized) else {
            throw LiveAppBridgeError.invalidArgument(parameter: "mode", value: mode)
        }
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            appState.appearanceMode = target
        }
        return AppActionReceipt(
            summary: "Set Rivet appearance mode to '\(target.rawValue)'.",
            detail: ["appearanceMode": target.rawValue]
        )
    }

    // MARK: - Project & Findings Control

    func selectProject(id: String) async throws -> AppActionReceipt {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let appState = await MainActor.run(body: { box.appState }) else {
            throw LiveAppBridgeError.appUnavailable
        }
        let match = await MainActor.run {
            appState.workspaceStore.projects.first(where: { $0.id == trimmed })
                ?? appState.workspaceStore.projects.first(where: {
                    $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
                })
        }
        guard let match else {
            throw LiveAppBridgeError.projectNotFound(trimmed)
        }
        await appState.selectProject(match)
        return AppActionReceipt(
            summary: "Selected project '\(match.name)' (\(match.id)).",
            detail: ["projectID": match.id, "projectName": match.name]
        )
    }

    func createProject(name: String) async throws -> ProjectDescriptor {
        guard let appState = await MainActor.run(body: { box.appState }) else {
            throw LiveAppBridgeError.appUnavailable
        }
        let descriptor = try await appState.workspaceStore.createEmptyProject(name: name)
        await appState.rebindAfterProjectChange()
        return descriptor
    }

    func bootstrapAtlas() async throws -> ProjectDescriptor {
        guard let appState = await MainActor.run(body: { box.appState }) else {
            throw LiveAppBridgeError.appUnavailable
        }
        let existing = await MainActor.run {
            appState.workspaceStore.projects.first(where: { $0.id == "atlas" })
        }
        if let existing {
            await appState.selectProject(existing)
            return existing
        }
        let rootURL = await MainActor.run { appState.workspaceStore.projectsRootURL }
        let descriptor = try await Task.detached(priority: .userInitiated) {
            try WorkspaceStore.bootstrapAtlasWorkspace(in: rootURL)
        }.value
        await MainActor.run {
            appState.workspaceStore.upsertProjectInList(descriptor)
        }
        await appState.selectProject(descriptor)
        return descriptor
    }

    func setComparisonTargets(
        baselineDigest: String?,
        candidateDigest: String?
    ) async throws -> AppActionReceipt {
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            guard appState.workspaceStore.activeProject != nil else {
                throw LiveAppBridgeError.noActiveProject
            }
            appState.workspaceStore.setComparisonDigests(
                baselineDigest: baselineDigest,
                candidateDigest: candidateDigest
            )
            return AppActionReceipt(
                summary: "Updated comparison baseline and candidate digests.",
                detail: [
                    "baselineDigest": baselineDigest ?? "",
                    "candidateDigest": candidateDigest ?? ""
                ]
            )
        }
    }

    func pinFinding(
        title: String,
        summary: String,
        coordinate: EvidenceCoordinate?
    ) async throws -> PinnedFindingSnapshot {
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            guard appState.workspaceStore.activeProject != nil else {
                throw LiveAppBridgeError.noActiveProject
            }
            appState.workspaceStore.pinFinding(title: title, summary: summary, coordinate: coordinate)
            guard let inserted = appState.workspaceStore.pinnedFindings.first else {
                throw LiveAppBridgeError.noActiveProject
            }
            return PinnedFindingSnapshot(
                id: inserted.id,
                projectID: inserted.projectID,
                title: inserted.title,
                summary: inserted.summary,
                coordinate: inserted.coordinate,
                pinnedAt: inserted.pinnedAt
            )
        }
    }

    func unpinFinding(id: String) async throws -> AppActionReceipt {
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            appState.workspaceStore.unpinFinding(id: id)
            return AppActionReceipt(
                summary: "Removed pinned finding '\(id)'.",
                detail: ["findingID": id]
            )
        }
    }

    func updateDefaultRetention(_ policy: String) async throws -> AppActionReceipt {
        let normalized = policy.trimmingCharacters(in: .whitespacesAndNewlines)
        let (storedKey, retention): (String, RetentionPolicy)
        switch normalized.lowercased() {
        case "autodeleteos", "autodeleteafterverifiedexport", "auto_delete_os":
            storedKey = "autoDeleteAfterVerifiedExport"
            retention = .autoDeleteOS
        case "saverecipe", "save_recipe":
            storedKey = "saveRecipe"
            retention = .saveRecipe
        case "keepoffline", "keep_offline":
            storedKey = "keepOffline"
            retention = .keepOffline
        default:
            throw LiveAppBridgeError.invalidArgument(parameter: "policy", value: policy)
        }

        guard let appState = await MainActor.run(body: { box.appState }) else {
            throw LiveAppBridgeError.appUnavailable
        }
        try await MainActor.run {
            guard let project = appState.workspaceStore.activeProject else {
                throw LiveAppBridgeError.noActiveProject
            }
            appState.workspaceStore.updateProjectSettings(
                networkOptOut: project.networkOptOut,
                defaultRetention: storedKey
            )
            appState.inspectorViewModel.selectedRetention = retention
        }
        await appState.inspectorViewModel.evaluateEnvironmentPlan()
        return AppActionReceipt(
            summary: "Updated default environment retention to '\(retention.displayName)'.",
            detail: ["defaultRetention": storedKey]
        )
    }

    func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
