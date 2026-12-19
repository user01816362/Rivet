import Foundation
import RivetCore
import SQLite3

/// Strictly read-only SQLite inspector for workspace `.sqlite`, `.sqlite3`, and `.db` files.
/// Opens databases exclusively with `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` and
/// `PRAGMA query_only = ON`, validates read-only statements lexically and via
/// `sqlite3_stmt_readonly`, and bounds row count, cell length, and BLOB hex previews.
public enum SQLiteReadOnlyInspector {
    public static let allowedExtensions: Set<String> = ["sqlite", "sqlite3", "db"]
    public static let defaultMaxRows = 50
    public static let hardMaxRows = 200
    public static let maxCellCharacters = 512
    public static let maxBlobPreviewBytes = 64

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Lists non-internal tables and views in a workspace SQLite database.
    public static func listTables(at url: URL) throws -> [SQLiteTableEntry] {
        let db = try openReadOnlyDatabase(at: url)
        defer { sqlite3_close(db) }

        let sql = "SELECT name, type FROM sqlite_master WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite_%' ORDER BY name LIMIT 500"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw sqliteFailure(db: db, stage: "tables-prepare")
        }
        defer { sqlite3_finalize(stmt) }

        var entries: [SQLiteTableEntry] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let name = columnString(stmt: stmt, index: 0)
                let type = columnString(stmt: stmt, index: 1)
                entries.append(SQLiteTableEntry(name: name, type: type))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw sqliteFailure(db: db, stage: "tables-step")
            }
        }
        return entries
    }

    /// Reads DDL schema definitions from `sqlite_master`, optionally filtered to a single table name.
    public static func readSchema(at url: URL, table: String? = nil) throws -> [SQLiteSchemaEntry] {
        let db = try openReadOnlyDatabase(at: url)
        defer { sqlite3_close(db) }

        let trimmedTable = table?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFilter = (trimmedTable?.isEmpty == false)
        let sql = hasFilter
            ? "SELECT name, type, sql FROM sqlite_master WHERE sql IS NOT NULL AND name = ?1 ORDER BY type, name LIMIT 200"
            : "SELECT name, type, sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY type, name LIMIT 200"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw sqliteFailure(db: db, stage: "schema-prepare")
        }
        defer { sqlite3_finalize(stmt) }

        if let tableFilter = trimmedTable, !tableFilter.isEmpty {
            let bindRC = tableFilter.withCString { cStr in
                sqlite3_bind_text(stmt, 1, cStr, -1, sqliteTransient)
            }
            guard bindRC == SQLITE_OK else {
                throw sqliteFailure(db: db, stage: "schema-bind")
            }
        }

        var entries: [SQLiteSchemaEntry] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let name = columnString(stmt: stmt, index: 0)
                let type = columnString(stmt: stmt, index: 1)
                let ddl = boundedCellString(columnString(stmt: stmt, index: 2), limit: 2_048)
                entries.append(SQLiteSchemaEntry(name: name, type: type, sql: ddl))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw sqliteFailure(db: db, stage: "schema-step")
            }
        }
        return entries
    }

    /// Executes a validated read-only SQL statement with bounded rows, cell length, and BLOB hex previews.
    public static func executeReadOnlyQuery(
        at url: URL,
        relativePath: String,
        sql rawSQL: String,
        maxRows: Int = defaultMaxRows
    ) throws -> SQLiteQueryResult {
        let validatedSQL = try validateReadOnlySQL(rawSQL)
        let rowCap = max(1, min(hardMaxRows, maxRows))

        let db = try openReadOnlyDatabase(at: url)
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        var tail: UnsafePointer<CChar>?
        let prepareRC = validatedSQL.withCString { cSQL in
            sqlite3_prepare_v2(db, cSQL, -1, &stmt, &tail)
        }
        guard prepareRC == SQLITE_OK, let stmt else {
            throw sqliteFailure(db: db, stage: "query-prepare")
        }
        defer { sqlite3_finalize(stmt) }

        if let tail {
            let remainder = String(cString: tail).trimmingCharacters(in: .whitespacesAndNewlines)
            if !remainder.isEmpty {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "analysis.sqlite_query",
                    reason: "Rejected trailing SQL text after primary statement."
                )
            }
        }

        guard sqlite3_stmt_readonly(stmt) != 0 else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "SQLite reported statement is not read-only; execution refused."
            )
        }

        let colCount = Int(sqlite3_column_count(stmt))
        var columns: [String] = []
        columns.reserveCapacity(max(0, colCount))
        for colIdx in 0..<colCount {
            if let cName = sqlite3_column_name(stmt, Int32(colIdx)) {
                columns.append(String(cString: cName))
            } else {
                columns.append("col_\(colIdx)")
            }
        }

        var rows: [[String]] = []
        var truncated = false
        var textAccumulator = ""

        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if rows.count >= rowCap {
                    truncated = true
                    break
                }
                var row: [String] = []
                row.reserveCapacity(max(0, colCount))
                for colIdx in 0..<colCount {
                    let formatted = formatCell(stmt: stmt, index: Int32(colIdx))
                    row.append(formatted)
                    if textAccumulator.count < 8_192 {
                        textAccumulator.append(formatted)
                        textAccumulator.append("\n")
                    }
                }
                rows.append(row)
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw sqliteFailure(db: db, stage: "query-step")
            }
        }

        let taint = UntrustedInputTaintGuard.inspect(textAccumulator)
        return SQLiteQueryResult(
            relativePath: relativePath,
            columns: columns,
            rows: rows,
            rowCount: rows.count,
            truncated: truncated,
            taintInspection: taint
        )
    }

    // MARK: - Private SQLite & Formatting Helpers

    private static func openReadOnlyDatabase(at url: URL) throws -> OpaquePointer {
        let ext = url.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "analysis.sqlite_query",
                reason: "Unsupported database extension '.\(ext)'; only .sqlite, .sqlite3, and .db files are allowed."
            )
        }

        // Verify regular readable file exists before opening (SQLITE_OPEN_READONLY never creates).
        _ = try BoundedFileReader(url: url)

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openRC = url.path.withCString { cPath in
            sqlite3_open_v2(cPath, &db, flags, nil)
        }
        guard openRC == SQLITE_OK, let db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite open failed (code \(openRC))"
            if let db { sqlite3_close(db) }
            throw RivetAgentError.workflowPrerequisiteFailed(
                stage: "sqlite-open",
                reason: "Failed to open '\(url.lastPathComponent)' read-only: \(message)",
                nextAction: "Verify the file is a valid readable SQLite 3 database."
            )
        }

        sqlite3_busy_timeout(db, 1_500)
        _ = sqlite3_exec(db, "PRAGMA query_only = ON;", nil, nil, nil)
        return db
    }

    private static func formatCell(stmt: OpaquePointer, index: Int32) -> String {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_NULL:
            return "NULL"
        case SQLITE_INTEGER:
            return String(sqlite3_column_int64(stmt, index))
        case SQLITE_FLOAT:
            let val = sqlite3_column_double(stmt, index)
            if val.isNaN { return "NaN" }
            if val.isInfinite { return val > 0 ? "Inf" : "-Inf" }
            return String(val)
        case SQLITE_BLOB:
            let totalBytes = max(0, Int(sqlite3_column_bytes(stmt, index)))
            guard totalBytes > 0, let rawPtr = sqlite3_column_blob(stmt, index) else {
                return "BLOB(0 bytes): 0x"
            }
            let previewLen = min(totalBytes, maxBlobPreviewBytes)
            let bytes = UnsafeRawBufferPointer(start: rawPtr, count: previewLen)
            let hex = bytes.map { String(format: "%02X", $0) }.joined()
            let suffix = totalBytes > previewLen ? "..." : ""
            return boundedCellString("BLOB(\(totalBytes) bytes): 0x\(hex)\(suffix)", limit: maxCellCharacters)
        default:
            return boundedCellString(columnString(stmt: stmt, index: index), limit: maxCellCharacters)
        }
    }

    private static func columnString(stmt: OpaquePointer, index: Int32) -> String {
        guard let cText = sqlite3_column_text(stmt, index) else { return "" }
        let byteLen = max(0, Int(sqlite3_column_bytes(stmt, index)))
        if byteLen == 0 { return "" }
        let buffer = UnsafeBufferPointer(start: cText, count: byteLen)
        return String(decoding: buffer, as: UTF8.self)
    }

    private static func boundedCellString(_ raw: String, limit: Int) -> String {
        let scrubbed = SecretRedactor.redact(raw).redacted
        guard scrubbed.count > limit else { return scrubbed }
        let suffix = "...[truncated]"
        let bodyCap = max(16, limit - suffix.count)
        return String(scrubbed.prefix(bodyCap)) + suffix
    }

    private static func sqliteFailure(db: OpaquePointer, stage: String) -> RivetAgentError {
        let msg = String(cString: sqlite3_errmsg(db))
        return RivetAgentError.workflowPrerequisiteFailed(
            stage: stage,
            reason: "SQLite read-only operation failed: \(msg)",
            nextAction: "Verify the SQL query syntax and target table/column names."
        )
    }
}
