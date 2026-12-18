import Foundation
import RivetChat
import RivetCore

/// Registry of all deterministic typed tools available to local workflows, AI models, and MCP clients.
public struct TypedToolRegistry: Sendable {
    public let tools: [RivetToolDefinition]
    private let toolsByName: [String: RivetToolDefinition]

    public init(tools: [RivetToolDefinition] = TypedToolRegistry.builtInTools) {
        self.tools = tools
        var lookup: [String: RivetToolDefinition] = [:]
        lookup.reserveCapacity(tools.count)
        for tool in tools {
            lookup[tool.name] = tool
        }
        self.toolsByName = lookup
    }

    public static let `default` = TypedToolRegistry()

    public func tool(named name: String) -> RivetToolDefinition? {
        toolsByName[name]
    }

    public func tools(inDomain domain: String) -> [RivetToolDefinition] {
        tools.filter { $0.domain == domain }
    }

    /// Exports typed schema contracts compatible with `RivetChat`'s `StreamEventReconciler`.
    public func chatSchemaRequirements() -> [ToolSchemaRequirement] {
        tools.map { tool in
            ToolSchemaRequirement(
                toolName: tool.name,
                requiredKeys: tool.parameters.filter(\.isRequired).map(\.name),
                allowedKeys: Set(tool.parameters.map(\.name))
            )
        }
    }

    /// Validates required parameters, enum constraints, and typed scalar syntax outside the model.
    public func validateArguments(
        _ arguments: [String: String],
        for tool: RivetToolDefinition
    ) -> RivetStructuredError? {
        let paramsByName = Dictionary(uniqueKeysWithValues: tool.parameters.map { ($0.name, $0) })

        for param in tool.parameters where param.isRequired {
            guard let raw = arguments[param.name],
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return RivetStructuredError(
                    code: "agent.tool.missing-required-parameter",
                    stage: "argument-validation",
                    message: "Tool '\(tool.name)' is missing required parameter '\(param.name)'.",
                    nextAction: "Supply '\(param.name)' (\(param.type)): \(param.description)"
                )
            }
        }

        for (key, value) in arguments {
            guard let param = paramsByName[key] else {
                return RivetStructuredError(
                    code: "agent.tool.unknown-parameter",
                    stage: "argument-validation",
                    message: "Tool '\(tool.name)' does not accept unknown parameter '\(key)'.",
                    nextAction: "Use only declared parameters: \(tool.parameters.map(\.name).joined(separator: ", "))."
                )
            }

            if let allowed = param.enumValues, !allowed.contains(value) {
                return RivetStructuredError(
                    code: "agent.tool.invalid-enum",
                    stage: "argument-validation",
                    message: "Parameter '\(key)' value '\(value)' is not in allowed set [\(allowed.joined(separator: ", "))].",
                    nextAction: "Choose one of the declared values for '\(key)'."
                )
            }

            switch param.type {
            case "integer":
                if Int64(value) == nil && UInt64(value) == nil {
                    return RivetStructuredError(
                        code: "agent.tool.invalid-integer",
                        stage: "argument-validation",
                        message: "Parameter '\(key)' expects an integer, received '\(value)'.",
                        nextAction: "Provide a base-10 integer string for '\(key)'."
                    )
                }
            case "boolean":
                let lower = value.lowercased()
                if lower != "true" && lower != "false" {
                    return RivetStructuredError(
                        code: "agent.tool.invalid-boolean",
                        stage: "argument-validation",
                        message: "Parameter '\(key)' expects 'true' or 'false', received '\(value)'.",
                        nextAction: "Provide 'true' or 'false' for '\(key)'."
                    )
                }
            default:
                break
            }
        }

        return nil
    }

    // MARK: - 21 Built-In Typed Tools

    public static let builtInTools: [RivetToolDefinition] = [
        // Project domain (3)
        RivetToolDefinition(
            name: "project.list_files",
            domain: "project",
            summary: "Lists safe workspace-relative files and directories without following escaping symlinks.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative directory path (defaults to '.').", isRequired: false),
                RivetToolParameter(name: "maxEntries", type: "integer", description: "Maximum number of entries to return (1..500).", isRequired: false)
            ],
            resultSchemaSummary: "{ rootPath, entries: [{ relativePath, isDirectory, byteSize }], truncated }"
        ),
        RivetToolDefinition(
            name: "project.read_file",
            domain: "project",
            summary: "Reads a bounded UTF-8 excerpt from a regular workspace file and scans it with UntrustedInputTaintGuard.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative file path.", isRequired: true),
                RivetToolParameter(name: "offset", type: "integer", description: "Byte offset (default 0).", isRequired: false),
                RivetToolParameter(name: "maxBytes", type: "integer", description: "Max bytes to read (default 65536, cap 1048576).", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, sha256, byteSize, content, taintInspection }"
        ),
        RivetToolDefinition(
            name: "project.search",
            domain: "project",
            summary: "Searches text files inside a workspace subtree and returns line-addressed evidence coordinates.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "query", type: "string", description: "Literal search query text.", isRequired: true),
                RivetToolParameter(name: "relativePath", type: "string", description: "Optional subtree root (default 'Source').", isRequired: false),
                RivetToolParameter(name: "maxMatches", type: "integer", description: "Max matches to return (default 50).", isRequired: false)
            ],
            resultSchemaSummary: "{ query, matches: [{ relativePath, lineNumber, snippet }] }"
        ),

        // Artifact & Analysis domain (4)
        RivetToolDefinition(
            name: "artifact.inventory",
            domain: "artifact",
            summary: "Performs inventory-first inspection of an IPA, ZIP, .app bundle, or Mach-O binary.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the artifact.", isRequired: true)
            ],
            resultSchemaSummary: "ArtifactInventory JSON (sizes, bundle metadata, frameworks, extensions, Mach-O slices, warnings)"
        ),
        RivetToolDefinition(
            name: "artifact.index_evidence",
            domain: "artifact",
            summary: "Extracts evidence records from an artifact and writes a searchable FTS5 + canonical JSONL index under Evidence/.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the artifact.", isRequired: true)
            ],
            resultSchemaSummary: "{ artifactDigest, recordCount, indexRelativePath }"
        ),
        RivetToolDefinition(
            name: "artifact.search_evidence",
            domain: "artifact",
            summary: "Queries a previously indexed FTS5/JSONL evidence store with scope, architecture, and pagination filters.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "artifactDigest", type: "string", description: "64-char SHA-256 artifact digest under Evidence/.", isRequired: true),
                RivetToolParameter(name: "query", type: "string", description: "Search query text.", isRequired: false),
                RivetToolParameter(name: "scope", type: "string", description: "Optional EvidenceScope filter.", isRequired: false, enumValues: ["symbol", "string", "section", "dependency", "entitlement", "resource", "plist", "localization"]),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional architecture slice filter (e.g. arm64).", isRequired: false),
                RivetToolParameter(name: "limit", type: "integer", description: "Page size (default 25).", isRequired: false),
                RivetToolParameter(name: "offset", type: "integer", description: "Pagination offset (default 0).", isRequired: false)
            ],
            resultSchemaSummary: "{ totalMatches, usedJSONLFallback, records: [EvidenceRecord] }"
        ),
        RivetToolDefinition(
            name: "artifact.compare_builds",
            domain: "artifact",
            summary: "Compares baseline and candidate builds across compressed/expanded sizes, resources, sections, dependencies, symbols, and entitlements.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "baselinePath", type: "string", description: "Workspace-relative path to the baseline artifact.", isRequired: true),
                RivetToolParameter(name: "candidatePath", type: "string", description: "Workspace-relative path to the candidate artifact.", isRequired: true)
            ],
            resultSchemaSummary: "BuildComparisonReport JSON with observed size deltas and EvidenceCoordinate links"
        ),

        // Workbench Checkpoints, Diff, Source Edit domain (5)
        RivetToolDefinition(
            name: "workbench.create_checkpoint",
            domain: "workbench",
            summary: "Creates an APFS-first verified tree checkpoint of a working directory before edits.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "label", type: "string", description: "Human-readable checkpoint label.", isRequired: true),
                RivetToolParameter(name: "sourcePath", type: "string", description: "Workspace-relative directory to snapshot (default 'Source').", isRequired: false)
            ],
            resultSchemaSummary: "CheckpointRecord JSON (id, treeSHA256, cloneOutcome, fileCount, logicalBytes)"
        ),
        RivetToolDefinition(
            name: "workbench.list_checkpoints",
            domain: "workbench",
            summary: "Lists persisted checkpoints for the current project newest first.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ checkpoints: [CheckpointRecord] }"
        ),
        RivetToolDefinition(
            name: "workbench.restore_checkpoint",
            domain: "workbench",
            summary: "Atomically restores a checkpoint into a working directory with automatic safety backup and SHA-256 verification.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "checkpointID", type: "string", description: "ID of the checkpoint to restore.", isRequired: true),
                RivetToolParameter(name: "targetPath", type: "string", description: "Workspace-relative working directory target (default 'Source').", isRequired: false)
            ],
            resultSchemaSummary: "RestoreVerificationReceipt JSON (expectedTreeSHA256, restoredTreeSHA256, isByteIdentical)"
        ),
        RivetToolDefinition(
            name: "workbench.compute_diff",
            domain: "workbench",
            summary: "Computes a bounded Myers unified diff between two text files or strings.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "filePath", type: "string", description: "Display file path for diff header.", isRequired: true),
                RivetToolParameter(name: "oldPath", type: "string", description: "Workspace-relative path for baseline file.", isRequired: false),
                RivetToolParameter(name: "newPath", type: "string", description: "Workspace-relative path for candidate file.", isRequired: false),
                RivetToolParameter(name: "oldText", type: "string", description: "Inline baseline text (if oldPath omitted).", isRequired: false),
                RivetToolParameter(name: "newText", type: "string", description: "Inline candidate text (if newPath omitted).", isRequired: false)
            ],
            resultSchemaSummary: "FileDiffSummary JSON (addedLines, removedLines, hunkLines, unifiedText)"
        ),
        RivetToolDefinition(
            name: "workbench.apply_source_edit",
            domain: "workbench",
            summary: "Applies a verified UTF-8 text replacement inside a working tree file (never Originals/) and returns a unified diff.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative source file path.", isRequired: true),
                RivetToolParameter(name: "newContent", type: "string", description: "Replacement UTF-8 text content.", isRequired: true),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional SHA-256 guard rejecting stale edits.", isRequired: false),
                RivetToolParameter(name: "promoteToProject", type: "boolean", description: "Marks explicit promotion from Experiment scratch to Source/.", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, originalSHA256, updatedSHA256, diff: FileDiffSummary }"
        ),

        // Workbench Binary Editing & Build Preflight domain (5)
        RivetToolDefinition(
            name: "workbench.hex_page",
            domain: "workbench",
            summary: "Reads a bounded hex/ASCII page (max 4,096 bytes) with optional read-only ARM64 instruction summaries.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative binary path.", isRequired: true),
                RivetToolParameter(name: "offset", type: "integer", description: "File byte offset (default 0).", isRequired: false),
                RivetToolParameter(name: "length", type: "integer", description: "Page length in bytes (1..4096, default 256).", isRequired: false),
                RivetToolParameter(name: "includeARM64", type: "boolean", description: "Include read-only ARM64 summary lines.", isRequired: false)
            ],
            resultSchemaSummary: "HexPage JSON (offset, totalFileSize, formattedLines, arm64Summary)"
        ),
        RivetToolDefinition(
            name: "workbench.patch_preview",
            domain: "workbench",
            summary: "Validates a fixed-size binary patch against digest, bounds, expected bytes, and encryption status without mutating bytes.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative binary path.", isRequired: true),
                RivetToolParameter(name: "fileOffset", type: "integer", description: "Target byte offset.", isRequired: true),
                RivetToolParameter(name: "expectedHex", type: "string", description: "Expected hex bytes at offset.", isRequired: true),
                RivetToolParameter(name: "replacementHex", type: "string", description: "Fixed-size replacement hex bytes.", isRequired: true),
                RivetToolParameter(name: "label", type: "string", description: "Patch entry label.", isRequired: false),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional SHA-256 digest guard.", isRequired: false)
            ],
            resultSchemaSummary: "BinaryPatchPreview JSON (isValid, rejectionReason, signatureImpactWarning)"
        ),
        RivetToolDefinition(
            name: "workbench.patch_apply_scratch",
            domain: "workbench",
            summary: "Applies a validated fixed-size binary patch strictly in a scratch copy alongside an immutable .rivet_backup.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "sourcePath", type: "string", description: "Workspace-relative source binary path.", isRequired: true),
                RivetToolParameter(name: "scratchDir", type: "string", description: "Workspace-relative scratch directory (e.g. Changes/BinaryScratch).", isRequired: true),
                RivetToolParameter(name: "fileOffset", type: "integer", description: "Target byte offset.", isRequired: true),
                RivetToolParameter(name: "expectedHex", type: "string", description: "Expected hex bytes at offset.", isRequired: true),
                RivetToolParameter(name: "replacementHex", type: "string", description: "Fixed-size replacement hex bytes.", isRequired: true),
                RivetToolParameter(name: "label", type: "string", description: "Patch entry label.", isRequired: false),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional SHA-256 digest guard.", isRequired: false)
            ],
            resultSchemaSummary: "BinaryPatchReceipt JSON (scratchFileURL, backupFileURL, originalSHA256, patchedSHA256)"
        ),
        RivetToolDefinition(
            name: "workbench.patch_restore",
            domain: "workbench",
            summary: "Restores a patched scratch binary from its immutable .rivet_backup and verifies byte-identical SHA-256.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "scratchPath", type: "string", description: "Workspace-relative path to patched scratch file.", isRequired: true),
                RivetToolParameter(name: "backupPath", type: "string", description: "Workspace-relative path to .rivet_backup file.", isRequired: true),
                RivetToolParameter(name: "originalSHA256", type: "string", description: "Expected original SHA-256 hex digest.", isRequired: true)
            ],
            resultSchemaSummary: "{ restoredSHA256, isByteIdentical }"
        ),
        RivetToolDefinition(
            name: "workbench.build_preflight",
            domain: "workbench",
            summary: "Evaluates SDK, target triple, platform compatibility, and local/remote toolchain prerequisites without faking compilation.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "targetKind", type: "string", description: "Build target kind.", isRequired: true, enumValues: ["swiftUIApp", "staticLibrary", "dynamicLibrary", "framework", "linuxCLI"]),
                RivetToolParameter(name: "sdkName", type: "string", description: "Requested SDK name.", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Target CPU architecture (e.g. arm64).", isRequired: true),
                RivetToolParameter(name: "targetTriple", type: "string", description: "Target triple (e.g. arm64-apple-ios27.0).", isRequired: true),
                RivetToolParameter(name: "minimumOS", type: "string", description: "Minimum OS version (e.g. 27.0).", isRequired: false),
                RivetToolParameter(name: "configuration", type: "string", description: "Build configuration.", isRequired: false, enumValues: ["debug", "release"]),
                RivetToolParameter(name: "executionLocation", type: "string", description: "Requested execution backend.", isRequired: false, enumValues: ["localNative", "linuxGuest", "remoteRunner"])
            ],
            resultSchemaSummary: "BuildRunResult JSON with distinct compile/link/package/sign/launch/test stage receipts"
        ),

        // Environment & Terminal domain (2)
        RivetToolDefinition(
            name: "environment.plan",
            domain: "environment",
            summary: "Selects the smallest compatible execution backend with storage budget and blocker transparency.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "requirement", type: "string", description: "Task capability requirement.", isRequired: true, enumValues: ["staticMetadataAnalysis", "linuxTooling", "appleTargetBuild", "firmwareMetadataComparison"]),
                RivetToolParameter(name: "packages", type: "string", description: "Comma-separated Linux package names (for linuxTooling).", isRequired: false),
                RivetToolParameter(name: "requiresNetwork", type: "boolean", description: "Whether task requires network access.", isRequired: false),
                RivetToolParameter(name: "availableDiskBytes", type: "integer", description: "Available disk bytes for budget check.", isRequired: false)
            ],
            resultSchemaSummary: "EnvironmentPlanDecision JSON (selectedBackend, oneSentenceRationale, estimatedPeakBytes, blockers)"
        ),
        RivetToolDefinition(
            name: "terminal.run_agent_command",
            domain: "terminal",
            summary: "Runs a workspace-scoped command inside an isolated agent terminal session (never interactive user sessions).",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "command", type: "string", description: "Workspace shell command to execute.", isRequired: true),
                RivetToolParameter(name: "sessionID", type: "string", description: "Optional isolated agent session ID.", isRequired: false),
                RivetToolParameter(name: "unfamiliarScript", type: "boolean", description: "Marks unfamiliar project script requiring Build-mode review.", isRequired: false)
            ],
            resultSchemaSummary: "{ commandResult: TerminalCommandResult, stdoutTaint: TaintInspectionResult }"
        ),

        // Reports & Handoff domain (2)
        RivetToolDefinition(
            name: "report.export",
            domain: "report",
            summary: "Exports a reproducible report folder (report.md, evidence.jsonl, manifest.json) under Reports/.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "baselinePath", type: "string", description: "Workspace-relative path to baseline artifact.", isRequired: true),
                RivetToolParameter(name: "candidatePath", type: "string", description: "Optional workspace-relative path to candidate artifact.", isRequired: false),
                RivetToolParameter(name: "outputPath", type: "string", description: "Workspace-relative destination under Reports/ (default 'Reports/export').", isRequired: false)
            ],
            resultSchemaSummary: "{ directoryPath, markdownPath, evidenceJSONLPath, manifestPath, warningCount }"
        ),
        RivetToolDefinition(
            name: "report.vela_handoff",
            domain: "report",
            summary: "Packages an owned finished artifact with SHA256.txt and HANDOFF-SUMMARY.json (zero private keys) for explicit Files handoff to Vela.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "artifactPath", type: "string", description: "Workspace-relative path to finished artifact.", isRequired: true),
                RivetToolParameter(name: "summary", type: "string", description: "Concise build summary for handoff.", isRequired: true),
                RivetToolParameter(name: "outputPath", type: "string", description: "Workspace-relative export directory under Reports/.", isRequired: true),
                RivetToolParameter(name: "bundleIdentifier", type: "string", description: "Optional bundle identifier.", isRequired: false),
                RivetToolParameter(name: "version", type: "string", description: "Optional short version string.", isRequired: false),
                RivetToolParameter(name: "buildNumber", type: "string", description: "Optional build number.", isRequired: false)
            ],
            resultSchemaSummary: "{ directoryPath, artifactCopyPath, summaryPath, sha256Path, sha256, containsPrivateKeys }"
        )
    ]
}
