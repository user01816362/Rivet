import Foundation
import RivetCore
import SQLite3

/// Thread-safe, nonisolated SQLite3 FTS5 evidence index with batched commits, atomic staging
/// rebuilds, canonical `all.jsonl` persistence, and automatic bounded streaming JSONL fallback.
public final class EvidenceSearchIndex: @unchecked Sendable {
    public let directoryURL: URL
    public let batchCommitThreshold: Int

    public var jsonlURL: URL {
        directoryURL.appendingPathComponent("all.jsonl", isDirectory: false)
    }

    public var sqliteURL: URL {
        directoryURL.appendingPathComponent("search.sqlite", isDirectory: false)
    }

    private var stagingSQLiteURL: URL {
        directoryURL.appendingPathComponent("search.sqlite.staging", isDirectory: false)
    }

    private let lock = NSLock()
    private static var sqliteTransient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    public init(directoryURL: URL, batchCommitThreshold: Int = 10_000) {
        self.directoryURL = directoryURL
        self.batchCommitThreshold = max(1, batchCommitThreshold)
    }

    /// Atomically writes `all.jsonl` and stages+replaces `search.sqlite` in batches.
    /// Existing canonical evidence is never destroyed if SQLite index staging fails.
    public func writeRecords(_ records: [EvidenceRecord]) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try EvidenceJSONLStore.writeCanonicalJSONL(records, in: directoryURL, to: jsonlURL)
            try buildSQLiteFromCanonicalJSONL(stagingURL: stagingSQLiteURL, destinationURL: sqliteURL)
        }
    }

    /// Rebuilds `search.sqlite` from canonical `all.jsonl` using atomic `.sqlite.staging`.
    /// Preserves `all.jsonl` and any existing `search.sqlite` if staging fails.
    public func rebuildFromJSONL() throws {
        try lock.withLock {
            try buildSQLiteFromCanonicalJSONL(stagingURL: stagingSQLiteURL, destinationURL: sqliteURL)
        }
    }

    /// Rebuilds into a caller-specified staging path (verifies atomic preservation on failure).
    public func rebuildFromJSONL(stagingURL: URL) throws {
        try lock.withLock {
            try buildSQLiteFromCanonicalJSONL(stagingURL: stagingURL, destinationURL: sqliteURL)
        }
    }

    /// Executes a paginated, scope/architecture-filtered search. Automatically falls back to
    /// bounded streaming over `all.jsonl` if `search.sqlite` is missing, pruned, or corrupt.
    public func search(_ query: EvidenceSearchQuery) throws -> EvidenceSearchPage {
        try lock.withLock {
            if FileManager.default.fileExists(atPath: sqliteURL.path),
               let sqlitePage = try? searchSQLite(query) {
                return sqlitePage
            }
            return try EvidenceJSONLStore.searchFallback(jsonlURL: jsonlURL, query: query)
        }
    }

    // MARK: - SQLite FTS5 Staging Builder

    private func buildSQLiteFromCanonicalJSONL(stagingURL: URL, destinationURL: URL) throws {
        guard FileManager.default.fileExists(atPath: jsonlURL.path) else {
            throw RivetAnalysisError.indexBuildFailed(reason: "Canonical all.jsonl is missing")
        }

        try? FileManager.default.removeItem(at: stagingURL)
        do {
            try populateStagingSQLite(at: stagingURL)
            try? APFSStorageHelper.setExcludedFromBackup(true, at: stagingURL)
            try EvidenceJSONLStore.replaceFileAtomically(stagingURL: stagingURL, destinationURL: destinationURL)
            try? APFSStorageHelper.setExcludedFromBackup(true, at: destinationURL)
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
    }

    private func populateStagingSQLite(at stagingURL: URL) throws {
        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openRC = sqlite3_open_v2(stagingURL.path, &db, openFlags, nil)
        guard openRC == SQLITE_OK, let db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }
            throw RivetAnalysisError.sqliteError(operation: "open-staging", code: openRC, message: message)
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 3_000)
        try execSQL(db, sql: "PRAGMA cache_size = -2000;")
        try execSQL(db, sql: "PRAGMA journal_mode = DELETE;")
        try execSQL(db, sql: "PRAGMA synchronous = NORMAL;")
        try execSQL(
            db,
            sql: """
            CREATE TABLE evidence_items (
                rowid INTEGER PRIMARY KEY,
                id TEXT NOT NULL,
                scope TEXT NOT NULL,
                architecture TEXT,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                relative_path TEXT NOT NULL,
                payload_json TEXT NOT NULL
            );
            """
        )
        try execSQL(
            db,
            sql: """
            CREATE VIRTUAL TABLE evidence_fts USING fts5(
                title,
                body,
                relative_path,
                content='evidence_items',
                content_rowid='rowid',
                tokenize='unicode61'
            );
            """
        )

        let insertItemSQL = """
            INSERT INTO evidence_items (id, scope, architecture, title, body, relative_path, payload_json)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);
            """
        let insertFTSSQL = """
            INSERT INTO evidence_fts (rowid, title, body, relative_path)
            VALUES (?1, ?2, ?3, ?4);
            """

        var itemStmt: OpaquePointer?
        var ftsStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertItemSQL, -1, &itemStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, insertFTSSQL, -1, &ftsStmt, nil) == SQLITE_OK,
              let itemStmt,
              let ftsStmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            if let itemStmt { sqlite3_finalize(itemStmt) }
            if let ftsStmt { sqlite3_finalize(ftsStmt) }
            throw RivetAnalysisError.sqliteError(operation: "prepare-insert", code: sqlite3_errcode(db), message: msg)
        }
        defer {
            sqlite3_finalize(itemStmt)
            sqlite3_finalize(ftsStmt)
        }

        let decoder = JSONDecoder()
        var pendingInBatch = 0
        try execSQL(db, sql: "BEGIN IMMEDIATE TRANSACTION;")

        try EvidenceJSONLStore.streamLines(from: jsonlURL) { lineData in
            guard let record = try? decoder.decode(EvidenceRecord.self, from: lineData) else {
                return
            }
            let payloadJSON = String(decoding: lineData, as: UTF8.self)

            sqlite3_reset(itemStmt)
            sqlite3_clear_bindings(itemStmt)
            bindText(itemStmt, index: 1, value: record.id)
            bindText(itemStmt, index: 2, value: record.scope.rawValue)
            if let arch = record.coordinate.architecture {
                bindText(itemStmt, index: 3, value: arch)
            } else {
                sqlite3_bind_null(itemStmt, 3)
            }
            bindText(itemStmt, index: 4, value: record.title)
            bindText(itemStmt, index: 5, value: record.body)
            bindText(itemStmt, index: 6, value: record.coordinate.relativePath)
            bindText(itemStmt, index: 7, value: payloadJSON)

            let stepItem = sqlite3_step(itemStmt)
            guard stepItem == SQLITE_DONE else {
                throw RivetAnalysisError.sqliteError(
                    operation: "insert-item",
                    code: stepItem,
                    message: String(cString: sqlite3_errmsg(db))
                )
            }

            let rowID = sqlite3_last_insert_rowid(db)
            sqlite3_reset(ftsStmt)
            sqlite3_clear_bindings(ftsStmt)
            sqlite3_bind_int64(ftsStmt, 1, rowID)
            bindText(ftsStmt, index: 2, value: record.title)
            bindText(ftsStmt, index: 3, value: record.body)
            bindText(ftsStmt, index: 4, value: record.coordinate.relativePath)

            let stepFTS = sqlite3_step(ftsStmt)
            guard stepFTS == SQLITE_DONE else {
                throw RivetAnalysisError.sqliteError(
                    operation: "insert-fts",
                    code: stepFTS,
                    message: String(cString: sqlite3_errmsg(db))
                )
            }

            pendingInBatch += 1
            if pendingInBatch >= batchCommitThreshold {
                try execSQL(db, sql: "COMMIT;")
                try execSQL(db, sql: "BEGIN IMMEDIATE TRANSACTION;")
                pendingInBatch = 0
            }
        }

        try execSQL(db, sql: "COMMIT;")
        try execSQL(db, sql: "CREATE INDEX idx_evidence_scope_arch ON evidence_items(scope, architecture);")
        try execSQL(db, sql: "INSERT INTO evidence_fts(evidence_fts) VALUES('optimize');")
    }

    // MARK: - SQLite Query Execution

    private func searchSQLite(_ query: EvidenceSearchQuery) throws -> EvidenceSearchPage {
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(sqliteURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        guard openRC == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open readonly failed"
            if let db { sqlite3_close(db) }
            throw RivetAnalysisError.sqliteError(operation: "open-readonly", code: openRC, message: msg)
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 3_000)
        try execSQL(db, sql: "PRAGMA query_only = ON;")
        try execSQL(db, sql: "PRAGMA cache_size = -2000;")

        let trimmed = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsMatch = FTS5QuerySanitizer.sanitize(trimmed)
        if !trimmed.isEmpty, ftsMatch.isEmpty {
            return EvidenceSearchPage(records: [], totalMatches: 0, usedJSONLFallback: false)
        }

        var whereClauses: [String] = []
        var bindValues: [String] = []

        let fromClause: String
        if !ftsMatch.isEmpty {
            fromClause = "evidence_fts JOIN evidence_items ON evidence_fts.rowid = evidence_items.rowid"
            whereClauses.append("evidence_fts MATCH ?\(bindValues.count + 1)")
            bindValues.append(ftsMatch)
        } else {
            fromClause = "evidence_items"
        }

        if let scope = query.scope {
            whereClauses.append("evidence_items.scope = ?\(bindValues.count + 1)")
            bindValues.append(scope.rawValue)
        }
        if let architecture = query.architecture {
            whereClauses.append("evidence_items.architecture = ?\(bindValues.count + 1)")
            bindValues.append(architecture)
        }

        let whereSQL = whereClauses.isEmpty ? "" : " WHERE " + whereClauses.joined(separator: " AND ")
        let totalMatches = try runCountQuery(db: db, sql: "SELECT COUNT(*) FROM \(fromClause)\(whereSQL);", bindings: bindValues)
        guard totalMatches > 0 else {
            return EvidenceSearchPage(records: [], totalMatches: 0, usedJSONLFallback: false)
        }

        let limitIdx = bindValues.count + 1
        let offsetIdx = bindValues.count + 2
        let orderClause = !ftsMatch.isEmpty ? " ORDER BY bm25(evidence_fts), evidence_items.rowid" : " ORDER BY evidence_items.rowid"
        let pageSQL = "SELECT evidence_items.payload_json FROM \(fromClause)\(whereSQL)\(orderClause) LIMIT ?\(limitIdx) OFFSET ?\(offsetIdx);"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, pageSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw RivetAnalysisError.sqliteError(
                operation: "prepare-search",
                code: sqlite3_errcode(db),
                message: String(cString: sqlite3_errmsg(db))
            )
        }
        defer { sqlite3_finalize(stmt) }

        for (idx, val) in bindValues.enumerated() {
            bindText(stmt, index: Int32(idx + 1), value: val)
        }
        sqlite3_bind_int64(stmt, Int32(limitIdx), Int64(query.limit))
        sqlite3_bind_int64(stmt, Int32(offsetIdx), Int64(query.offset))

        let decoder = JSONDecoder()
        var records: [EvidenceRecord] = []
        records.reserveCapacity(query.limit)

        while true {
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0) {
                    let jsonText = String(cString: cStr)
                    if let decoded = try? decoder.decode(EvidenceRecord.self, from: Data(jsonText.utf8)) {
                        records.append(decoded)
                    }
                }
            } else if stepRC == SQLITE_DONE {
                break
            } else {
                throw RivetAnalysisError.sqliteError(
                    operation: "step-search",
                    code: stepRC,
                    message: String(cString: sqlite3_errmsg(db))
                )
            }
        }
        return EvidenceSearchPage(records: records, totalMatches: totalMatches, usedJSONLFallback: false)
    }

    private func runCountQuery(db: OpaquePointer, sql: String, bindings: [String]) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw RivetAnalysisError.sqliteError(
                operation: "prepare-count",
                code: sqlite3_errcode(db),
                message: String(cString: sqlite3_errmsg(db))
            )
        }
        defer { sqlite3_finalize(stmt) }

        for (idx, val) in bindings.enumerated() {
            bindText(stmt, index: Int32(idx + 1), value: val)
        }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_ROW else {
            throw RivetAnalysisError.sqliteError(
                operation: "step-count",
                code: rc,
                message: String(cString: sqlite3_errmsg(db))
            )
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func execSQL(_ db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw RivetAnalysisError.sqliteError(operation: "exec", code: rc, message: message)
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        let sanitized = value.contains("\0") ? value.replacingOccurrences(of: "\0", with: "") : value
        sanitized.withCString { cStr in
            sqlite3_bind_text(stmt, index, cStr, -1, Self.sqliteTransient)
        }
    }
}
