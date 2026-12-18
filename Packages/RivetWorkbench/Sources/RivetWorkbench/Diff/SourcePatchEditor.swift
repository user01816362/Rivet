import Darwin
import Foundation
import RivetCore

/// A deterministic, exact-match text replacement applied by `SourcePatchEditor`.
public struct SourceTextEdit: Codable, Hashable, Sendable {
    public let oldText: String
    public let newText: String
    public let replaceAll: Bool

    public init(oldText: String, newText: String, replaceAll: Bool = false) {
        self.oldText = oldText
        self.newText = newText
        self.replaceAll = replaceAll
    }
}

/// Structured errors thrown by `SourcePatchEditor` without mutating the target file on disk.
public enum SourcePatchError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case immutableOriginalsForbidden(path: String)
    case emptyEdits
    case staleFileDigest(expected: String, actual: String)
    case emptyOldText(editIndex: Int)
    case patternNotFound(editIndex: Int)
    case ambiguousMatch(editIndex: Int, matchCount: Int)
    case fileTooLarge(byteCount: UInt64, limit: Int)
    case invalidUTF8(path: String)
    case symlinkNotAllowed(path: String)
    case ioFailed(stage: String, reason: String)

    public var structured: RivetStructuredError {
        switch self {
        case .immutableOriginalsForbidden(let path):
            return RivetStructuredError(
                code: "workbench.source-patch.immutable-originals",
                stage: "source-patch-guard",
                message: "Cannot modify immutable Originals/ artifact at '\(path)'.",
                nextAction: "Copy the file into Source/ before applying edits."
            )
        case .emptyEdits:
            return RivetStructuredError(
                code: "workbench.source-patch.empty-edits",
                stage: "source-patch-validate",
                message: "No source text edits were provided.",
                nextAction: "Supply at least one SourceTextEdit entry."
            )
        case .staleFileDigest(let expected, let actual):
            return RivetStructuredError(
                code: "workbench.source-patch.stale-digest",
                stage: "source-patch-validate",
                message: "Stale file rejected: expected SHA-256 \(expected) does not match current SHA-256 \(actual).",
                nextAction: "Re-read the file and regenerate edits against its latest contents."
            )
        case .emptyOldText(let editIndex):
            return RivetStructuredError(
                code: "workbench.source-patch.empty-old-text",
                stage: "source-patch-apply",
                message: "Edit #\(editIndex) specified an empty oldText match string.",
                nextAction: "Provide a non-empty exact match snippet for oldText."
            )
        case .patternNotFound(let editIndex):
            return RivetStructuredError(
                code: "workbench.source-patch.pattern-not-found",
                stage: "source-patch-apply",
                message: "Edit #\(editIndex) oldText was not found in the target file.",
                nextAction: "Refresh the file excerpt and ensure exact whitespace and line endings match."
            )
        case .ambiguousMatch(let editIndex, let matchCount):
            return RivetStructuredError(
                code: "workbench.source-patch.ambiguous-match",
                stage: "source-patch-apply",
                message: "Edit #\(editIndex) oldText matched \(matchCount) locations with replaceAll == false.",
                nextAction: "Include more surrounding context in oldText or set replaceAll = true."
            )
        case .fileTooLarge(let byteCount, let limit):
            return RivetStructuredError(
                code: "workbench.source-patch.file-too-large",
                stage: "source-patch-read",
                message: "Source file (\(byteCount) bytes) exceeds the \(limit)-byte surgical edit limit.",
                nextAction: "Edit smaller source files or split large generated assets."
            )
        case .invalidUTF8(let path):
            return RivetStructuredError(
                code: "workbench.source-patch.invalid-utf8",
                stage: "source-patch-read",
                message: "Target file '\(path)' is not valid UTF-8 text.",
                nextAction: "Use ReversibleBinaryEditor for non-UTF-8 binary files."
            )
        case .symlinkNotAllowed(let path):
            return RivetStructuredError(
                code: "workbench.source-patch.symlink-rejected",
                stage: "source-patch-guard",
                message: "Refused to patch symbolic link at '\(path)'.",
                nextAction: "Target a regular source file inside the workspace."
            )
        case .ioFailed(let stage, let reason):
            return RivetStructuredError(
                code: "workbench.source-patch.io-failed",
                stage: stage,
                message: "Source patch I/O failed during \(stage): \(reason).",
                nextAction: "Check file permissions and available disk space."
            )
        }
    }

    public var errorDescription: String? { structured.message }
    public var recoverySuggestion: String? { structured.nextAction }
}

/// Surgical, SHA-256-guarded UTF-8 source patcher enforcing `SafePath` workspace containment,
/// immutable `Originals/` protection, unambiguous match validation, atomic writes, and unified diffs.
public enum SourcePatchEditor {
    /// Maximum UTF-8 source file size eligible for in-memory surgical patching (8 MiB).
    public static let maxEditableFileBytes: Int = 8 * 1024 * 1024

    /// Applies `edits` atomically to `fileURL` strictly inside `workspaceRoot`.
    /// Refuses stale SHA-256 digests, missing or ambiguous `oldText`, symlinks, and `Originals/`.
    public static func applyEdits(
        to fileURL: URL,
        inside workspaceRoot: URL,
        expectedSHA256: String?,
        edits: [SourceTextEdit]
    ) throws -> (originalSHA256: String, updatedSHA256: String, appliedCount: Int, diff: FileDiffSummary) {
        guard !edits.isEmpty else {
            throw SourcePatchError.emptyEdits
        }

        let canonicalRoot = try SafePath.validateInsideRoot(workspaceRoot, root: workspaceRoot)
        let validatedURL = try SafePath.validateInsideRoot(fileURL, root: workspaceRoot)

        // Reject direct symlinks at the caller-supplied path before reading or replacing.
        var lstatInfo = stat()
        if fileURL.path.withCString({ Darwin.lstat($0, &lstatInfo) }) == 0,
           (lstatInfo.st_mode & S_IFMT) == S_IFLNK {
            throw SourcePatchError.symlinkNotAllowed(path: fileURL.path)
        }

        let relativePath = relativePathInsideRoot(candidate: validatedURL, root: canonicalRoot)
        if isInsideImmutableOriginals(relativePath: relativePath) {
            throw SourcePatchError.immutableOriginalsForbidden(path: relativePath)
        }

        let reader = try BoundedFileReader(url: validatedURL)
        guard reader.fileSize <= UInt64(maxEditableFileBytes) else {
            throw SourcePatchError.fileTooLarge(byteCount: reader.fileSize, limit: maxEditableFileBytes)
        }

        let originalSHA256 = try StreamingHasher.sha256Hex(ofFileAt: validatedURL)
        if let expected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expected.isEmpty,
           expected.lowercased() != originalSHA256.lowercased() {
            throw SourcePatchError.staleFileDigest(
                expected: expected.lowercased(),
                actual: originalSHA256
            )
        }

        let rawData = try reader.readData(offset: 0, count: Int(reader.fileSize))
        guard let originalText = String(data: rawData, encoding: .utf8) else {
            throw SourcePatchError.invalidUTF8(path: relativePath)
        }

        var workingText = originalText
        var totalApplied = 0

        for (index, edit) in edits.enumerated() {
            guard !edit.oldText.isEmpty else {
                throw SourcePatchError.emptyOldText(editIndex: index)
            }
            let ranges = findNonOverlappingRanges(of: edit.oldText, in: workingText)
            guard !ranges.isEmpty else {
                throw SourcePatchError.patternNotFound(editIndex: index)
            }
            if !edit.replaceAll && ranges.count > 1 {
                throw SourcePatchError.ambiguousMatch(editIndex: index, matchCount: ranges.count)
            }

            workingText = replaceRanges(ranges, in: workingText, with: edit.newText)
            totalApplied += ranges.count
        }

        do {
            try Data(workingText.utf8).write(to: validatedURL, options: [.atomic])
        } catch {
            throw SourcePatchError.ioFailed(stage: "source-patch-write", reason: error.localizedDescription)
        }

        let updatedSHA256 = try StreamingHasher.sha256Hex(ofFileAt: validatedURL)
        let diff = UnifiedDiffEngine.computeDiff(
            oldText: originalText,
            newText: workingText,
            filePath: relativePath.isEmpty ? validatedURL.lastPathComponent : relativePath
        )
        return (
            originalSHA256: originalSHA256,
            updatedSHA256: updatedSHA256,
            appliedCount: totalApplied,
            diff: diff
        )
    }

    // MARK: - Private Helpers

    private static func relativePathInsideRoot(candidate: URL, root: URL) -> String {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        if candidate.path.hasPrefix(rootPath) {
            return String(candidate.path.dropFirst(rootPath.count))
        }
        return candidate.lastPathComponent
    }

    private static func isInsideImmutableOriginals(relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        guard let first = components.first else { return false }
        return first.lowercased() == "originals"
    }

    private static func findNonOverlappingRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let found = haystack.range(of: needle, options: [.literal], range: searchStart..<haystack.endIndex) {
            ranges.append(found)
            searchStart = found.upperBound
        }
        return ranges
    }

    private static func replaceRanges(
        _ ranges: [Range<String.Index>],
        in source: String,
        with replacement: String
    ) -> String {
        var output = ""
        output.reserveCapacity(source.count)
        var cursor = source.startIndex
        for range in ranges {
            output.append(contentsOf: source[cursor..<range.lowerBound])
            output.append(replacement)
            cursor = range.upperBound
        }
        output.append(contentsOf: source[cursor..<source.endIndex])
        return output
    }
}
