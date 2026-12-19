import Foundation
import RivetChat

/// Bounded `@MainActor` memoization cache for parsed Markdown blocks keyed by message identifier,
/// avoiding redundant reparsing while scrolling chat transcripts or receiving incremental updates.
@MainActor
public final class MarkdownBlockMemoCache {
    public struct Entry: Equatable, Sendable {
        public let revision: Int
        public let source: String
        public let blocks: [MarkdownBlock]

        public init(revision: Int, source: String, blocks: [MarkdownBlock]) {
            self.revision = revision
            self.source = source
            self.blocks = blocks
        }
    }

    private let maxEntries: Int
    private var entriesByID: [String: Entry] = [:]
    private var insertionOrder: [String] = []

    public init(maxEntries: Int = 128) {
        self.maxEntries = max(1, maxEntries)
    }

    /// Returns cached `[MarkdownBlock]` when both `revision` and `source` match,
    /// otherwise parses `source` with `StreamingMarkdownParser` and caches the result.
    public func blocks(
        for messageID: String,
        source: String,
        revision: Int = 0
    ) -> [MarkdownBlock] {
        if let existing = entriesByID[messageID],
           existing.revision == revision,
           existing.source == source {
            return existing.blocks
        }

        let parsed = StreamingMarkdownParser.parse(source)
        store(parsed, for: messageID, source: source, revision: revision)
        return parsed
    }

    /// Stores pre-parsed blocks (for example from an incremental streaming accumulator).
    public func store(
        _ blocks: [MarkdownBlock],
        for messageID: String,
        source: String,
        revision: Int = 0
    ) {
        if entriesByID[messageID] == nil {
            insertionOrder.append(messageID)
        }
        entriesByID[messageID] = Entry(revision: revision, source: source, blocks: blocks)
        trimIfNeeded()
    }

    /// Removes the cached entry for `messageID`.
    public func invalidate(messageID: String) {
        entriesByID.removeValue(forKey: messageID)
        insertionOrder.removeAll { $0 == messageID }
    }

    /// Clears all cached entries.
    public func clear() {
        entriesByID.removeAll(keepingCapacity: false)
        insertionOrder.removeAll(keepingCapacity: false)
    }

    private func trimIfNeeded() {
        while insertionOrder.count > maxEntries {
            let evicted = insertionOrder.removeFirst()
            entriesByID.removeValue(forKey: evicted)
        }
    }
}
