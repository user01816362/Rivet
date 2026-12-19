import Foundation
import RivetChat
import RivetCore
import RivetWorkbench

/// Builds isolated, non-thinking independent code & binary-patch review prompts from current
/// workspace `UnifiedDiffEngine` diffs and `BinaryPatchReceipt` records (redacted through
/// `SecretRedactor`), parses structured JSON findings cleanly with plain-text fallback, and
/// formats user-approved findings into an actionable follow-up fix prompt.
public struct FreshEyesReviewService: Sendable {
    public static let reviewSystemInstructions =
        "You are an independent, fresh-eyes senior iOS & Swift 6 reverse-engineering reviewer. "
        + "Review ONLY the provided redacted diffs and binary patch receipts for correctness, "
        + "memory/offset safety, concurrency bugs, edge cases, and unintended side effects. "
        + "Respond strictly with JSON matching: "
        + "{\"summary\": \"...\", \"findings\": [{\"severity\": \"critical|warning|suggestion\", "
        + "\"filePath\": \"...\", \"lineNumber\": 12, \"title\": \"...\", "
        + "\"explanation\": \"...\", \"suggestedFix\": \"...\"}]}. "
        + "If no issues exist, return an empty findings array."

    public init() {}

    /// Collects unified diffs for currently modified files in `Source/` using the local Git repo.
    public static func collectWorkspaceDiffs(
        workspace: ProjectWorkspaceLayout,
        repositoryRelativePath: String = "Source",
        maxFiles: Int = 25
    ) -> [FileDiffSummary] {
        guard let repoURL = try? SafePath.resolve(relativePath: repositoryRelativePath, inside: workspace.rootURL) else {
            return []
        }
        let repo = RivetLocalGitRepository(rootURL: repoURL)
        guard let status = try? repo.status() else {
            return []
        }

        var candidatePaths: [String] = []
        var seen: Set<String> = []
        for entry in status.stagedEntries + status.unstagedEntries {
            if seen.insert(entry.relativePath).inserted {
                candidatePaths.append(entry.relativePath)
            }
        }

        var diffs: [FileDiffSummary] = []
        for rel in candidatePaths.prefix(max(1, maxFiles)) {
            if let diff = try? repo.diffAgainstHEAD(relativePath: rel),
               diff.addedLines > 0 || diff.removedLines > 0 {
                diffs.append(diff)
            }
        }
        return diffs
    }

    /// Builds a redacted, bounded Fresh Eyes review prompt from `UnifiedDiffEngine` diffs
    /// and/or `BinaryPatchReceipt` records.
    public static func buildReviewPrompt(
        diffs: [FileDiffSummary],
        binaryPatchReceipts: [BinaryPatchReceipt] = [],
        projectNotes: String? = nil,
        maxPromptCharacters: Int = 24_000
    ) -> (prompt: String, reviewedFileCount: Int) {
        let cap = max(1_024, maxPromptCharacters)
        var sections: [String] = []
        var reviewedPaths: Set<String> = []

        sections.append("# Independent Fresh Eyes Review Request")
        sections.append("Review the following redacted workspace diffs and binary patch receipts. Return strictly JSON.")

        if let rawNotes = projectNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawNotes.isEmpty {
            let safeNotes = SecretRedactor.redact(String(rawNotes.prefix(2_000))).redacted
            sections.append("## Project Notes Context\n\(safeNotes)")
        }

        if !diffs.isEmpty {
            sections.append("## Source Diffs (\(diffs.count) file(s))")
            for diff in diffs {
                reviewedPaths.insert(diff.filePath)
                let safePath = SecretRedactor.redact(diff.filePath).redacted
                let safeUnified = SecretRedactor.redact(diff.unifiedText).redacted
                sections.append(
                    "### \(safePath) (+\(diff.addedLines) / -\(diff.removedLines))\n```diff\n\(safeUnified)\n```"
                )
            }
        }

        if !binaryPatchReceipts.isEmpty {
            sections.append("## Binary Patch Receipts (\(binaryPatchReceipts.count))")
            for receipt in binaryPatchReceipts {
                let name = receipt.scratchFileURL.lastPathComponent
                reviewedPaths.insert(name)
                var lines: [String] = [
                    "### \(SecretRedactor.redact(name).redacted)",
                    "- originalSHA256: \(receipt.originalSHA256)",
                    "- patchedSHA256: \(receipt.patchedSHA256)",
                    "- signatureInvalidated: \(receipt.signatureInvalidated)",
                    "- verifiedAfterWrite: \(receipt.verifiedAfterWrite)"
                ]
                for entry in receipt.appliedEntries {
                    let expectedHex = Data(entry.expectedBytes).map { String(format: "%02X", $0) }.joined(separator: " ")
                    let replacementHex = Data(entry.replacementBytes).map { String(format: "%02X", $0) }.joined(separator: " ")
                    let safeLabel = SecretRedactor.redact(entry.label).redacted
                    lines.append(
                        "- offset 0x\(String(entry.fileOffset, radix: 16)) (\(safeLabel)): \(expectedHex) -> \(replacementHex)"
                    )
                }
                sections.append(lines.joined(separator: "\n"))
            }
        }

        if diffs.isEmpty && binaryPatchReceipts.isEmpty {
            sections.append("No source diffs or binary patch receipts were provided.")
        }

        let joined = sections.joined(separator: "\n\n")
        if joined.count <= cap {
            return (joined, reviewedPaths.count)
        }
        let suffix = "\n\n...[review input truncated at \(cap) characters]"
        let bodyLimit = max(128, cap - suffix.count)
        return (String(joined.prefix(bodyLimit)) + suffix, reviewedPaths.count)
    }

    /// Creates an isolated, non-thinking, zero-tool `AgentTurnRequest` so Fresh Eyes never
    /// inherits main-thread confirmation bias or invokes mutating tools.
    public static func buildIsolatedRequest(
        diffs: [FileDiffSummary],
        binaryPatchReceipts: [BinaryPatchReceipt] = [],
        projectNotes: String? = nil,
        deployment: ModelDeploymentRecord,
        apiKey: String? = nil,
        uploadConfirmed: Bool = false
    ) -> (request: AgentTurnRequest, reviewedFileCount: Int) {
        let (prompt, fileCount) = buildReviewPrompt(
            diffs: diffs,
            binaryPatchReceipts: binaryPatchReceipts,
            projectNotes: projectNotes
        )
        let isolatedID = "fresh-eyes-\(UUID().uuidString.lowercased())"
        let request = AgentTurnRequest(
            prompt: prompt,
            aiEnabled: true,
            deployment: deployment,
            apiKey: apiKey,
            transcript: ChatTranscriptStore(conversationID: isolatedID),
            journal: TaskJournalStore(conversationID: isolatedID),
            systemInstructions: reviewSystemInstructions,
            reasoningEffort: .low,
            previousProvider: nil,
            uploadConfirmed: uploadConfirmed,
            maxToolTurns: 1,
            exposedToolNames: []
        )
        return (request, fileCount)
    }

    /// Parses a model response into a structured `FreshEyesReviewResult`.
    /// Accepts raw JSON objects (`{"summary", "findings"}`), fenced ```json blocks, bare
    /// JSON arrays of findings, or falls back gracefully to plain-text parsing.
    public static func parseResponse(
        _ rawText: String,
        reviewedFileCount: Int
    ) -> FreshEyesReviewResult {
        struct EnvelopeDTO: Decodable {
            let summary: String?
            let findings: [FreshEyesFinding]?
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return FreshEyesReviewResult(
                findings: [],
                summary: "Fresh Eyes review returned an empty response.",
                reviewedFileCount: reviewedFileCount
            )
        }

        let candidateJSON = extractJSONCandidate(from: trimmed)
        let decoder = JSONDecoder()

        if let data = candidateJSON.data(using: .utf8) {
            if let envelope = try? decoder.decode(EnvelopeDTO.self, from: data),
               let findings = envelope.findings {
                let summaryText = (envelope.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let fallbackSummary = findings.isEmpty
                    ? "No issues found across \(reviewedFileCount) reviewed file(s)."
                    : "Identified \(findings.count) finding(s) across \(reviewedFileCount) reviewed file(s)."
                return FreshEyesReviewResult(
                    findings: findings,
                    summary: summaryText.isEmpty ? fallbackSummary : summaryText,
                    reviewedFileCount: reviewedFileCount
                )
            }

            if let bareFindings = try? decoder.decode([FreshEyesFinding].self, from: data) {
                let summary = bareFindings.isEmpty
                    ? "No issues found across \(reviewedFileCount) reviewed file(s)."
                    : "Identified \(bareFindings.count) finding(s) across \(reviewedFileCount) reviewed file(s)."
                return FreshEyesReviewResult(
                    findings: bareFindings,
                    summary: summary,
                    reviewedFileCount: reviewedFileCount
                )
            }
        }

        // Graceful plain-text fallback: extract bulleted/numbered points if present, else a single note.
        let fallbackFindings = parsePlainTextFallback(trimmed)
        let firstLine = trimmed
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first
            .map(String.init) ?? "Completed plain-text Fresh Eyes review."
        return FreshEyesReviewResult(
            findings: fallbackFindings,
            summary: String(firstLine.prefix(240)),
            reviewedFileCount: reviewedFileCount
        )
    }

    /// Formats user-approved findings into a clear, actionable follow-up prompt for the main agent.
    public static func buildFixPrompt(selectedFindings: [FreshEyesFinding]) -> String {
        let approved = selectedFindings.filter(\.isSelected)
        let targets = approved.isEmpty ? selectedFindings : approved
        guard !targets.isEmpty else {
            return "No Fresh Eyes review findings were selected for fixing."
        }

        var lines: [String] = [
            "Please address the following user-approved Fresh Eyes review findings:",
            ""
        ]
        for (idx, finding) in targets.enumerated() {
            let location: String
            if let line = finding.lineNumber {
                location = "\(finding.filePath):\(line)"
            } else {
                location = finding.filePath
            }
            lines.append("\(idx + 1). [\(finding.severity.displayName.uppercased())] \(finding.title) (`\(location)`)")
            if !finding.explanation.isEmpty {
                lines.append("   - Why: \(finding.explanation)")
            }
            if let fix = finding.suggestedFix?.trimmingCharacters(in: .whitespacesAndNewlines), !fix.isEmpty {
                lines.append("   - Suggested fix: \(fix)")
            }
        }
        lines.append("")
        lines.append("Create a checkpoint before editing, apply minimal surgical fixes, and verify the resulting diff.")
        return lines.joined(separator: "\n")
    }

    /// Runs an isolated Fresh Eyes review turn using `orchestrator` and parses the response.
    public func runReview(
        diffs: [FileDiffSummary],
        binaryPatchReceipts: [BinaryPatchReceipt] = [],
        projectNotes: String? = nil,
        deployment: ModelDeploymentRecord,
        apiKey: String? = nil,
        uploadConfirmed: Bool = false,
        context: ToolExecutionContext,
        orchestrator: AgentTurnOrchestrator = AgentTurnOrchestrator(),
        cancellation: AgentTurnCancellationController = AgentTurnCancellationController()
    ) async -> FreshEyesReviewResult {
        let (request, fileCount) = Self.buildIsolatedRequest(
            diffs: diffs,
            binaryPatchReceipts: binaryPatchReceipts,
            projectNotes: projectNotes,
            deployment: deployment,
            apiKey: apiKey,
            uploadConfirmed: uploadConfirmed
        )
        let turnResult = await orchestrator.runTurn(
            request: request,
            context: context,
            cancellation: cancellation
        )
        return Self.parseResponse(turnResult.assistantText, reviewedFileCount: fileCount)
    }

    // MARK: - Private JSON & Fallback Parsers

    private static func extractJSONCandidate(from text: String) -> String {
        if let fenceStart = text.range(of: "```") {
            let afterFence = text[fenceStart.upperBound...]
            if let newlineIdx = afterFence.firstIndex(of: "\n") {
                let bodyStart = afterFence.index(after: newlineIdx)
                let remainder = afterFence[bodyStart...]
                if let fenceEnd = remainder.range(of: "```") {
                    return String(remainder[..<fenceEnd.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        let firstBrace = text.firstIndex(of: "{")
        let firstBracket = text.firstIndex(of: "[")
        let startIndex: String.Index?
        switch (firstBrace, firstBracket) {
        case (let b?, let a?): startIndex = min(b, a)
        case (let b?, nil): startIndex = b
        case (nil, let a?): startIndex = a
        case (nil, nil): startIndex = nil
        }

        if let start = startIndex {
            let opener = text[start]
            let closer: Character = (opener == "{") ? "}" : "]"
            if let end = text.lastIndex(of: closer), end >= start {
                return String(text[start...end])
            }
        }
        return text
    }

    private static func parsePlainTextFallback(_ text: String) -> [FreshEyesFinding] {
        let lower = text.lowercased()
        if lower.contains("no issues found")
            || (lower.contains("looks good") && !lower.contains("warning") && !lower.contains("critical")) {
            return []
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var findings: [FreshEyesFinding] = []
        for line in lines where line.hasPrefix("- ") || line.hasPrefix("* ") {
            let body = String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let severity: FreshEyesSeverity
            let lowerBody = body.lowercased()
            if lowerBody.contains("critical") || lowerBody.contains("crash") || lowerBody.contains("overflow") {
                severity = .critical
            } else if lowerBody.contains("warning") || lowerBody.contains("bug") || lowerBody.contains("unsafe") {
                severity = .warning
            } else {
                severity = .suggestion
            }
            findings.append(
                FreshEyesFinding(
                    severity: severity,
                    filePath: "workspace",
                    lineNumber: nil,
                    title: String(body.prefix(80)),
                    explanation: body,
                    suggestedFix: nil,
                    isSelected: severity != .suggestion
                )
            )
            if findings.count >= 20 { break }
        }

        if findings.isEmpty {
            findings.append(
                FreshEyesFinding(
                    severity: .suggestion,
                    filePath: "workspace",
                    lineNumber: nil,
                    title: "Unstructured Review Note",
                    explanation: String(text.prefix(1_000)),
                    suggestedFix: nil,
                    isSelected: false
                )
            )
        }
        return findings
    }
}
