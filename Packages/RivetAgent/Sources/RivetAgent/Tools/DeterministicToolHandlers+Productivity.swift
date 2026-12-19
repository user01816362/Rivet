import Foundation
import RivetAnalysis
import RivetCore

/// Manages persistent per-project markdown notes at `Notes/agent-notes.md` via `SafePath`.
public enum ProjectNotesStore {
    public static let relativePath = "Notes/agent-notes.md"
    public static let maxNotesBytes = 65_536

    /// Resolves `Notes/agent-notes.md` safely inside `layout.rootURL`.
    public static func notesURL(in layout: ProjectWorkspaceLayout) throws -> URL {
        try SafePath.resolve(relativePath: relativePath, inside: layout.rootURL)
    }

    /// Loads a bounded, `SecretRedactor`-scrubbed notes snippet for dynamic context injection.
    /// Returns `nil` if `Notes/agent-notes.md` does not exist or is blank.
    public static func loadProjectNotesSnippet(
        layout: ProjectWorkspaceLayout,
        maxCharacters: Int = 4_000
    ) -> String? {
        guard let url = try? notesURL(in: layout),
              FileManager.default.fileExists(atPath: url.path),
              let reader = try? BoundedFileReader(url: url),
              reader.fileSize > 0,
              let data = try? reader.readUpTo(offset: 0, maxCount: Int(min(UInt64(maxNotesBytes), reader.fileSize))) else {
            return nil
        }

        let raw = String(decoding: data, as: UTF8.self)
        let redacted = SecretRedactor.redact(raw).redacted
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !redacted.isEmpty else { return nil }

        let cap = max(128, maxCharacters)
        guard redacted.count > cap else { return redacted }
        let suffix = "\n...[notes truncated at \(cap) chars]"
        let bodyCap = max(32, cap - suffix.count)
        return String(redacted.prefix(bodyCap)) + suffix
    }
}

/// Top-level helper loading a bounded, redacted snippet from `Notes/agent-notes.md` for
/// dynamic prompt context injection.
public func loadProjectNotesSnippet(
    layout: ProjectWorkspaceLayout,
    maxCharacters: Int = 4_000
) -> String? {
    ProjectNotesStore.loadProjectNotesSnippet(layout: layout, maxCharacters: maxCharacters)
}

extension DeterministicToolExecutor {
    // MARK: - Domain Routers (`agent` and `docs`)

    func dispatchAgent(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "agent.ask_user":
            return try await handleAgentAskUser(arguments: arguments, context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    func dispatchDocs(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "docs.apple_lookup":
            return try await handleDocsAppleLookup(arguments: arguments, context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    // MARK: - 1. agent.ask_user

    func handleAgentAskUser(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct AnsweredPayload: Encodable {
            let status: String
            let request: AgentClarificationRequest
            let response: AgentClarificationResponse
        }
        struct PendingPayload: Encodable {
            let status: String
            let request: AgentClarificationRequest
            let message: String
        }

        let request = try AgentClarificationRequest.parse(
            title: arguments["title"],
            questionsJSON: arguments["questionsJSON"] ?? ""
        )

        if let clarificationHandler = context.requestClarification {
            let response = await clarificationHandler(request)
            let status = response.wasCancelled ? "cancelled" : "answered"
            let payload = AnsweredPayload(status: status, request: request, response: response)
            return ToolHandlerOutput(
                summary: response.formattedSummary(for: request),
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )
        }

        let pending = PendingPayload(
            status: "pending_user_input",
            request: request,
            message: "No interactive clarification UI callback is attached; returning structured pending questions."
        )
        return ToolHandlerOutput(
            summary: "Clarification pending for '\(request.title)' (\(request.questions.count) question(s)).",
            structuredJSON: try Self.encodeJSON(pending),
            evidenceCoordinates: []
        )
    }

    // MARK: - 2. docs.apple_lookup

    func handleDocsAppleLookup(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let rawPath = arguments["path"] ?? ""
        let maxBytes = Int(arguments["maxBytes"] ?? "") ?? AppleDocsLookupService.maxMarkdownBytes
        let result = try await AppleDocsLookupService.lookup(
            path: rawPath,
            networkOptOut: context.projectNetworkOptOut,
            maxBytes: maxBytes
        )
        return ToolHandlerOutput(
            summary: "Fetched Apple Developer docs for '\(result.title)' (\(result.byteCount) bytes\(result.truncated ? ", truncated" : "")).",
            structuredJSON: try Self.encodeJSON(result),
            evidenceCoordinates: []
        )
    }

    // MARK: - 3. project.notes

    func handleProjectNotes(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct NotesPayload: Encodable {
            let action: String
            let relativePath: String
            let exists: Bool
            let byteCount: Int
            let sha256: String
            let content: String
            let taintInspection: TaintInspectionResult
        }

        let action = (arguments["action"] ?? "read").lowercased()
        let notesURL = try ProjectNotesStore.notesURL(in: context.workspace)
        let fm = FileManager.default

        switch action {
        case "read":
            let content: String
            let exists = fm.fileExists(atPath: notesURL.path)
            if exists {
                let reader = try BoundedFileReader(url: notesURL)
                let data = try reader.readUpTo(
                    offset: 0,
                    maxCount: Int(min(UInt64(ProjectNotesStore.maxNotesBytes), reader.fileSize))
                )
                content = String(decoding: data, as: UTF8.self)
            } else {
                content = ""
            }
            let envelope = UntrustedInputTaintGuard.wrap(
                content,
                sourceKind: .importedFile,
                sourceLabel: ProjectNotesStore.relativePath
            )
            let digest = StreamingHasher.sha256Hex(of: Data(content.utf8))
            let payload = NotesPayload(
                action: "read",
                relativePath: ProjectNotesStore.relativePath,
                exists: exists,
                byteCount: content.utf8.count,
                sha256: digest,
                content: envelope.sanitizedContent,
                taintInspection: envelope.inspection
            )
            let summary = exists
                ? "Read project notes (\(content.utf8.count) bytes) from '\(ProjectNotesStore.relativePath)'."
                : "Project notes file '\(ProjectNotesStore.relativePath)' does not exist yet."
            return ToolHandlerOutput(
                summary: summary,
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )

        case "write", "append":
            guard let newContent = arguments["content"] else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "project.notes",
                    reason: "Parameter 'content' is required for action '\(action)'."
                )
            }
            let finalText: String
            if action == "append", fm.fileExists(atPath: notesURL.path) {
                let reader = try BoundedFileReader(url: notesURL)
                let existingData = try reader.readUpTo(
                    offset: 0,
                    maxCount: Int(min(UInt64(ProjectNotesStore.maxNotesBytes), reader.fileSize))
                )
                let existing = String(decoding: existingData, as: UTF8.self)
                if existing.isEmpty {
                    finalText = newContent
                } else if existing.hasSuffix("\n") || newContent.hasPrefix("\n") {
                    finalText = existing + newContent
                } else {
                    finalText = existing + "\n" + newContent
                }
            } else {
                finalText = newContent
            }

            let encodedBytes = Data(finalText.utf8)
            guard encodedBytes.count <= ProjectNotesStore.maxNotesBytes else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "project.notes",
                    reason: "Notes content exceeds \(ProjectNotesStore.maxNotesBytes)-byte workspace limit."
                )
            }

            try fm.createDirectory(at: notesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encodedBytes.write(to: notesURL, options: [.atomic])
            let digest = try StreamingHasher.sha256Hex(ofFileAt: notesURL)
            let envelope = UntrustedInputTaintGuard.wrap(
                finalText,
                sourceKind: .importedFile,
                sourceLabel: ProjectNotesStore.relativePath
            )
            let payload = NotesPayload(
                action: action,
                relativePath: ProjectNotesStore.relativePath,
                exists: true,
                byteCount: encodedBytes.count,
                sha256: digest,
                content: envelope.sanitizedContent,
                taintInspection: envelope.inspection
            )
            let coord = EvidenceCoordinate(
                artifactDigest: digest,
                relativePath: ProjectNotesStore.relativePath,
                sourceLine: 1,
                certainty: .observed
            )
            return ToolHandlerOutput(
                summary: "Updated '\(ProjectNotesStore.relativePath)' via '\(action)' (\(encodedBytes.count) bytes).",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: [coord]
            )

        case "clear":
            if fm.fileExists(atPath: notesURL.path) {
                try fm.removeItem(at: notesURL)
            }
            let payload = NotesPayload(
                action: "clear",
                relativePath: ProjectNotesStore.relativePath,
                exists: false,
                byteCount: 0,
                sha256: StreamingHasher.sha256Hex(of: Data()),
                content: "",
                taintInspection: .clean
            )
            return ToolHandlerOutput(
                summary: "Cleared project notes at '\(ProjectNotesStore.relativePath)'.",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )

        default:
            throw RivetAgentError.invalidToolArguments(
                toolName: "project.notes",
                reason: "Unsupported action '\(action)'; expected read, write, append, or clear."
            )
        }
    }

    // MARK: - 4. analysis.sqlite_query

    func handleAnalysisSQLiteQuery(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct TablesPayload: Encodable {
            let relativePath: String
            let count: Int
            let tables: [SQLiteTableEntry]
        }
        struct SchemaPayload: Encodable {
            let relativePath: String
            let tableFilter: String?
            let count: Int
            let entries: [SQLiteSchemaEntry]
        }

        let rel = arguments["relativePath"] ?? ""
        let action = (arguments["action"] ?? "tables").lowercased()
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let digest = (try? StreamingHasher.sha256Hex(ofFileAt: fileURL)) ?? ""
        let coord = EvidenceCoordinate(
            artifactDigest: digest,
            relativePath: rel,
            fileOffset: 0,
            certainty: .observed
        )

        switch action {
        case "tables":
            let tables = try SQLiteReadOnlyInspector.listTables(at: fileURL)
            let payload = TablesPayload(relativePath: rel, count: tables.count, tables: tables)
            return ToolHandlerOutput(
                summary: "Listed \(tables.count) table(s)/view(s) in '\(rel)' (read-only).",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: [coord]
            )

        case "schema":
            let tableFilter = arguments["table"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let entries = try SQLiteReadOnlyInspector.readSchema(at: fileURL, table: tableFilter)
            let payload = SchemaPayload(
                relativePath: rel,
                tableFilter: (tableFilter?.isEmpty == false) ? tableFilter : nil,
                count: entries.count,
                entries: entries
            )
            return ToolHandlerOutput(
                summary: "Read \(entries.count) schema entry(s) from '\(rel)' (read-only).",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: [coord]
            )

        case "query":
            guard let sql = arguments["sql"], !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "analysis.sqlite_query",
                    reason: "Parameter 'sql' is required when action == 'query'."
                )
            }
            let maxRows = Int(arguments["maxRows"] ?? "") ?? SQLiteReadOnlyInspector.defaultMaxRows
            let result = try SQLiteReadOnlyInspector.executeReadOnlyQuery(
                at: fileURL,
                relativePath: rel,
                sql: sql,
                maxRows: maxRows
            )
            return ToolHandlerOutput(
                summary: "Executed read-only SQLite query on '\(rel)': \(result.rowCount) row(s)\(result.truncated ? " (truncated)" : "").",
                structuredJSON: try Self.encodeJSON(result),
                evidenceCoordinates: [coord]
            )

        default:
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "Unsupported action '\(action)'; expected tables, schema, or query."
            )
        }
    }
}
