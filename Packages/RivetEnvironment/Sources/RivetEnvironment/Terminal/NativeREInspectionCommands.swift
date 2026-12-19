import Foundation
import RivetAnalysis
import RivetCore
import RivetWorkbench

/// Pure-Swift hex dump, property list, Swift/C++ demangling, local Git, and evidence
/// search commands backing Rivet's Native iOS RE CLI.
extension NativeRECommands {
    // MARK: - xxd / hexdump

    static func runXXD(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var offset: UInt64 = 0
        var length = 256
        var colorize = false
        var targetPath: String?

        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-s", idx + 1 < arguments.count, let parsed = parseOffset(arguments[idx + 1]) {
                offset = parsed
                idx += 2
            } else if (arg == "-n" || arg == "-l"), idx + 1 < arguments.count, let parsed = Int(arguments[idx + 1]), parsed > 0 {
                length = min(parsed, 16_384)
                idx += 2
            } else if arg == "--color" {
                colorize = true
                idx += 1
            } else if arg == "--no-color" {
                colorize = false
                idx += 1
            } else if !arg.hasPrefix("-") {
                targetPath = arg
                idx += 1
            } else {
                idx += 1
            }
        }

        let bytes: Data
        do {
            if let targetPath {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(targetPath, context: context)
                let reader = try BoundedFileReader(url: resolved.hostURL)
                bytes = try reader.readUpTo(offset: offset, maxCount: length)
            } else {
                let all = Data((stdin ?? "").utf8)
                let start = Int(min(offset, UInt64(all.count)))
                let end = min(start + length, all.count)
                bytes = Data(all[start..<end])
            }
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "xxd: \(error.localizedDescription)")
        }

        let normalized = Data(bytes)
        var lines: [String] = []
        var cursor = 0
        while cursor < normalized.count {
            let rowEnd = min(cursor + 16, normalized.count)
            let row = Array(normalized[cursor..<rowEnd])
            let addr = hex(offset + UInt64(cursor), width: 8)
            var hexCols = ""
            var asciiCols = ""
            for col in 0..<16 {
                if col < row.count {
                    let b = row[col]
                    let h = String(format: "%02x", b)
                    if colorize && b == 0 {
                        hexCols += "\u{1B}[90m\(h)\u{1B}[0m"
                    } else if colorize && b >= 0x20 && b <= 0x7E {
                        hexCols += "\u{1B}[32m\(h)\u{1B}[0m"
                    } else {
                        hexCols += h
                    }
                    asciiCols.append((b >= 0x20 && b <= 0x7E) ? Character(UnicodeScalar(b)) : ".")
                } else {
                    hexCols += "  "
                }
                if col % 2 == 1 { hexCols += " " }
            }
            let addrField = colorize ? "\u{1B}[36m\(addr)\u{1B}[0m" : addr
            lines.append("\(addrField): \(hexCols) \(asciiCols)")
            cursor += 16
        }
        return WorkspaceStageOutcome(exitCode: 0, stdout: lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n")
    }

    // MARK: - plist

    static func runPlist(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        guard let rawPath = arguments.first(where: { !$0.hasPrefix("-") }) else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "plist: usage: plist <path>")
        }
        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(rawPath, context: context)
            let reader = try BoundedFileReader(url: resolved.hostURL)
            let cap = Int(min(reader.fileSize, UInt64(4 * 1_048_576)))
            let data = try reader.readUpTo(offset: 0, maxCount: cap)
            let plistObject = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            let jsonSafe = convertPlistValueToJSON(plistObject)
            let jsonData = try JSONSerialization.data(
                withJSONObject: jsonSafe,
                options: [.prettyPrinted, .sortedKeys]
            )
            return WorkspaceStageOutcome(exitCode: 0, stdout: String(decoding: jsonData, as: UTF8.self) + "\n")
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "plist: \(error.localizedDescription)")
        }
    }

    // MARK: - swift-demangle

    static func runSwiftDemangle(
        arguments: [String],
        stdin: String?
    ) -> WorkspaceStageOutcome {
        let symbols: [String]
        if !arguments.isEmpty {
            symbols = arguments
        } else if let stdin, !stdin.isEmpty {
            symbols = stdin.split(whereSeparator: \.isNewline).map(String.init)
        } else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "swift-demangle: usage: swift-demangle <symbol...>")
        }
        let lines = symbols.map { SymbolDemangler.demangle($0) }
        return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    // MARK: - git

    static func runGit(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        guard let subcommand = arguments.first else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "git: usage: git <status|log|diff|branch>")
        }
        let repoRoot = locateGitRoot(context: context)
        let repo = RivetLocalGitRepository(rootURL: repoRoot)
        do {
            switch subcommand {
            case "status":
                let report = try repo.status()
                var lines = ["On branch \(report.currentBranch) (local-only)"]
                if report.isClean {
                    lines.append("nothing to commit, working tree clean")
                } else {
                    if !report.stagedEntries.isEmpty {
                        lines.append("Changes staged for commit:")
                        lines.append(contentsOf: report.stagedEntries.map { "  [\($0.kind.rawValue)] \($0.relativePath)" })
                    }
                    if !report.unstagedEntries.isEmpty {
                        lines.append("Changes not staged / untracked:")
                        lines.append(contentsOf: report.unstagedEntries.map { "  [\($0.kind.rawValue)] \($0.relativePath)" })
                    }
                }
                return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")

            case "log":
                let commits = try repo.log(limit: 20)
                if commits.isEmpty {
                    return WorkspaceStageOutcome(exitCode: 0, stdout: "(no commits yet)\n")
                }
                let lines = commits.map { "\($0.id.prefix(12)) [\($0.branch)] \($0.message) — \($0.author)" }
                return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")

            case "branch":
                let branches = try repo.branches()
                let lines = branches.map { ($0.isCurrent ? "* " : "  ") + $0.name }
                return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")

            case "diff":
                if let fileArg = arguments.dropFirst().first {
                    let summary = try repo.diffAgainstHEAD(relativePath: fileArg)
                    return WorkspaceStageOutcome(exitCode: 0, stdout: summary.unifiedText.isEmpty ? "" : summary.unifiedText + "\n")
                }
                let status = try repo.status()
                let changedPaths = Array(Set((status.stagedEntries + status.unstagedEntries).map(\.relativePath))).sorted()
                var diffs: [String] = []
                for path in changedPaths {
                    if let d = try? repo.diffAgainstHEAD(relativePath: path), !d.unifiedText.isEmpty {
                        diffs.append(d.unifiedText)
                    }
                }
                return WorkspaceStageOutcome(exitCode: 0, stdout: diffs.isEmpty ? "" : diffs.joined(separator: "\n") + "\n")

            default:
                return WorkspaceStageOutcome(exitCode: 2, stderr: "git: unsupported subcommand '\(subcommand)' (supported: status, log, diff, branch)")
            }
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "git: \(error.localizedDescription)")
        }
    }

    // MARK: - evidence

    static func runEvidence(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var scope: EvidenceScope?
        var limit = 25
        var terms: [String] = []
        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "--scope", idx + 1 < arguments.count {
                scope = EvidenceScope(rawValue: arguments[idx + 1].lowercased())
                idx += 2
            } else if arg == "--limit", idx + 1 < arguments.count, let parsed = Int(arguments[idx + 1]), parsed > 0 {
                limit = min(parsed, 200)
                idx += 2
            } else {
                terms.append(arg)
                idx += 1
            }
        }
        let queryText = terms.joined(separator: " ")
        let evidenceDir = context.workspaceRoot.appendingPathComponent("Evidence", isDirectory: true)
        guard FileManager.default.fileExists(atPath: evidenceDir.path) else {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "evidence: no Evidence/ index directory found in workspace")
        }

        let index = EvidenceSearchIndex(directoryURL: evidenceDir)
        do {
            let page = try index.search(EvidenceSearchQuery(text: queryText, scope: scope, limit: limit))
            if page.records.isEmpty {
                return WorkspaceStageOutcome(exitCode: 0, stdout: "0 matches for '\(queryText)'\n")
            }
            var lines = ["Found \(page.totalMatches) match(es) (showing \(page.records.count)):"]
            for rec in page.records {
                lines.append("[\(rec.scope.rawValue)] \(rec.title) — \(rec.coordinate.relativePath)")
            }
            return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "evidence: \(error.localizedDescription)")
        }
    }

    // MARK: - Private Helpers

    private static func convertPlistValueToJSON(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            return dict.mapValues(convertPlistValueToJSON)
        }
        if let arr = value as? [Any] {
            return arr.map(convertPlistValueToJSON)
        }
        if let date = value as? Date {
            return ISO8601DateFormatter().string(from: date)
        }
        if let data = value as? Data {
            return data.base64EncodedString()
        }
        if value is String || value is NSNumber || value is Bool {
            return value
        }
        return String(describing: value)
    }

    private static func locateGitRoot(context: WorkspaceCommandContext) -> URL {
        let fm = FileManager.default
        if let cwd = try? WorkspaceCommandEngine.resolveWorkspacePath(".", context: context).hostURL,
           fm.fileExists(atPath: cwd.appendingPathComponent(".git").path) {
            return cwd
        }
        let sourceDir = context.workspaceRoot.appendingPathComponent("Source", isDirectory: true)
        if fm.fileExists(atPath: sourceDir.appendingPathComponent(".git").path) {
            return sourceDir
        }
        return context.workspaceRoot
    }
}
