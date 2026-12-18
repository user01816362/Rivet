import Foundation

/// A single line inside a unified diff preview hunk.
public struct DiffHunkLine: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case context
        case addition
        case deletion
    }

    public let id: String
    public let kind: Kind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String

    public init(
        id: String,
        kind: Kind,
        oldLineNumber: Int?,
        newLineNumber: Int?,
        text: String
    ) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
    }
}

/// Summary and bounded unified diff output for a single file comparison.
public struct FileDiffSummary: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let filePath: String
    public let addedLines: Int
    public let removedLines: Int
    public let hunkLines: [DiffHunkLine]
    public let unifiedText: String
    public let isTruncated: Bool

    public init(
        id: String,
        filePath: String,
        addedLines: Int,
        removedLines: Int,
        hunkLines: [DiffHunkLine],
        unifiedText: String,
        isTruncated: Bool
    ) {
        self.id = id
        self.filePath = filePath
        self.addedLines = addedLines
        self.removedLines = removedLines
        self.hunkLines = hunkLines
        self.unifiedText = unifiedText
        self.isTruncated = isTruncated
    }
}
