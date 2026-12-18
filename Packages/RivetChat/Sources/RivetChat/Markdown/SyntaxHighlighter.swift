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

/// Thread-safe one-shot release guard preventing double-decrement of coalesced waiter counts.
private final class WaiterReleaseLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false

    func tryAcquireRelease() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if released { return false }
        released = true
        return true
    }
}

/// Cancellable off-main-thread syntax highlighter with true LRU entry & byte-budget eviction,
/// plain-text fallback bypass (never pins huge raw strings in heap), and in-flight request coalescing.
public actor SyntaxHighlightCache {
    /// Maximum UTF-8 byte size eligible for syntax highlighting (64 KiB); larger buffers fall back to plain text immediately.
    public static let maxHighlightByteCount: Int = 65_536

    /// Default total cached UTF-8 byte budget across all stored highlight entries (8 MiB).
    public static let defaultMaxTotalBytes: Int = 8 * 1024 * 1024

    private struct ActiveBlockTask {
        let token: UInt64
        let task: Task<SyntaxHighlightResult, Error>
    }

    private struct InFlightEntry {
        let id: UInt64
        let task: Task<SyntaxHighlightResult, Error>
        var waiterCount: Int
    }

    private let maxEntries: Int
    public let maxTotalBytes: Int

    private var entries: [SyntaxHighlightKey: SyntaxHighlightResult] = [:]
    private var entryBytes: [SyntaxHighlightKey: Int] = [:]
    private var lruOrder: [SyntaxHighlightKey] = []
    private var currentTotalBytes: Int = 0

    private var activeBlockTasks: [String: ActiveBlockTask] = [:]
    private var inFlightByKey: [SyntaxHighlightKey: InFlightEntry] = [:]
    private var nextTaskToken: UInt64 = 1

    public init(
        maxEntries: Int = 256,
        maxTotalBytes: Int = SyntaxHighlightCache.defaultMaxTotalBytes
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxTotalBytes = max(1, maxTotalBytes)
    }

    public var cachedCount: Int {
        entries.count
    }

    public var cachedByteCount: Int {
        currentTotalBytes
    }

    public func clearCache() {
        entries.removeAll()
        entryBytes.removeAll()
        lruOrder.removeAll()
        currentTotalBytes = 0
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
    /// (such as a theme switch or updated streaming code block) while coalescing identical concurrent keys.
    public func highlight(
        blockID: String,
        code: String,
        language: String?,
        appearance: CodeAppearance
    ) async throws -> SyntaxHighlightResult {
        activeBlockTasks[blockID]?.task.cancel()

        let normalizedLanguage = SyntaxTokenizer.canonicalLanguage(for: language)
        let key = makeKey(code: code, language: language, normalizedLanguage: normalizedLanguage, appearance: appearance)

        if let cached = entries[key] {
            activeBlockTasks.removeValue(forKey: blockID)
            touchLRU(key)
            return cached
        }

        let token = allocateToken()
        let blockTask = Task<SyntaxHighlightResult, Error> {
            try await self.coalescedHighlight(
                code: code,
                canonicalLanguage: normalizedLanguage,
                key: key
            )
        }
        activeBlockTasks[blockID] = ActiveBlockTask(token: token, task: blockTask)

        do {
            let result = try await blockTask.value
            if activeBlockTasks[blockID]?.token == token {
                activeBlockTasks.removeValue(forKey: blockID)
            }
            return result
        } catch {
            if activeBlockTasks[blockID]?.token == token {
                activeBlockTasks.removeValue(forKey: blockID)
            }
            throw error
        }
    }

    /// Highlights `code` off the main thread without block-ID superseding, coalescing identical concurrent keys.
    public func highlight(
        code: String,
        language: String?,
        appearance: CodeAppearance
    ) async throws -> SyntaxHighlightResult {
        let normalizedLanguage = SyntaxTokenizer.canonicalLanguage(for: language)
        let key = makeKey(code: code, language: language, normalizedLanguage: normalizedLanguage, appearance: appearance)

        if let cached = entries[key] {
            touchLRU(key)
            return cached
        }

        return try await coalescedHighlight(
            code: code,
            canonicalLanguage: normalizedLanguage,
            key: key
        )
    }

    // MARK: - Coalescing & True LRU Storage

    private func coalescedHighlight(
        code: String,
        canonicalLanguage: String?,
        key: SyntaxHighlightKey
    ) async throws -> SyntaxHighlightResult {
        if let cached = entries[key] {
            touchLRU(key)
            return cached
        }

        // Fast-path plain-text fallbacks (>64 KiB or unsupported language) without caching or coalescing heap buffers.
        if code.utf8.count > Self.maxHighlightByteCount || (canonicalLanguage == nil && !code.isEmpty) {
            return try Self.computeResult(code: code, canonicalLanguage: canonicalLanguage, key: key)
        }

        let sharedID: UInt64
        let sharedTask: Task<SyntaxHighlightResult, Error>
        if var existing = inFlightByKey[key] {
            existing.waiterCount += 1
            inFlightByKey[key] = existing
            sharedID = existing.id
            sharedTask = existing.task
        } else {
            let newID = allocateToken()
            let detached = Task.detached(priority: .userInitiated) {
                try Self.computeResult(
                    code: code,
                    canonicalLanguage: canonicalLanguage,
                    key: key
                )
            }
            inFlightByKey[key] = InFlightEntry(id: newID, task: detached, waiterCount: 1)
            sharedID = newID
            sharedTask = detached
        }

        let latch = WaiterReleaseLatch()
        return try await withTaskCancellationHandler {
            do {
                let result = try await sharedTask.value
                if latch.tryAcquireRelease() {
                    completeWaiter(for: key, inFlightID: sharedID, result: result)
                }
                try Task.checkCancellation()
                return result
            } catch {
                if latch.tryAcquireRelease() {
                    cancelWaiter(for: key, inFlightID: sharedID)
                }
                throw error
            }
        } onCancel: {
            if latch.tryAcquireRelease() {
                Task { await self.cancelWaiter(for: key, inFlightID: sharedID) }
            }
        }
    }

    private func completeWaiter(
        for key: SyntaxHighlightKey,
        inFlightID: UInt64,
        result: SyntaxHighlightResult
    ) {
        if inFlightByKey[key]?.id == inFlightID {
            inFlightByKey.removeValue(forKey: key)
        }
        store(result, for: key)
    }

    private func cancelWaiter(for key: SyntaxHighlightKey, inFlightID: UInt64) {
        guard var entry = inFlightByKey[key], entry.id == inFlightID else { return }
        entry.waiterCount -= 1
        if entry.waiterCount <= 0 {
            inFlightByKey.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlightByKey[key] = entry
        }
    }

    private func store(_ result: SyntaxHighlightResult, for key: SyntaxHighlightKey) {
        // Never cache plain-text fallback results (prevents multi-MiB raw strings from pinning heap).
        guard !result.usedPlainTextFallback else { return }

        let byteCost = Self.estimatedByteCost(of: result)
        guard byteCost <= maxTotalBytes else { return }

        if let previousBytes = entryBytes[key] {
            currentTotalBytes = max(0, currentTotalBytes - previousBytes)
        }
        entries[key] = result
        entryBytes[key] = byteCost
        currentTotalBytes += byteCost
        touchLRU(key)

        while (entries.count > maxEntries || currentTotalBytes > maxTotalBytes), !lruOrder.isEmpty {
            let oldest = lruOrder.removeFirst()
            entries.removeValue(forKey: oldest)
            if let evictedBytes = entryBytes.removeValue(forKey: oldest) {
                currentTotalBytes = max(0, currentTotalBytes - evictedBytes)
            }
        }
    }

    private func touchLRU(_ key: SyntaxHighlightKey) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func allocateToken() -> UInt64 {
        let token = nextTaskToken
        nextTaskToken &+= 1
        return token
    }

    private func makeKey(
        code: String,
        language: String?,
        normalizedLanguage: String?,
        appearance: CodeAppearance
    ) -> SyntaxHighlightKey {
        SyntaxHighlightKey(
            language: normalizedLanguage ?? (language?.lowercased() ?? "plain"),
            appearance: appearance,
            contentHash: Self.contentHash(for: code)
        )
    }

    private static func estimatedByteCost(of result: SyntaxHighlightResult) -> Int {
        var bytes = 0
        for span in result.spans {
            bytes += span.text.utf8.count
        }
        return max(1, bytes)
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
