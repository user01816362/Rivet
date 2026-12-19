import Foundation

extension TypedToolRegistry {
    static let metaAndAppTools: [RivetToolDefinition] = [
        // Meta discovery domain (2)
        RivetToolDefinition(
            name: "meta.discover_tools",
            domain: "meta",
            summary: "Lists registered Rivet tools filtered by domain, side-effect class, or keyword query.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "domain", type: "string", description: "Optional tool domain filter (meta, agent, app, project, artifact, analysis, docs, workbench, environment, terminal, chat, task, mcp, report).", isRequired: false),
                RivetToolParameter(name: "query", type: "string", description: "Optional keyword substring matched against tool names and summaries.", isRequired: false),
                RivetToolParameter(name: "sideEffect", type: "string", description: "Optional ToolSideEffectClass filter.", isRequired: false, enumValues: ["readOnly", "uiNavigation", "workspaceMutation", "environmentMutation", "networkAccess", "externalUpload", "sensitiveData", "irreversibleAction"])
            ],
            resultSchemaSummary: "{ totalCount, tools: [{ name, wireName, domain, sideEffect, summary, requiredParameters }] }"
        ),
        RivetToolDefinition(
            name: "meta.get_tool_schema",
            domain: "meta",
            summary: "Returns the complete typed parameter schema and side-effect contract for a specific tool.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "toolName", type: "string", description: "Canonical dotted name or '__' wire name of the tool.", isRequired: true)
            ],
            resultSchemaSummary: "RivetToolDefinition JSON with wireName"
        ),

        // App navigation domain (6)
        RivetToolDefinition(
            name: "app.get_state",
            domain: "app",
            summary: "Reads live Rivet UI navigation state, active inspector, appearance, mode, and MCP bridge status.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "AppStateSnapshot JSON"
        ),
        RivetToolDefinition(
            name: "app.select_segment",
            domain: "app",
            summary: "Switches the top-level Rivet workspace segment between Chat, Files, and Results.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "segment", type: "string", description: "Target workspace segment.", isRequired: true, enumValues: ["chat", "files", "results"])
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "app.open_inspector",
            domain: "app",
            summary: "Opens a specific live inspector panel (Mach-O, Comparison, Hex/Patch, Code Editor, Build/SDK, Environment, Terminal, Report).",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "kind", type: "string", description: "Inspector panel kind.", isRequired: true, enumValues: ["comparison", "machO", "hexPatch", "codeEditor", "buildAndSDK", "environment", "terminal", "report"]),
                RivetToolParameter(name: "target", type: "string", description: "Optional target digest, relativePath, or reportID.", isRequired: false)
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "app.present_sheet",
            domain: "app",
            summary: "Presents or dismisses a workspace modal sheet (Activity Center, Settings, Report Export, Retained Context, Provider Setup).",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "sheet", type: "string", description: "Modal sheet identifier or 'dismiss' to close.", isRequired: false, enumValues: ["activityCenter", "settings", "reportExport", "retainedContext", "providerSetup", "dismiss"])
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "app.open_deep_link",
            domain: "app",
            summary: "Routes a validated 'rivet://' internal navigation deep link inside the host app.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "url", type: "string", description: "Internal rivet:// deep link URL.", isRequired: true)
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "app.set_appearance",
            domain: "app",
            summary: "Sets the host app color appearance theme (System, Light, or Dark).",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "appearance", type: "string", description: "Desired appearance theme.", isRequired: true, enumValues: ["system", "light", "dark"])
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),

        // Interactive Agent Clarification domain (1)
        RivetToolDefinition(
            name: "agent.ask_user",
            domain: "agent",
            summary: "Pauses the active turn to ask the user 1–4 structured clarification questions with optional multiple-choice options and free-text input.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "title", type: "string", description: "Optional short title for the clarification card (default 'Clarification Needed').", isRequired: false),
                RivetToolParameter(name: "questionsJSON", type: "string", description: "JSON array of 1–4 question objects: [{\"id\":\"q1\",\"prompt\":\"...\",\"options\":[\"A\",\"B\"],\"allowsMultipleSelection\":false,\"allowsFreeText\":true}].", isRequired: true)
            ],
            resultSchemaSummary: "{ status, request: AgentClarificationRequest, response?: AgentClarificationResponse }"
        )
    ]

    static let projectTools: [RivetToolDefinition] = [
        // Projects & Workspace domain (15)
        RivetToolDefinition(
            name: "project.list",
            domain: "project",
            summary: "Lists all persisted Rivet projects along with the currently active project ID.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ activeProjectID, projects: [ProjectDescriptor] }"
        ),
        RivetToolDefinition(
            name: "project.overview",
            domain: "project",
            summary: "Returns the active project descriptor, immutable Originals/, pinned findings, comparison status, and file count.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "ProjectOverviewSnapshot JSON"
        ),
        RivetToolDefinition(
            name: "project.select",
            domain: "project",
            summary: "Switches the active Rivet workspace to another persisted project by ID.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "projectID", type: "string", description: "Safe identifier of the project to select.", isRequired: true)
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "project.create",
            domain: "project",
            summary: "Creates a new 8-folder Rivet project workspace and selects it.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "name", type: "string", description: "Human-readable project name.", isRequired: true)
            ],
            resultSchemaSummary: "ProjectDescriptor JSON"
        ),
        RivetToolDefinition(
            name: "project.bootstrap_atlas",
            domain: "project",
            summary: "Bootstraps the deterministic owned Atlas Build 48/49 + Source/ acceptance workspace.",
            sideEffect: .workspaceMutation,
            parameters: [],
            resultSchemaSummary: "ProjectDescriptor JSON"
        ),
        RivetToolDefinition(
            name: "project.import_artifact",
            domain: "project",
            summary: "SHA-256 fingerprints and imports a workspace file into read-only immutable Originals/<sha256>/.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "sourcePath", type: "string", description: "Workspace-relative path to the source artifact to import.", isRequired: true),
                RivetToolParameter(name: "label", type: "string", description: "Optional label (e.g. 'Baseline' or 'Candidate').", isRequired: false)
            ],
            resultSchemaSummary: "OriginalArtifactRecord JSON"
        ),
        RivetToolDefinition(
            name: "project.set_comparison_targets",
            domain: "project",
            summary: "Selects the active baseline and/or candidate original digests for side-by-side build comparisons.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "baselineDigest", type: "string", description: "Optional 64-char SHA-256 baseline digest.", isRequired: false),
                RivetToolParameter(name: "candidateDigest", type: "string", description: "Optional 64-char SHA-256 candidate digest.", isRequired: false)
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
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
        RivetToolDefinition(
            name: "project.mkdir_or_move",
            domain: "project",
            summary: "Creates a directory or moves a file/directory safely inside working folders (strictly forbids Originals/).",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "action", type: "string", description: "Operation to perform.", isRequired: true, enumValues: ["mkdir", "move"]),
                RivetToolParameter(name: "relativePath", type: "string", description: "Directory path for 'mkdir'.", isRequired: false),
                RivetToolParameter(name: "sourcePath", type: "string", description: "Source path for 'move'.", isRequired: false),
                RivetToolParameter(name: "destinationPath", type: "string", description: "Destination path for 'move'.", isRequired: false)
            ],
            resultSchemaSummary: "{ action, targetPath, sourcePath }"
        ),
        RivetToolDefinition(
            name: "project.delete_file",
            domain: "project",
            summary: "Deletes a working file or subdirectory safely inside writable workspace folders (never Originals/ or root folders).",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to remove.", isRequired: true)
            ],
            resultSchemaSummary: "{ deletedPath }"
        ),
        RivetToolDefinition(
            name: "project.pin_finding",
            domain: "project",
            summary: "Pins an observed finding with an optional EvidenceCoordinate into the project's Results board.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "title", type: "string", description: "Short finding title.", isRequired: true),
                RivetToolParameter(name: "summary", type: "string", description: "Observed finding explanation.", isRequired: true),
                RivetToolParameter(name: "artifactDigest", type: "string", description: "Optional 64-char artifact SHA-256 digest.", isRequired: false),
                RivetToolParameter(name: "relativePath", type: "string", description: "Optional evidence relative path.", isRequired: false),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional slice architecture.", isRequired: false),
                RivetToolParameter(name: "fileOffset", type: "integer", description: "Optional file byte offset.", isRequired: false),
                RivetToolParameter(name: "virtualAddress", type: "integer", description: "Optional virtual address.", isRequired: false),
                RivetToolParameter(name: "sourceLine", type: "integer", description: "Optional source line number.", isRequired: false)
            ],
            resultSchemaSummary: "PinnedFindingSnapshot JSON"
        ),
        RivetToolDefinition(
            name: "project.unpin_finding",
            domain: "project",
            summary: "Removes a pinned finding by ID from the active project's Results board.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "findingID", type: "string", description: "Identifier of the pinned finding to remove.", isRequired: true)
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "project.update_retention",
            domain: "project",
            summary: "Updates the project's default environment retention policy preference.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "retentionPolicy", type: "string", description: "Default retention policy identifier.", isRequired: true, enumValues: ["autoDeleteOS", "saveRecipe", "keepOffline", "keepUntil"])
            ],
            resultSchemaSummary: "AppActionReceipt JSON"
        ),
        RivetToolDefinition(
            name: "project.notes",
            domain: "project",
            summary: "Reads, writes, appends, or clears persistent Markdown investigation notes at Notes/agent-notes.md inside the active project workspace.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "action", type: "string", description: "Notes operation to execute.", isRequired: true, enumValues: ["read", "write", "append", "clear"]),
                RivetToolParameter(name: "content", type: "string", description: "Markdown content required for 'write' and 'append' actions (max 64 KB).", isRequired: false)
            ],
            resultSchemaSummary: "{ action, relativePath, exists, byteCount, sha256, content, taintInspection }"
        )
    ]
}
