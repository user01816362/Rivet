import Darwin
import Foundation
import RivetAnalysis
import RivetCore

private struct WorkspaceEntryPayload: Encodable {
    let relativePath: String
    let isDirectory: Bool
    let byteSize: UInt64
}

extension DeterministicToolExecutor {
    func handleProjectListFiles(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct ListPayload: Encodable {
            let rootPath: String
            let entries: [WorkspaceEntryPayload]
            let truncated: Bool
        }

        let rel = arguments["relativePath"]?.isEmpty == false ? (arguments["relativePath"] ?? ".") : "."
        let maxEntries = min(500, max(1, Int(arguments["maxEntries"] ?? "") ?? 200))
        let targetURL = try resolveWorkspacePath(rel, in: context.workspace)

        var entries: [WorkspaceEntryPayload] = []
        var truncated = false
        collectWorkspaceEntries(
            directoryURL: targetURL,
            relativePrefix: rel == "." ? "" : rel,
            workspaceRoot: context.workspace.rootURL,
            maxEntries: maxEntries,
            entries: &entries,
            truncated: &truncated
        )

        let payload = ListPayload(rootPath: rel, entries: entries, truncated: truncated)
        let json = try Self.encodeJSON(payload)
        return ToolHandlerOutput(
            summary: "Listed \(entries.count) entry(s) under '\(rel)'\(truncated ? " (truncated)" : "").",
            structuredJSON: json,
            evidenceCoordinates: []
        )
    }

    func handleProjectReadFile(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct ReadPayload: Encodable {
            let relativePath: String
            let sha256: String
            let byteSize: UInt64
            let content: String
            let taintInspection: TaintInspectionResult
            let redactionCount: Int
        }

        let rel = arguments["relativePath"] ?? ""
        let offset = UInt64(arguments["offset"] ?? "") ?? 0
        let maxBytes = min(1_048_576, max(1, Int(arguments["maxBytes"] ?? "") ?? 65_536))
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let reader = try BoundedFileReader(url: fileURL)
        let data = try reader.readUpTo(offset: offset, maxCount: maxBytes)
        let sha256 = try StreamingHasher.sha256Hex(ofFileAt: fileURL)
        let rawText = String(decoding: data, as: UTF8.self)
        let envelope = UntrustedInputTaintGuard.wrap(
            rawText,
            sourceKind: .importedFile,
            sourceLabel: rel
        )

        let coord = EvidenceCoordinate(
            artifactDigest: sha256,
            relativePath: rel,
            fileOffset: offset,
            sourceLine: offset == 0 ? 1 : nil,
            certainty: .observed
        )
        let payload = ReadPayload(
            relativePath: rel,
            sha256: sha256,
            byteSize: reader.fileSize,
            content: envelope.sanitizedContent,
            taintInspection: envelope.inspection,
            redactionCount: envelope.redactionCount
        )
        let taintNote = envelope.inspection.containsInjectionSignal
            ? " [taint signals: \(envelope.inspection.matchedSignals.joined(separator: ", "))]"
            : ""
        return ToolHandlerOutput(
            summary: "Read \(data.count) bytes from '\(rel)'\(taintNote).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: [coord]
        )
    }

    func handleProjectSearch(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct MatchItem: Encodable {
            let relativePath: String
            let lineNumber: Int
            let snippet: String
        }
        struct SearchPayload: Encodable {
            let query: String
            let rootPath: String
            let matches: [MatchItem]
        }

        let query = arguments["query"] ?? ""
        let rel = arguments["relativePath"]?.isEmpty == false ? (arguments["relativePath"] ?? "Source") : "Source"
        let maxMatches = min(200, max(1, Int(arguments["maxMatches"] ?? "") ?? 50))
        let searchRoot = try resolveWorkspacePath(rel, in: context.workspace)

        var filePaths: [(relativePath: String, url: URL)] = []
        collectSearchableFiles(
            directoryURL: searchRoot,
            relativePrefix: rel == "." ? "" : rel,
            workspaceRoot: context.workspace.rootURL,
            into: &filePaths
        )

        var matches: [MatchItem] = []
        var coords: [EvidenceCoordinate] = []
        let needle = query.lowercased()

        for file in filePaths {
            if matches.count >= maxMatches { break }
            guard let reader = try? BoundedFileReader(url: file.url),
                  reader.fileSize <= 512 * 1024,
                  let data = try? reader.readUpTo(offset: 0, maxCount: Int(reader.fileSize)),
                  !data.contains(0) else {
                continue
            }
            let text = String(decoding: data, as: UTF8.self)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            var fileDigest: String?

            for (idx, line) in lines.enumerated() {
                if matches.count >= maxMatches { break }
                if line.lowercased().contains(needle) {
                    let digest = fileDigest ?? ((try? StreamingHasher.sha256Hex(ofFileAt: file.url)) ?? "")
                    fileDigest = digest
                    let snippet = SecretRedactor.redact(String(line.prefix(200))).redacted
                    matches.append(MatchItem(relativePath: file.relativePath, lineNumber: idx + 1, snippet: snippet))
                    coords.append(
                        EvidenceCoordinate(
                            artifactDigest: digest,
                            relativePath: file.relativePath,
                            sourceLine: idx + 1,
                            certainty: .observed
                        )
                    )
                }
            }
        }

        let payload = SearchPayload(query: query, rootPath: rel, matches: matches)
        return ToolHandlerOutput(
            summary: "Found \(matches.count) match(es) for '\(query)' under '\(rel)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: coords
        )
    }

    func handleProjectMkdirOrMove(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct OpPayload: Encodable {
            let action: String
            let sourcePath: String?
            let targetPath: String
        }
        let action = arguments["action"] ?? "mkdir"
        if action == "mkdir" {
            let rel = arguments["relativePath"] ?? ""
            guard !rel.isEmpty else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "project.mkdir_or_move",
                    reason: "'relativePath' is required for action 'mkdir'."
                )
            }
            let dirURL = try resolveWorkspacePath(rel, in: context.workspace)
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let payload = OpPayload(action: "mkdir", sourcePath: nil, targetPath: rel)
            return ToolHandlerOutput(
                summary: "Created directory '\(rel)'.",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )
        } else {
            let srcRel = arguments["sourcePath"] ?? ""
            let dstRel = arguments["destinationPath"] ?? ""
            guard !srcRel.isEmpty, !dstRel.isEmpty else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "project.mkdir_or_move",
                    reason: "'sourcePath' and 'destinationPath' are required for action 'move'."
                )
            }
            let srcURL = try resolveWorkspacePath(srcRel, in: context.workspace)
            let dstURL = try resolveWorkspacePath(dstRel, in: context.workspace)
            try FileManager.default.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: srcURL, to: dstURL)
            let payload = OpPayload(action: "move", sourcePath: srcRel, targetPath: dstRel)
            return ToolHandlerOutput(
                summary: "Moved '\(srcRel)' to '\(dstRel)'.",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )
        }
    }

    func handleProjectDeleteFile(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct DeletePayload: Encodable { let deletedPath: String }
        let rel = arguments["relativePath"] ?? ""
        let normalized = PermissionPolicyEngine.normalizeRelativePath(rel)
        let protectedRoots = Set(WorkspaceFolder.allCases.map { $0.rawValue.lowercased() } + [".", "project.json"])
        guard !normalized.isEmpty, !protectedRoots.contains(normalized.lowercased()) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "project.delete_file",
                reason: "Cannot delete workspace root or canonical top-level folder '\(rel)'."
            )
        }
        let targetURL = try resolveWorkspacePath(rel, in: context.workspace)
        try FileManager.default.removeItem(at: targetURL)
        return ToolHandlerOutput(
            summary: "Deleted '\(rel)' from workspace.",
            structuredJSON: try Self.encodeJSON(DeletePayload(deletedPath: rel)),
            evidenceCoordinates: []
        )
    }

    // MARK: - Private Traversal Helpers

    private func collectWorkspaceEntries(
        directoryURL: URL,
        relativePrefix: String,
        workspaceRoot: URL,
        maxEntries: Int,
        entries: inout [WorkspaceEntryPayload],
        truncated: inout Bool
    ) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directoryURL.path, isDirectory: &isDir) else {
            return
        }
        if !isDir.boolValue {
            let size = (try? BoundedFileReader(url: directoryURL).fileSize) ?? 0
            entries.append(WorkspaceEntryPayload(relativePath: relativePrefix, isDirectory: false, byteSize: size))
            return
        }

        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []).sorted()
        for name in names where name != ".DS_Store" && SafePath.isSafeSingleComponent(name) {
            if entries.count >= maxEntries {
                truncated = true
                return
            }
            let childURL = directoryURL.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK {
                guard (try? SafePath.validateInsideRoot(childURL, root: workspaceRoot)) != nil else { continue }
            }
            let childRel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            if kind == S_IFDIR {
                entries.append(WorkspaceEntryPayload(relativePath: childRel, isDirectory: true, byteSize: 0))
                collectWorkspaceEntries(
                    directoryURL: childURL,
                    relativePrefix: childRel,
                    workspaceRoot: workspaceRoot,
                    maxEntries: maxEntries,
                    entries: &entries,
                    truncated: &truncated
                )
            } else if kind == S_IFREG {
                let size = st.st_size > 0 ? UInt64(st.st_size) : 0
                entries.append(WorkspaceEntryPayload(relativePath: childRel, isDirectory: false, byteSize: size))
            }
        }
    }

    private func collectSearchableFiles(
        directoryURL: URL,
        relativePrefix: String,
        workspaceRoot: URL,
        into files: inout [(relativePath: String, url: URL)]
    ) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directoryURL.path, isDirectory: &isDir) else {
            return
        }
        if !isDir.boolValue {
            files.append((relativePrefix, directoryURL))
            return
        }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []).sorted()
        for name in names where name != ".DS_Store" && SafePath.isSafeSingleComponent(name) {
            let childURL = directoryURL.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK {
                guard (try? SafePath.validateInsideRoot(childURL, root: workspaceRoot)) != nil else { continue }
            }
            let childRel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            if kind == S_IFDIR {
                collectSearchableFiles(
                    directoryURL: childURL,
                    relativePrefix: childRel,
                    workspaceRoot: workspaceRoot,
                    into: &files
                )
            } else if kind == S_IFREG {
                files.append((childRel, childURL))
            }
        }
    }
}
