import Foundation

/// Categorizes indexed evidence entries for scoped search and UI filtering.
public enum EvidenceScope: String, CaseIterable, Codable, Hashable, Sendable {
    case symbol
    case string
    case section
    case dependency
    case entitlement
    case resource
    case plist
    case localization
}

/// Single searchable evidence item persisted to `all.jsonl` and indexed in SQLite FTS5.
public struct EvidenceRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let scope: EvidenceScope
    public let title: String
    public let body: String
    public let coordinate: EvidenceCoordinate

    public init(
        id: String,
        scope: EvidenceScope,
        title: String,
        body: String,
        coordinate: EvidenceCoordinate
    ) {
        self.id = id
        self.scope = scope
        self.title = title
        self.body = body
        self.coordinate = coordinate
    }
}

/// Paginated, filterable search request against `EvidenceSearchIndex`.
public struct EvidenceSearchQuery: Equatable, Hashable, Sendable {
    public let text: String
    public let scope: EvidenceScope?
    public let architecture: String?
    public let limit: Int
    public let offset: Int

    public init(
        text: String = "",
        scope: EvidenceScope? = nil,
        architecture: String? = nil,
        limit: Int = 50,
        offset: Int = 0
    ) {
        self.text = text
        self.scope = scope
        self.architecture = architecture
        self.limit = max(1, min(limit, 1_000))
        self.offset = max(0, offset)
    }
}

/// Paginated search response indicating total hits and whether JSONL fallback was used.
public struct EvidenceSearchPage: Equatable, Hashable, Sendable {
    public let records: [EvidenceRecord]
    public let totalMatches: Int
    public let usedJSONLFallback: Bool

    public init(
        records: [EvidenceRecord],
        totalMatches: Int,
        usedJSONLFallback: Bool
    ) {
        self.records = records
        self.totalMatches = totalMatches
        self.usedJSONLFallback = usedJSONLFallback
    }
}

/// Sanitizes arbitrary user/symbol queries into safe SQLite FTS5 `unicode61` match expressions.
public enum FTS5QuerySanitizer {
    /// Extracts Unicode alphanumeric tokens matching `unicode61` tokenization,
    /// safely quotes each token so FTS5 operators (`AND`, `OR`, `NOT`, `NEAR`, `:`, `$`, `*`)
    /// never trigger SQLite syntax errors, and appends prefix matching (`*`).
    public static func sanitize(_ rawQuery: String) -> String {
        let tokens = extractTokens(from: rawQuery)
        guard !tokens.isEmpty else { return "" }
        return tokens
            .map { token in
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
            .joined(separator: " AND ")
    }

    /// Extracts normalized alphanumeric tokens shared by both FTS5 sanitization and JSONL fallback.
    public static func extractTokens(from rawQuery: String) -> [String] {
        var tokens: [String] = []
        var current = String()

        for scalar in rawQuery.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}
