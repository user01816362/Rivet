import Foundation
import RivetCore

/// A single table or view entry returned by `analysis.sqlite_query` (`action == "tables"`).
public struct SQLiteTableEntry: Codable, Hashable, Sendable {
    public let name: String
    public let type: String

    public init(name: String, type: String) {
        self.name = name
        self.type = type
    }
}

/// A single DDL schema object returned by `analysis.sqlite_query` (`action == "schema"`).
public struct SQLiteSchemaEntry: Codable, Hashable, Sendable {
    public let name: String
    public let type: String
    public let sql: String

    public init(name: String, type: String, sql: String) {
        self.name = name
        self.type = type
        self.sql = sql
    }
}

/// Bounded result returned by `analysis.sqlite_query` (`action == "query"`).
public struct SQLiteQueryResult: Codable, Hashable, Sendable {
    public let relativePath: String
    public let columns: [String]
    public let rows: [[String]]
    public let rowCount: Int
    public let truncated: Bool
    public let taintInspection: TaintInspectionResult

    public init(
        relativePath: String,
        columns: [String],
        rows: [[String]],
        rowCount: Int,
        truncated: Bool,
        taintInspection: TaintInspectionResult
    ) {
        self.relativePath = relativePath
        self.columns = columns
        self.rows = rows
        self.rowCount = rowCount
        self.truncated = truncated
        self.taintInspection = taintInspection
    }
}

extension SQLiteReadOnlyInspector {
    private static let allowedLeadingKeywords: Set<String> = ["SELECT", "PRAGMA", "EXPLAIN"]

    private static let forbiddenKeywords: Set<String> = [
        "INSERT", "UPDATE", "DELETE", "DROP", "ALTER", "CREATE", "REPLACE",
        "ATTACH", "DETACH", "VACUUM", "REINDEX", "BEGIN", "COMMIT",
        "ROLLBACK", "SAVEPOINT", "RELEASE", "TRIGGER", "LOAD_EXTENSION"
    ]

    private static let allowedReadOnlyPragmas: Set<String> = [
        "TABLE_INFO", "TABLE_XINFO", "TABLE_LIST", "INDEX_LIST", "INDEX_INFO",
        "INDEX_XINFO", "FOREIGN_KEY_LIST", "DATABASE_LIST", "USER_VERSION",
        "SCHEMA_VERSION", "PAGE_COUNT", "PAGE_SIZE", "ENCODING", "INTEGRITY_CHECK",
        "QUICK_CHECK", "COMPILE_OPTIONS", "COLLATION_LIST", "FUNCTION_LIST"
    ]

    /// Validates that `sql` is a single strictly read-only `SELECT`, `PRAGMA`, or `EXPLAIN`
    /// statement containing no semicolons, SQL comments, or DDL/DML keywords.
    public static func validateReadOnlySQL(_ rawSQL: String) throws -> String {
        let trimmed = rawSQL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "SQL query must be non-empty."
            )
        }
        guard !trimmed.utf8.contains(0) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "SQL query contains invalid NUL bytes."
            )
        }

        let outsideLiteral = stripSingleQuotedLiterals(trimmed)

        if outsideLiteral.contains(";") {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "Rejected SQL statement: semicolons and multi-statement queries are forbidden in read-only mode."
            )
        }
        if outsideLiteral.contains("--") || outsideLiteral.contains("/*") || outsideLiteral.contains("*/") {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "Rejected SQL statement: SQL comments are not permitted in read-only queries."
            )
        }

        let tokens = extractWordTokens(from: outsideLiteral)
        guard let first = tokens.first else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "Could not identify leading SQL keyword."
            )
        }

        guard allowedLeadingKeywords.contains(first) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "Rejected SQL statement starting with '\(first)': only SELECT, PRAGMA, and EXPLAIN are permitted."
            )
        }

        for token in tokens where forbiddenKeywords.contains(token) {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "Rejected SQL statement containing forbidden DDL/DML keyword '\(token)'."
            )
        }

        if first == "PRAGMA" {
            if outsideLiteral.contains("=") {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "analysis.sqlite_query",
                    reason: "Rejected mutating PRAGMA assignment ('=') in read-only mode."
                )
            }
            guard tokens.count >= 2, allowedReadOnlyPragmas.contains(tokens[1]) else {
                let name = tokens.count >= 2 ? tokens[1] : "(missing)"
                throw RivetAgentError.invalidToolArguments(
                    toolName: "analysis.sqlite_query",
                    reason: "PRAGMA '\(name)' is not in the read-only inspection allowlist."
                )
            }
        }

        return trimmed
    }

    private static func stripSingleQuotedLiterals(_ sql: String) -> String {
        var out = ""
        out.reserveCapacity(sql.count)
        var inSingleQuote = false
        let chars = Array(sql)
        var idx = 0
        while idx < chars.count {
            let c = chars[idx]
            if inSingleQuote {
                if c == "'" {
                    if idx + 1 < chars.count && chars[idx + 1] == "'" {
                        idx += 2
                        continue
                    }
                    inSingleQuote = false
                }
                idx += 1
            } else {
                if c == "'" {
                    inSingleQuote = true
                    out.append(" ")
                } else {
                    out.append(c)
                }
                idx += 1
            }
        }
        return out
    }

    private static func extractWordTokens(from sql: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for scalar in sql.unicodeScalars {
            let v = scalar.value
            let isWord = (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x5F
            if isWord {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current.uppercased())
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current.uppercased())
        }
        return tokens
    }
}
