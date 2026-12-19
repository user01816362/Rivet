import Foundation
import RivetAnalysis
import RivetCore
import RivetWorkbench

extension DeterministicToolExecutor {
    // MARK: - Workbench Router

    func dispatchWorkbench(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "workbench.get_state":
            return try await handleWorkbenchGetState(context: context)
        case "workbench.create_checkpoint":
            return try handleCreateCheckpoint(arguments: arguments, context: context)
        case "workbench.list_checkpoints":
            return try handleListCheckpoints(context: context)
        case "workbench.restore_checkpoint":
            return try handleRestoreCheckpoint(arguments: arguments, context: context)
        case "workbench.compute_diff":
            return try handleComputeDiff(arguments: arguments, context: context)
        case "workbench.apply_source_edit":
            return try handleApplySourceEdit(arguments: arguments, context: context)
        case "workbench.patch_source_text":
            return try handlePatchSourceText(arguments: arguments, context: context)
        case "workbench.git_inspect":
            return try handleGitInspect(arguments: arguments, context: context)
        case "workbench.git_init":
            return try handleGitInit(arguments: arguments, context: context)
        case "workbench.git_stage":
            return try handleGitStage(arguments: arguments, context: context)
        case "workbench.git_commit":
            return try handleGitCommit(arguments: arguments, context: context)
        case "workbench.git_create_branch":
            return try handleGitCreateBranch(arguments: arguments, context: context)
        case "workbench.hex_page":
            return try handleHexPage(arguments: arguments, context: context)
        case "workbench.find_binary_bytes":
            return try handleFindBinaryBytes(arguments: arguments, context: context)
        case "workbench.patch_preview":
            return try handlePatchPreview(arguments: arguments, context: context)
        case "workbench.patch_apply_scratch":
            return try handlePatchApplyScratch(arguments: arguments, context: context)
        case "workbench.patch_restore":
            return try handlePatchRestore(arguments: arguments, context: context)
        case "workbench.arm64_patch_preset":
            return try handleWorkbenchARM64PatchPreset(arguments: arguments, context: context)
        case "workbench.sdk_list":
            return try handleSDKList(context: context)
        case "workbench.sdk_install":
            return try handleSDKInstall(arguments: arguments, context: context)
        case "workbench.sdk_rollback":
            return try handleSDKRollback(arguments: arguments, context: context)
        case "workbench.build_configure":
            return try await handleBuildConfigure(arguments: arguments, context: context)
        case "workbench.build_preflight":
            return try handleBuildPreflight(arguments: arguments, context: context)
        case "workbench.parse_compiler_diagnostics":
            return try handleParseCompilerDiagnostics(arguments: arguments)
        case "workbench.validate_artifact_compat":
            return try handleValidateArtifactCompat(arguments: arguments)
        case "workbench.generate_math_proof":
            return try handleGenerateMathProof(arguments: arguments, context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    // MARK: - Local Git Inspector & Snapshots

    func handleGitInspect(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct GitInspectPayload: Encodable {
            let repositoryPath: String
            let status: GitStatusReport
            let branches: [GitBranchInfo]
            let commits: [GitCommitRecord]
            let diff: FileDiffSummary?
        }

        let repoRel = resolvedRepoRelativePath(arguments)
        let repoURL = try resolveWorkspacePath(repoRel, in: context.workspace)
        let repo = RivetLocalGitRepository(rootURL: repoURL)
        let limit = min(100, max(1, Int(arguments["logLimit"] ?? "") ?? 20))

        let status = try repo.status()
        let branches = try repo.branches()
        let commits = try repo.log(limit: limit)
        var diff: FileDiffSummary?
        if let rawDiff = arguments["diffPath"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDiff.isEmpty {
            let repoRelativeDiff = stripRepoPrefix(rawDiff, repoRel: repoRel)
            diff = try repo.diffAgainstHEAD(relativePath: repoRelativeDiff)
        }
        let payload = GitInspectPayload(
            repositoryPath: repoRel,
            status: status,
            branches: branches,
            commits: commits,
            diff: diff
        )
        return ToolHandlerOutput(
            summary: "Git inspect '\(repoRel)': branch=\(status.currentBranch), staged=\(status.stagedEntries.count), unstaged=\(status.unstagedEntries.count), commits=\(commits.count).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleGitInit(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct InitPayload: Encodable {
            let repositoryPath: String
            let defaultBranch: String
            let status: GitStatusReport
        }

        let repoRel = resolvedRepoRelativePath(arguments)
        let defaultBranch = arguments["defaultBranch"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = (defaultBranch?.isEmpty == false) ? (defaultBranch ?? "main") : "main"
        let repoURL = try resolveWorkspacePath(repoRel, in: context.workspace)
        let repo = RivetLocalGitRepository(rootURL: repoURL)
        try repo.initRepository(defaultBranch: branch)
        let status = try repo.status()
        let payload = InitPayload(repositoryPath: repoRel, defaultBranch: branch, status: status)
        return ToolHandlerOutput(
            summary: "Initialized local Git repository at '\(repoRel)' on branch '\(branch)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleGitStage(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct StagePayload: Encodable {
            let repositoryPath: String
            let stagedPath: String
            let status: GitStatusReport
        }

        let repoRel = resolvedRepoRelativePath(arguments)
        let rawRel = arguments["relativePath"] ?? ""
        let repoFilePath = stripRepoPrefix(rawRel, repoRel: repoRel)
        let repoURL = try resolveWorkspacePath(repoRel, in: context.workspace)
        let repo = RivetLocalGitRepository(rootURL: repoURL)
        try repo.stageFile(relativePath: repoFilePath)
        let status = try repo.status()
        let payload = StagePayload(repositoryPath: repoRel, stagedPath: repoFilePath, status: status)
        return ToolHandlerOutput(
            summary: "Staged '\(repoFilePath)' in local Git repository '\(repoRel)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleGitCommit(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let repoRel = resolvedRepoRelativePath(arguments)
        let message = arguments["message"] ?? ""
        let rawAuthor = arguments["author"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (rawAuthor?.isEmpty == false) ? (rawAuthor ?? "Rivet Developer") : "Rivet Developer"
        let repoURL = try resolveWorkspacePath(repoRel, in: context.workspace)
        let repo = RivetLocalGitRepository(rootURL: repoURL)
        let record = try repo.commit(message: message, author: author)
        return ToolHandlerOutput(
            summary: "Recorded local commit \(record.id.prefix(8)) on '\(record.branch)': \(record.message)",
            structuredJSON: try Self.encodeJSON(record),
            evidenceCoordinates: []
        )
    }

    func handleGitCreateBranch(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let repoRel = resolvedRepoRelativePath(arguments)
        let name = arguments["name"] ?? ""
        let repoURL = try resolveWorkspacePath(repoRel, in: context.workspace)
        let repo = RivetLocalGitRepository(rootURL: repoURL)
        let branch = try repo.createBranch(name)
        return ToolHandlerOutput(
            summary: "Created local Git branch '\(branch.name)' at commit \(branch.commitID?.prefix(8) ?? "none").",
            structuredJSON: try Self.encodeJSON(branch),
            evidenceCoordinates: []
        )
    }

    // MARK: - SDK Manager & Honest Build Tools

    func handleSDKList(context: ToolExecutionContext) throws -> ToolHandlerOutput {
        struct SDKListPayload: Encodable {
            let count: Int
            let sdks: [InstalledSDKRecord]
        }
        let sdks: [InstalledSDKRecord]
        if let manager = context.sdkManager {
            sdks = try manager.discoverInstalledSDKs()
        } else {
            sdks = context.installedSDKs
        }
        let payload = SDKListPayload(count: sdks.count, sdks: sdks)
        return ToolHandlerOutput(
            summary: "Discovered \(sdks.count) verified installed SDK(s).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleSDKInstall(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let manager = try resolveSDKManager(context: context)
        let sourceURL = try resolveWorkspacePath(arguments["sourcePath"] ?? "", in: context.workspace)
        let manifest = SDKManifestInput(
            id: arguments["id"] ?? "",
            name: arguments["name"] ?? "",
            platform: arguments["platform"] ?? "",
            version: arguments["version"] ?? "",
            targetTriple: arguments["targetTriple"] ?? "",
            minimumOS: arguments["minimumOS"] ?? "",
            provenance: arguments["provenance"] ?? "",
            expectedSHA256: arguments["expectedSHA256"] ?? "",
            compilerPairing: arguments["compilerPairing"] ?? ""
        )
        let installed = try manager.stageAndInstallImportedSDK(from: sourceURL, manifest: manifest)
        return ToolHandlerOutput(
            summary: "Installed verified SDK '\(installed.name)' \(installed.version) (\(installed.id)).",
            structuredJSON: try Self.encodeJSON(installed),
            evidenceCoordinates: []
        )
    }

    func handleSDKRollback(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct RollbackPayload: Encodable {
            let rolledBack: Bool
            let restoredSDK: InstalledSDKRecord?
        }
        let manager = try resolveSDKManager(context: context)
        let sdkID = arguments["sdkID"] ?? ""
        let restored = try manager.rollbackToPreviousSDK(id: sdkID)
        let payload = RollbackPayload(rolledBack: restored != nil, restoredSDK: restored)
        let msg = restored != nil
            ? "Rolled back SDK '\(sdkID)' to previous verified version \(restored?.version ?? "")."
            : "No retained .previous copy found for SDK '\(sdkID)'."
        return ToolHandlerOutput(
            summary: msg,
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleBuildConfigure(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let targetKind = BuildTargetKind(rawValue: arguments["targetKind"] ?? "") ?? .framework
        let config = BuildConfigurationMode(rawValue: arguments["configuration"] ?? "") ?? .release
        let location = BuildExecutionLocation(rawValue: arguments["executionLocation"] ?? "") ?? .localNative
        let langs = (arguments["languages"] ?? "Swift")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let spec = BuildConfigurationSpec(
            targetKind: targetKind,
            languages: langs.isEmpty ? ["Swift"] : langs,
            sdkName: arguments["sdkName"] ?? "iPhoneOS27.0",
            architecture: arguments["architecture"] ?? "arm64",
            targetTriple: arguments["targetTriple"] ?? "arm64-apple-ios27.0",
            minimumOS: arguments["minimumOS"] ?? "27.0",
            configuration: config,
            signingState: "Unsigned (explicit Vela handoff or user signing)",
            executionLocation: location,
            dependencyLockSummary: []
        )
        let applied: BuildConfigurationSpec
        if let bridge = context.appBridge {
            applied = try await bridge.configureBuildSpec(spec)
        } else {
            applied = spec
        }
        return ToolHandlerOutput(
            summary: "Configured build spec: \(applied.targetKind.rawValue) (\(applied.targetTriple), \(applied.configuration.rawValue)).",
            structuredJSON: try Self.encodeJSON(applied),
            evidenceCoordinates: []
        )
    }

    func handleParseCompilerDiagnostics(arguments: [String: String]) throws -> ToolHandlerOutput {
        struct DiagPayload: Encodable {
            let count: Int
            let diagnostics: [CompilerDiagnostic]
        }
        let log = arguments["log"] ?? ""
        let diags = BuildPipelineEngine.parseCompilerDiagnostics(from: log)
        let payload = DiagPayload(count: diags.count, diagnostics: diags)
        return ToolHandlerOutput(
            summary: "Parsed \(diags.count) compiler diagnostic(s).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleValidateArtifactCompat(arguments: [String: String]) throws -> ToolHandlerOutput {
        struct CompatPayload: Encodable {
            let targetKind: String
            let targetTriple: String
            let artifactFilename: String
            let isCompatible: Bool
            let rejectionReason: String?
        }
        let kind = BuildTargetKind(rawValue: arguments["targetKind"] ?? "") ?? .dynamicLibrary
        let triple = arguments["targetTriple"] ?? ""
        let filename = arguments["artifactFilename"] ?? ""
        let rejection = BuildPipelineEngine.validateArtifactCompatibility(
            targetKind: kind,
            targetTriple: triple,
            artifactFilename: filename
        )
        let payload = CompatPayload(
            targetKind: kind.rawValue,
            targetTriple: triple,
            artifactFilename: filename,
            isCompatible: rejection == nil,
            rejectionReason: rejection
        )
        return ToolHandlerOutput(
            summary: rejection ?? "Artifact '\(filename)' is platform-compatible with \(kind.rawValue) (\(triple)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleGenerateMathProof(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct ProofPayload: Encodable {
            let rootPath: String
            let dylibPath: String
            let dylibSHA256: String
            let versionLabel: String
            let versionLabelFileOffset: UInt64
        }

        let rawOut = arguments["outputPath"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let outRel = (rawOut?.isEmpty == false) ? (rawOut ?? "Builds/MathProof") : "Builds/MathProof"
        let destURL = try resolveWorkspacePath(outRel, in: context.workspace)
        let bundle = try MathLibraryProofFixture.generate(in: destURL)
        let payload = ProofPayload(
            rootPath: bundle.rootURL.path,
            dylibPath: bundle.dylibFixtureURL.path,
            dylibSHA256: bundle.dylibSHA256,
            versionLabel: bundle.versionLabel,
            versionLabelFileOffset: bundle.versionLabelFileOffset
        )
        let coord = EvidenceCoordinate(
            artifactDigest: bundle.dylibSHA256,
            relativePath: "\(outRel)/Builds/libRivetMath.dylib",
            fileOffset: bundle.versionLabelFileOffset,
            certainty: .observed
        )
        return ToolHandlerOutput(
            summary: "Generated RivetMath proof workspace at '\(outRel)' (dylib SHA-256 \(bundle.dylibSHA256.prefix(12))).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: [coord]
        )
    }

    // MARK: - Private Helpers

    private func resolvedRepoRelativePath(_ arguments: [String: String]) -> String {
        let raw = arguments["repositoryPath"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "Source" : raw
    }

    private func stripRepoPrefix(_ path: String, repoRel: String) -> String {
        let cleanRepo = PermissionPolicyEngine.normalizeRelativePath(repoRel)
        let cleanPath = PermissionPolicyEngine.normalizeRelativePath(path)
        let prefix = cleanRepo + "/"
        if cleanPath.hasPrefix(prefix) {
            return String(cleanPath.dropFirst(prefix.count))
        }
        return cleanPath
    }

    private func resolveSDKManager(context: ToolExecutionContext) throws -> SDKManager {
        if let manager = context.sdkManager {
            return manager
        }
        let fallbackRoot = context.workspace.url(for: .environments).appendingPathComponent("SDKs", isDirectory: true)
        return SDKManager(sdksRootURL: fallbackRoot)
    }
}
