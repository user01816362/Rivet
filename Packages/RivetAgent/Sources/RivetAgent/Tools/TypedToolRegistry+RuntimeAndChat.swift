import Foundation

extension TypedToolRegistry {
    static let runtimeAndChatTools: [RivetToolDefinition] = [
        // Environment & Storage domain (7)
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
            name: "environment.inspect",
            domain: "environment",
            summary: "Inspects active environment leases, saved recipes, quarantined directories, curated ARM64 Linux images, and storage measurements.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ snapshot: EnvironmentLeasesSnapshot, curatedImages: [VerifiedLinuxImage], toolingPresets: [LinuxToolingRecipePreset] }"
        ),
        RivetToolDefinition(
            name: "environment.verify_image",
            domain: "environment",
            summary: "Streaming-verifies a Linux image archive against its pinned SHA-256 digest or curated catalog entry.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the Linux image archive.", isRequired: true),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional explicit 64-char SHA-256 hex digest.", isRequired: false),
                RivetToolParameter(name: "imageID", type: "string", description: "Optional curated LinuxImageCatalog image ID.", isRequired: false)
            ],
            resultSchemaSummary: "{ isVerified, sha256, byteCount, blockerReason }"
        ),
        RivetToolDefinition(
            name: "environment.provision_lease",
            domain: "environment",
            summary: "Registers and provisions a host-owned environment lease before creating task files.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "backend", type: "string", description: "Execution backend.", isRequired: true, enumValues: ["nativeIOSWorkspace", "disposableARM64Linux", "optionalRemoteRunner"]),
                RivetToolParameter(name: "baseImageDigest", type: "string", description: "Optional 64-char SHA-256 base image digest.", isRequired: false),
                RivetToolParameter(name: "retentionPolicy", type: "string", description: "Retention policy (default 'autoDeleteOS').", isRequired: false, enumValues: ["autoDeleteOS", "saveRecipe", "keepOffline", "keepUntil"]),
                RivetToolParameter(name: "keepUntilISO8601", type: "string", description: "ISO-8601 expiration timestamp for 'keepUntil'.", isRequired: false),
                RivetToolParameter(name: "expectedOutputs", type: "string", description: "Optional comma-separated expected output relative paths.", isRequired: false)
            ],
            resultSchemaSummary: "EnvironmentLeaseRecord JSON"
        ),
        RivetToolDefinition(
            name: "environment.update_lease_retention",
            domain: "environment",
            summary: "Updates the retention policy of an existing host-owned environment lease.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "leaseID", type: "string", description: "Environment lease identifier.", isRequired: true),
                RivetToolParameter(name: "retentionPolicy", type: "string", description: "Updated retention policy.", isRequired: true, enumValues: ["autoDeleteOS", "saveRecipe", "keepOffline", "keepUntil"]),
                RivetToolParameter(name: "keepUntilISO8601", type: "string", description: "ISO-8601 expiration timestamp for 'keepUntil'.", isRequired: false)
            ],
            resultSchemaSummary: "{ leaseID, retentionPolicy }"
        ),
        RivetToolDefinition(
            name: "environment.cleanup_lease",
            domain: "environment",
            summary: "Executes the crash-recoverable 6-step cleanup transaction for an environment lease.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "leaseID", type: "string", description: "Environment lease identifier.", isRequired: true),
                RivetToolParameter(name: "shutdownVerified", type: "boolean", description: "Whether clean guest shutdown was verified (default true).", isRequired: false)
            ],
            resultSchemaSummary: "CleanupTransactionReport JSON"
        ),
        RivetToolDefinition(
            name: "environment.reconcile",
            domain: "environment",
            summary: "Runs idempotent relaunch reconciliation, replaying deletion queues and quarantining unknown directories.",
            sideEffect: .environmentMutation,
            parameters: [],
            resultSchemaSummary: "ReconciliationReport JSON"
        ),

        // Isolated Agent Terminal domain (5)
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
        RivetToolDefinition(
            name: "terminal.list_agent_sessions",
            domain: "terminal",
            summary: "Lists active isolated agent terminal sessions only (never exposes interactive user terminal sessions).",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ sessions: [{ id, title, projectID, currentWorkingDirectory, isRunningCommand, lineCount }] }"
        ),
        RivetToolDefinition(
            name: "terminal.read_agent_scrollback",
            domain: "terminal",
            summary: "Reads bounded scrollback or search hits from an isolated agent terminal session, wrapped with UntrustedInputTaintGuard.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "sessionID", type: "string", description: "Isolated agent session ID.", isRequired: true),
                RivetToolParameter(name: "query", type: "string", description: "Optional scrollback search query.", isRequired: false),
                RivetToolParameter(name: "tailLines", type: "integer", description: "Maximum trailing scrollback lines (1..500, default 100).", isRequired: false)
            ],
            resultSchemaSummary: "{ sessionID, lineCount, content, taintInspection }"
        ),
        RivetToolDefinition(
            name: "terminal.interrupt_agent_session",
            domain: "terminal",
            summary: "Cooperatively interrupts an active command inside an isolated agent terminal session.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "sessionID", type: "string", description: "Isolated agent session ID.", isRequired: true)
            ],
            resultSchemaSummary: "{ sessionID, interrupted }"
        ),
        RivetToolDefinition(
            name: "terminal.close_agent_session",
            domain: "terminal",
            summary: "Closes an isolated agent terminal session and cancels any running command inside it.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "sessionID", type: "string", description: "Isolated agent session ID.", isRequired: true)
            ],
            resultSchemaSummary: "{ sessionID, closed }"
        ),

        // Chat, Tasks, MCP & Reports domain (16)
        RivetToolDefinition(
            name: "chat.get_state",
            domain: "chat",
            summary: "Reads current chat provider, deployment, Store 3 token usage, retained context, and attachment list.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "ChatContextSnapshot JSON"
        ),
        RivetToolDefinition(
            name: "chat.search_transcript",
            domain: "chat",
            summary: "Searches Store 1 local conversation transcript across optional turn ranges.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "query", type: "string", description: "Literal search query text.", isRequired: true),
                RivetToolParameter(name: "turnStart", type: "integer", description: "Optional inclusive start turn index.", isRequired: false),
                RivetToolParameter(name: "turnEnd", type: "integer", description: "Optional inclusive end turn index.", isRequired: false)
            ],
            resultSchemaSummary: "{ query, hits: [TranscriptSearchHit] }"
        ),
        RivetToolDefinition(
            name: "chat.record_journal_fact",
            domain: "chat",
            summary: "Records a structured non-permission fact or evidence receipt into Store 2 Task Journal.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "category", type: "string", description: "Task fact category.", isRequired: true, enumValues: ["goal", "constraint", "userCorrection", "verifiedState", "evidenceReceipt", "unresolvedQuestion"]),
                RivetToolParameter(name: "summary", type: "string", description: "Concise fact summary.", isRequired: true),
                RivetToolParameter(name: "evidenceIDs", type: "string", description: "Optional comma-separated evidence digest/ID anchors.", isRequired: false)
            ],
            resultSchemaSummary: "TaskFactRecord JSON"
        ),
        RivetToolDefinition(
            name: "chat.manage_attachments",
            domain: "chat",
            summary: "Attaches, detaches, clears workspace file paths, or sets a focused context excerpt for the active chat composer.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "action", type: "string", description: "Attachment action.", isRequired: true, enumValues: ["attach", "detach", "clear", "setExcerpt"]),
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path (for attach/detach).", isRequired: false),
                RivetToolParameter(name: "excerpt", type: "string", description: "Selected text excerpt (for setExcerpt).", isRequired: false)
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "chat.export_redacted_transcript",
            domain: "chat",
            summary: "Exports the active conversation transcript as Markdown scrubbed through SecretRedactor.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ markdown, redactionApplied: true }"
        ),
        RivetToolDefinition(
            name: "chat.branch_or_reset",
            domain: "chat",
            summary: "Branches the active conversation from a prior message ID or starts a fresh thread (preserving project files).",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "action", type: "string", description: "Conversation action.", isRequired: true, enumValues: ["branch", "reset"]),
                RivetToolParameter(name: "messageID", type: "string", description: "Prior message ID when action == 'branch'.", isRequired: false)
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "task.list",
            domain: "task",
            summary: "Lists persisted DurableAgentTask records for the active project newest first.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ count, tasks: [DurableAgentTask] }"
        ),
        RivetToolDefinition(
            name: "task.inspect",
            domain: "task",
            summary: "Loads full status, authorization scope summary, and step receipts for a persisted task ID.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "taskID", type: "string", description: "Durable task identifier.", isRequired: true)
            ],
            resultSchemaSummary: "DurableAgentTask JSON"
        ),
        RivetToolDefinition(
            name: "task.branch_from_checkpoint",
            domain: "task",
            summary: "Creates a new durable task branch anchored to a recorded checkpoint without expanding authorization scope.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "taskID", type: "string", description: "Source durable task identifier.", isRequired: true),
                RivetToolParameter(name: "atStepIndex", type: "integer", description: "Step index through which verified steps are carried.", isRequired: true),
                RivetToolParameter(name: "newGoal", type: "string", description: "Goal prompt for the branched task.", isRequired: true),
                RivetToolParameter(name: "checkpointID", type: "string", description: "Optional explicit checkpoint ID override.", isRequired: false)
            ],
            resultSchemaSummary: "DurableAgentTask JSON"
        ),
        RivetToolDefinition(
            name: "task.stop_generation",
            domain: "task",
            summary: "Halts model text streaming for a durable task while preserving running deterministic background job steps.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "taskID", type: "string", description: "Durable task identifier.", isRequired: true)
            ],
            resultSchemaSummary: "StopGenerationReceipt JSON"
        ),
        RivetToolDefinition(
            name: "task.stop_job",
            domain: "task",
            summary: "Cancels active deterministic job steps, preserves verified receipts, and releases task reservations.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "taskID", type: "string", description: "Durable task identifier.", isRequired: true)
            ],
            resultSchemaSummary: "StopJobReceipt JSON"
        ),
        RivetToolDefinition(
            name: "mcp.get_status",
            domain: "mcp",
            summary: "Reads the current status and loopback connection count of the opt-in MCP 2026-07-28 policy bridge.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "MCPBridgeStatusSnapshot JSON"
        ),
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
            name: "report.list",
            domain: "report",
            summary: "Lists exported reproducible reports and Vela handoff packages under Reports/.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ count, reports: [{ relativePath, hasManifest, hasMarkdown, hasHandoffSummary }] }"
        ),
        RivetToolDefinition(
            name: "report.read_manifest",
            domain: "report",
            summary: "Reads and returns a report manifest.json or HANDOFF-SUMMARY.json inside Reports/ or Evidence/.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative report folder or manifest JSON path.", isRequired: true)
            ],
            resultSchemaSummary: "{ relativePath, manifestJSON }"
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
