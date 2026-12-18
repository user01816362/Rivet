import CryptoKit
import Foundation

/// Visual appearance used as part of the syntax-highlight cache key so theme changes
/// recompute highlights without restarting streaming sessions.
public enum CodeAppearance: String, Codable, Hashable, Sendable {
    case light
    case dark
}

/// Semantic token categories produced by `SyntaxHighlightCache`.
public enum SyntaxTokenKind: String, Codable, Hashable, Sendable {
    case plain
    case keyword
    case typeName
    case string
    case comment
    case number
    case attribute
    case directive
    case diffAdded
    case diffRemoved
    case diffHeader
}

/// A single contiguous span of highlighted source text.
public struct SyntaxTokenSpan: Codable, Hashable, Sendable {
    public let text: String
    public let kind: SyntaxTokenKind

    public init(text: String, kind: SyntaxTokenKind) {
        self.text = text
        self.kind = kind
    }
}

/// Cache key combining normalized language, appearance, and SHA-256 content digest.
public struct SyntaxHighlightKey: Codable, Hashable, Sendable {
    public let language: String
    public let appearance: CodeAppearance
    public let contentHash: String

    public init(language: String, appearance: CodeAppearance, contentHash: String) {
        self.language = language
        self.appearance = appearance
        self.contentHash = contentHash
    }
}

/// Result of a syntax highlighting pass, including explicit fallback metadata.
public struct SyntaxHighlightResult: Codable, Hashable, Sendable {
    public let key: SyntaxHighlightKey
    public let spans: [SyntaxTokenSpan]
    public let usedPlainTextFallback: Bool
    public let fallbackReason: String?

    public init(
        key: SyntaxHighlightKey,
        spans: [SyntaxTokenSpan],
        usedPlainTextFallback: Bool,
        fallbackReason: String? = nil
    ) {
        self.key = key
        self.spans = spans
        self.usedPlainTextFallback = usedPlainTextFallback
        self.fallbackReason = fallbackReason
    }
}

/// Cancellable off-main-thread syntax highlighter with bounded LRU-style cache keyed by
/// `(language, appearance, contentHash)`.
public actor SyntaxHighlightCache {
    /// Maximum UTF-8 byte size eligible for syntax highlighting (64 KiB); larger buffers fall back to plain text immediately.
    public static let maxHighlightByteCount: Int = 65_536

    private struct ActiveHighlightTask {
        let token: UInt64
        let task: Task<SyntaxHighlightResult, Error>
    }

    private let maxEntries: Int
    private var entries: [SyntaxHighlightKey: SyntaxHighlightResult] = [:]
    private var insertionOrder: [SyntaxHighlightKey] = []
    private var activeBlockTasks: [String: ActiveHighlightTask] = [:]
    private var nextTaskToken: UInt64 = 1

    public init(maxEntries: Int = 256) {
        self.maxEntries = max(1, maxEntries)
    }

    public var cachedCount: Int {
        entries.count
    }

    public func clearCache() {
        entries.removeAll()
        insertionOrder.removeAll()
    }

    public func cancelHighlight(forBlockID blockID: String) {
        activeBlockTasks[blockID]?.task.cancel()
        activeBlockTasks.removeValue(forKey: blockID)
    }

    /// Computes a stable SHA-256 hex digest for the source code.
    public static func contentHash(for code: String) -> String {
        let digest = SHA256.hash(data: Data(code.utf8))
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }

    /// Highlights `code` for `blockID`, cancelling any superseded in-flight highlight for the same block
    /// (such as a theme switch or updated streaming code block).
    public func highlight(
        blockID: String,
        code: String,
        language: String?,
        appearance: CodeAppearance
    ) async throws -> SyntaxHighlightResult {
        activeBlockTasks[blockID]?.task.cancel()

        let normalizedLanguage = SyntaxTokenizer.canonicalLanguage(for: language)
        let hash = Self.contentHash(for: code)
        let key = SyntaxHighlightKey(
            language: normalizedLanguage ?? (language?.lowercased() ?? "plain"),
            appearance: appearance,
            contentHash: hash
        )

        if let cached = entries[key] {
            activeBlockTasks.removeValue(forKey: blockID)
            return cached
        }

        let token = nextTaskToken
        nextTaskToken &+= 1
        let task = Task.detached(priority: .userInitiated) {
            try Self.computeResult(
                code: code,
                canonicalLanguage: normalizedLanguage,
                key: key
            )
        }
        activeBlockTasks[blockID] = ActiveHighlightTask(token: token, task: task)

        do {
            let result = try await task.value
            if activeBlockTasks[blockID]?.token == token {
                activeBlockTasks.removeValue(forKey: blockID)
            }
            store(result, for: key)
            return result
        } catch {
            if activeBlockTasks[blockID]?.token == token {
                activeBlockTasks.removeValue(forKey: blockID)
            }
            throw error
        }
    }

    /// Highlights `code` off the main thread without block-ID superseding.
    public func highlight(
        code: String,
        language: String?,
        appearance: CodeAppearance
    ) async throws -> SyntaxHighlightResult {
        let normalizedLanguage = SyntaxTokenizer.canonicalLanguage(for: language)
        let hash = Self.contentHash(for: code)
        let key = SyntaxHighlightKey(
            language: normalizedLanguage ?? (language?.lowercased() ?? "plain"),
            appearance: appearance,
            contentHash: hash
        )

        if let cached = entries[key] {
            return cached
        }

        let result = try await Task.detached(priority: .userInitiated) {
            try Self.computeResult(
                code: code,
                canonicalLanguage: normalizedLanguage,
                key: key
            )
        }.value
        store(result, for: key)
        return result
    }

    private func store(_ result: SyntaxHighlightResult, for key: SyntaxHighlightKey) {
        if entries[key] == nil {
            insertionOrder.append(key)
        }
        entries[key] = result
        while entries.count > maxEntries, !insertionOrder.isEmpty {
            let oldest = insertionOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    private nonisolated static func computeResult(
        code: String,
        canonicalLanguage: String?,
        key: SyntaxHighlightKey
    ) throws -> SyntaxHighlightResult {
        try Task.checkCancellation()

        if code.isEmpty {
            return SyntaxHighlightResult(
                key: key,
                spans: [],
                usedPlainTextFallback: false
            )
        }

        if code.utf8.count > maxHighlightByteCount {
            return SyntaxHighlightResult(
                key: key,
                spans: [SyntaxTokenSpan(text: code, kind: .plain)],
                usedPlainTextFallback: true,
                fallbackReason: "Code block exceeds \(maxHighlightByteCount)-byte highlight limit."
            )
        }

        guard let canonicalLanguage else {
            return SyntaxHighlightResult(
                key: key,
                spans: [SyntaxTokenSpan(text: code, kind: .plain)],
                usedPlainTextFallback: true,
                fallbackReason: "Language is unsupported; displaying plain text."
            )
        }

        let spans = try SyntaxTokenizer.tokenize(code: code, canonicalLanguage: canonicalLanguage)
        return SyntaxHighlightResult(
            key: key,
            spans: spans,
            usedPlainTextFallback: false
        )
    }
}
