import Foundation
import RivetAnalysis
import RivetCore

extension DeterministicToolExecutor {
    // MARK: - Domain Routers

    func dispatchMetaAndApp(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "meta.discover_tools":
            return try handleMetaDiscoverTools(arguments: arguments)
        case "meta.get_tool_schema":
            return try handleMetaGetToolSchema(arguments: arguments)
        case "app.get_state":
            return try await handleAppGetState(context: context)
        case "app.select_segment":
            let bridge = try requireAppBridge(context, toolName: tool.name)
            let segment = arguments["segment"] ?? "chat"
            let receipt = try await bridge.selectSegment(segment)
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        case "app.open_inspector":
            let bridge = try requireAppBridge(context, toolName: tool.name)
            let kind = arguments["kind"] ?? ""
            let receipt = try await bridge.openInspector(kind: kind, target: arguments["target"])
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        case "app.present_sheet":
            let bridge = try requireAppBridge(context, toolName: tool.name)
            let rawSheet = arguments["sheet"]
            let sheetArg = (rawSheet == nil || rawSheet == "dismiss") ? nil : rawSheet
            let receipt = try await bridge.presentSheet(sheetArg)
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        case "app.open_deep_link":
            return try await handleAppOpenDeepLink(arguments: arguments, context: context)
        case "app.set_appearance":
            let bridge = try requireAppBridge(context, toolName: tool.name)
            let mode = arguments["appearance"] ?? "system"
            let receipt = try await bridge.setAppearance(mode)
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    func dispatchProject(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "project.list":
            return try await handleProjectList(context: context)
        case "project.overview":
            return try await handleProjectOverview(context: context)
        case "project.select":
            let bridge = try requireAppBridge(context, toolName: tool.name)
            let projectID = arguments["projectID"] ?? ""
            guard SafePath.isSafeSingleComponent(projectID) else {
                throw RivetCoreError.invalidPathComponent(component: projectID)
            }
            let receipt = try await bridge.selectProject(id: projectID)
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        case "project.create":
            let bridge = try requireAppBridge(context, toolName: tool.name)
            let name = arguments["name"] ?? ""
            let descriptor = try await bridge.createProject(name: name)
            return ToolHandlerOutput(
                summary: "Created project '\(descriptor.name)' (\(descriptor.id)).",
                structuredJSON: try Self.encodeJSON(descriptor),
                evidenceCoordinates: []
            )
        case "project.bootstrap_atlas":
            return try await handleProjectBootstrapAtlas(context: context)
        case "project.import_artifact":
            return try handleProjectImportArtifact(arguments: arguments, context: context)
        case "project.set_comparison_targets":
            return try await handleProjectSetComparisonTargets(arguments: arguments, context: context)
        case "project.list_files":
            return try handleProjectListFiles(arguments: arguments, context: context)
        case "project.read_file":
            return try handleProjectReadFile(arguments: arguments, context: context)
        case "project.search":
            return try handleProjectSearch(arguments: arguments, context: context)
        case "project.mkdir_or_move":
            return try handleProjectMkdirOrMove(arguments: arguments, context: context)
        case "project.delete_file":
            return try handleProjectDeleteFile(arguments: arguments, context: context)
        case "project.pin_finding":
            return try await handleProjectPinFinding(arguments: arguments, context: context)
        case "project.unpin_finding":
            let bridge = try requireAppBridge(context, toolName: tool.name)
            let findingID = arguments["findingID"] ?? ""
            let receipt = try await bridge.unpinFinding(id: findingID)
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        case "project.update_retention":
            return try await handleProjectUpdateRetention(arguments: arguments, context: context)
        case "project.notes":
            return try handleProjectNotes(arguments: arguments, context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    // MARK: - Meta & App Handlers

    private func handleMetaDiscoverTools(arguments: [String: String]) throws -> ToolHandlerOutput {
        struct ToolSummaryItem: Encodable {
            let name: String
            let wireName: String
            let domain: String
            let sideEffect: String
            let summary: String
            let requiredParameters: [String]
        }
        struct DiscoverPayload: Encodable {
            let totalCount: Int
            let tools: [ToolSummaryItem]
        }

        let domainFilter = arguments["domain"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let queryFilter = arguments["query"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectFilter = arguments["sideEffect"]?.trimmingCharacters(in: .whitespacesAndNewlines)

        let matched = registry.tools.filter { tool in
            if let domainFilter, !domainFilter.isEmpty, tool.domain.lowercased() != domainFilter {
                return false
            }
            if let effectFilter, !effectFilter.isEmpty, tool.sideEffect.rawValue != effectFilter {
                return false
            }
            if let queryFilter, !queryFilter.isEmpty {
                let hay = "\(tool.name) \(tool.domain) \(tool.summary)".lowercased()
                if !hay.contains(queryFilter) {
                    return false
                }
            }
            return true
        }

        let items = matched.map { tool in
            ToolSummaryItem(
                name: tool.name,
                wireName: MCPToolNameCodec.encode(tool.name),
                domain: tool.domain,
                sideEffect: tool.sideEffect.rawValue,
                summary: tool.summary,
                requiredParameters: tool.parameters.filter(\.isRequired).map(\.name)
            )
        }
        let payload = DiscoverPayload(totalCount: items.count, tools: items)
        return ToolHandlerOutput(
            summary: "Discovered \(items.count) matching Rivet tool(s).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    private func handleMetaGetToolSchema(arguments: [String: String]) throws -> ToolHandlerOutput {
        struct SchemaPayload: Encodable {
            let wireName: String
            let definition: RivetToolDefinition
        }
        let rawName = arguments["toolName"] ?? ""
        guard let def = registry.tool(named: rawName) else {
            throw RivetAgentError.unknownTool(name: rawName)
        }
        let payload = SchemaPayload(wireName: MCPToolNameCodec.encode(def.name), definition: def)
        return ToolHandlerOutput(
            summary: "Retrieved typed schema for '\(def.name)' (\(def.parameters.count) parameter(s)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    private func handleAppGetState(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        let snapshot: AppStateSnapshot
        if let bridge = context.appBridge {
            snapshot = await bridge.appStateSnapshot()
        } else {
            let descriptor = try? context.workspace.loadDescriptor()
            snapshot = AppStateSnapshot(
                selectedMode: context.scope.mode,
                activeProjectID: context.workspace.projectID,
                activeProjectName: descriptor?.name ?? context.workspace.projectID
            )
        }
        return ToolHandlerOutput(
            summary: "App state: segment=\(snapshot.selectedSegment), mode=\(snapshot.selectedMode.rawValue), project=\(snapshot.activeProjectID ?? "none").",
            structuredJSON: try Self.encodeJSON(snapshot),
            evidenceCoordinates: []
        )
    }

    private func handleAppOpenDeepLink(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let bridge = try requireAppBridge(context, toolName: "app.open_deep_link")
        let rawURL = (arguments["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: rawURL), parsed.scheme?.lowercased() == "rivet" else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "app.open_deep_link",
                reason: "Only internal 'rivet://' deep link URLs are permitted."
            )
        }
        let receipt = try await bridge.openDeepLink(rawURL)
        return ToolHandlerOutput(
            summary: receipt.summary,
            structuredJSON: try Self.encodeJSON(receipt),
            evidenceCoordinates: []
        )
    }

    // MARK: - Project Handlers

    private func handleProjectList(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        struct ListPayload: Encodable {
            let activeProjectID: String?
            let projects: [ProjectDescriptor]
        }
        let overview = await resolveProjectOverview(context: context)
        let payload = ListPayload(
            activeProjectID: overview.activeProject?.id ?? context.workspace.projectID,
            projects: overview.allProjects
        )
        return ToolHandlerOutput(
            summary: "Listed \(payload.projects.count) project(s); active=\(payload.activeProjectID ?? "none").",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    private func handleProjectOverview(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        let overview = await resolveProjectOverview(context: context)
        return ToolHandlerOutput(
            summary: "Project '\(overview.activeProject?.name ?? context.workspace.projectID)': \(overview.originals.count) original(s), \(overview.pinnedFindings.count) pinned finding(s).",
            structuredJSON: try Self.encodeJSON(overview),
            evidenceCoordinates: []
        )
    }

    func resolveProjectOverview(context: ToolExecutionContext) async -> ProjectOverviewSnapshot {
        if let bridge = context.appBridge {
            return await bridge.projectOverviewSnapshot()
        }
        let descriptor = (try? context.workspace.loadDescriptor())
            ?? ProjectDescriptor(id: context.workspace.projectID, name: context.workspace.projectID)
        let originals = (try? context.workspace.listOriginals()) ?? []
        return ProjectOverviewSnapshot(
            activeProject: descriptor,
            allProjects: [descriptor],
            originals: originals,
            activeBaselineDigest: descriptor.activeBaselineDigest,
            activeCandidateDigest: descriptor.activeCandidateDigest,
            pinnedFindings: [],
            hasLatestComparison: false,
            exportedReportCount: 0,
            fileCount: originals.count
        )
    }

    private func handleProjectBootstrapAtlas(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        if let bridge = context.appBridge {
            let descriptor = try await bridge.bootstrapAtlas()
            return ToolHandlerOutput(
                summary: "Bootstrapped Atlas workspace '\(descriptor.name)' (\(descriptor.id)).",
                structuredJSON: try Self.encodeJSON(descriptor),
                evidenceCoordinates: []
            )
        }
        try context.workspace.ensureStructure()
        try AtlasFixtureBuilder.writeSourceTree(at: context.workspace.url(for: .source))
        let stagingDir = context.workspace.url(for: .changes).appendingPathComponent("AtlasBootstrap", isDirectory: true)
        let bundle = try AtlasFixtureBuilder.generate(in: stagingDir)
        let r48 = try context.workspace.importImmutableOriginal(from: bundle.build48IPAURL, label: "Build 48")
        let r49 = try context.workspace.importImmutableOriginal(from: bundle.build49IPAURL, label: "Build 49")
        var desc = (try? context.workspace.loadDescriptor()) ?? ProjectDescriptor(id: context.workspace.projectID, name: "Atlas")
        desc.activeBaselineDigest = r48.digest
        desc.activeCandidateDigest = r49.digest
        try context.workspace.saveDescriptor(desc)
        return ToolHandlerOutput(
            summary: "Bootstrapped Atlas Build 48/49 and Source/ into workspace '\(desc.id)'.",
            structuredJSON: try Self.encodeJSON(desc),
            evidenceCoordinates: []
        )
    }

    private func handleProjectImportArtifact(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let sourceRel = arguments["sourcePath"] ?? ""
        let sourceURL = try resolveWorkspacePath(sourceRel, in: context.workspace)
        let record = try context.workspace.importImmutableOriginal(from: sourceURL, label: arguments["label"])
        let coord = EvidenceCoordinate(
            artifactDigest: record.digest,
            relativePath: record.relativePath,
            fileOffset: 0,
            certainty: .observed
        )
        return ToolHandlerOutput(
            summary: "Imported immutable original '\(record.originalFilename)' (\(record.digest.prefix(12))).",
            structuredJSON: try Self.encodeJSON(record),
            evidenceCoordinates: [coord]
        )
    }

    private func handleProjectSetComparisonTargets(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let baseDigest = arguments["baselineDigest"]
        let candDigest = arguments["candidateDigest"]
        if let bridge = context.appBridge {
            let receipt = try await bridge.setComparisonTargets(baselineDigest: baseDigest, candidateDigest: candDigest)
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        }
        var descriptor = (try? context.workspace.loadDescriptor())
            ?? ProjectDescriptor(id: context.workspace.projectID, name: context.workspace.projectID)
        if let baseDigest, !baseDigest.isEmpty { descriptor.activeBaselineDigest = baseDigest }
        if let candDigest, !candDigest.isEmpty { descriptor.activeCandidateDigest = candDigest }
        descriptor.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        try context.workspace.saveDescriptor(descriptor)
        let receipt = AppActionReceipt(
            summary: "Updated comparison targets (baseline=\(descriptor.activeBaselineDigest?.prefix(12) ?? "none"), candidate=\(descriptor.activeCandidateDigest?.prefix(12) ?? "none"))."
        )
        return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
    }

    private func handleProjectPinFinding(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let bridge = try requireAppBridge(context, toolName: "project.pin_finding")
        let title = arguments["title"] ?? ""
        let summary = arguments["summary"] ?? ""
        var coord: EvidenceCoordinate?
        if let digest = arguments["artifactDigest"], let relPath = arguments["relativePath"],
           !digest.isEmpty, !relPath.isEmpty {
            coord = EvidenceCoordinate(
                artifactDigest: digest,
                relativePath: relPath,
                architecture: arguments["architecture"],
                fileOffset: arguments["fileOffset"].flatMap(UInt64.init),
                virtualAddress: arguments["virtualAddress"].flatMap(UInt64.init),
                sourceLine: arguments["sourceLine"].flatMap(Int.init),
                certainty: .observed
            )
        }
        let pinned = try await bridge.pinFinding(title: title, summary: summary, coordinate: coord)
        return ToolHandlerOutput(
            summary: "Pinned finding '\(pinned.title)' (\(pinned.id.prefix(8))).",
            structuredJSON: try Self.encodeJSON(pinned),
            evidenceCoordinates: coord.map { [$0] } ?? []
        )
    }

    private func handleProjectUpdateRetention(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let policy = arguments["retentionPolicy"] ?? "autoDeleteOS"
        if let bridge = context.appBridge {
            let receipt = try await bridge.updateDefaultRetention(policy)
            return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
        }
        var descriptor = (try? context.workspace.loadDescriptor())
            ?? ProjectDescriptor(id: context.workspace.projectID, name: context.workspace.projectID)
        descriptor.defaultRetention = policy
        descriptor.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        try context.workspace.saveDescriptor(descriptor)
        let receipt = AppActionReceipt(summary: "Updated project default retention policy to '\(policy)'.")
        return ToolHandlerOutput(summary: receipt.summary, structuredJSON: try Self.encodeJSON(receipt), evidenceCoordinates: [])
    }
}
