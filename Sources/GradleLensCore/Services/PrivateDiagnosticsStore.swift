import Foundation
import SQLite3

public actor PrivateDiagnosticsStore {
    private let connection: Connection
    private let databaseURL: URL?

    public init(databaseURL: URL?) throws {
        self.databaseURL = databaseURL
        let path: String
        if let databaseURL {
            let directory = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            path = databaseURL.path
        } else {
            path = ":memory:"
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw GradleLensError.database("Unable to open private diagnostics database at \(path)")
        }
        var inTransaction = false
        do {
            sqlite3_busy_timeout(handle, 3000)
            try Self.exec(handle, "PRAGMA secure_delete = ON;")
            try Self.exec(handle, "PRAGMA journal_mode = WAL;")
            try Self.exec(handle, "BEGIN IMMEDIATE")
            inTransaction = true
            try Self.migrate(handle)
            try Self.exec(handle, "COMMIT")
            inTransaction = false
        } catch {
            if inTransaction && sqlite3_get_autocommit(handle) == 0 {
                try? Self.exec(handle, "ROLLBACK")
            }
            sqlite3_close(handle)
            throw error
        }
        connection = Connection(handle: handle)
    }

    public static func inMemory() throws -> PrivateDiagnosticsStore {
        try PrivateDiagnosticsStore(databaseURL: nil)
    }

    private var db: OpaquePointer? { connection.handle }

    public func ingest(
        rawText: String,
        kind: DiagnosticKind,
        runID: UUID,
        projectID: String,
        policy: PrivateDiagnosticsPolicy,
        now: Date = .now
    ) throws -> RedactedDiagnosticEntry? {
        guard policy.allows(kind) else { return nil }

        let effectiveEntryCap = min(policy.maxBytesPerEntry, policy.maxTotalBytes)
        let preview = DiagnosticRedactor.preview(rawText, maxBytes: effectiveEntryCap)
        let storedProjectID = Self.normalizedProjectID(projectID)
        let entryID = UUID()
        let expiresAt = policy.expirationDate(from: now)
        let linksEnabled = policy.effectiveSearchableLineLinksEnabled
        let lineLinks = linksEnabled
            ? DiagnosticRedactor.buildLineLinks(
                from: preview.redactedText,
                entryID: entryID,
                runID: runID,
                kind: kind
            )
            : []

        try Self.exec(db, "BEGIN IMMEDIATE")
        do {
            _ = try purgeExpiredUnlocked(now: now)
            let sql = """
                INSERT INTO private_diagnostics (
                    id, run_id, project_id, kind, captured_at, expires_at,
                    redacted_text, redaction_count, was_truncated, byte_count, line_links_enabled
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, entryID.uuidString)
            bind(statement, 2, runID.uuidString)
            bind(statement, 3, storedProjectID)
            bind(statement, 4, kind.rawValue)
            bind(statement, 5, now.timeIntervalSince1970)
            if let expiresAt {
                bind(statement, 6, expiresAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(statement, 6)
            }
            bind(statement, 7, preview.redactedText)
            sqlite3_bind_int64(statement, 8, Int64(preview.redactionCount))
            sqlite3_bind_int(statement, 9, preview.wasTruncated ? 1 : 0)
            sqlite3_bind_int64(statement, 10, Int64(preview.storedBytes))
            sqlite3_bind_int(statement, 11, linksEnabled ? 1 : 0)
            try stepDone(statement)

            try evictOldestIfNeeded(maxTotalBytes: policy.maxTotalBytes)
            try Self.exec(db, "COMMIT")
        } catch {
            if sqlite3_get_autocommit(db) == 0 {
                try? Self.exec(db, "ROLLBACK")
            }
            throw error
        }

        return RedactedDiagnosticEntry(
            id: entryID,
            runID: runID,
            projectID: storedProjectID,
            kind: kind,
            capturedAt: now,
            expiresAt: expiresAt,
            redactedText: preview.redactedText,
            redactionCount: preview.redactionCount,
            wasTruncated: preview.wasTruncated,
            byteCount: preview.storedBytes,
            searchableLines: lineLinks
        )
    }

    public func entries(forRunID runID: UUID) throws -> [RedactedDiagnosticEntry] {
        let sql = """
            SELECT id, run_id, project_id, kind, captured_at, expires_at,
                   redacted_text, redaction_count, was_truncated, byte_count, line_links_enabled
            FROM private_diagnostics
            WHERE run_id = ?
            ORDER BY captured_at ASC, rowid ASC;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, runID.uuidString)
        var results: [RedactedDiagnosticEntry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            results.append(entry(from: statement))
        }
        return results
    }

    public func search(
        query: String,
        projectID: String,
        policy: PrivateDiagnosticsPolicy
    ) throws -> [RedactedLineLink] {
        guard policy.effectiveSearchableLineLinksEnabled else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let sql = """
            SELECT id, run_id, project_id, kind, captured_at, expires_at,
                   redacted_text, redaction_count, was_truncated, byte_count, line_links_enabled
            FROM private_diagnostics
            WHERE project_id = ? AND line_links_enabled = 1
            ORDER BY captured_at DESC, rowid DESC;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, Self.normalizedProjectID(projectID))

        var matches: [RedactedLineLink] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let item = entry(from: statement)
            guard policy.allows(item.kind) else { continue }
            for line in item.searchableLines where line.lineText.localizedCaseInsensitiveContains(trimmed) {
                matches.append(line)
            }
        }
        return matches
    }

    public func remove(id: UUID) throws {
        let statement = try prepare("DELETE FROM private_diagnostics WHERE id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, id.uuidString)
        try stepDone(statement)
    }

    public func removeAll(forRunID runID: UUID) throws {
        let statement = try prepare("DELETE FROM private_diagnostics WHERE run_id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, runID.uuidString)
        try stepDone(statement)
    }

    public func removeAll(forProjectID projectID: String) throws {
        let statement = try prepare("DELETE FROM private_diagnostics WHERE project_id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, Self.normalizedProjectID(projectID))
        try stepDone(statement)
    }

    public func purgeExpired(now: Date = .now) throws -> Int {
        try purgeExpiredUnlocked(now: now)
    }

    public func purgeAll() throws {
        try Self.exec(db, "DELETE FROM private_diagnostics;")
    }

    public func totalBytes() throws -> Int {
        let statement = try prepare("SELECT COALESCE(SUM(byte_count), 0) FROM private_diagnostics;")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw GradleLensError.database(lastError())
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    public func exportJSON(forRunID runID: UUID) throws -> Data {
        let sanitized = try entries(forRunID: runID).map { $0.sanitizedForExport() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(sanitized)
    }

    private static func normalizedProjectID(_ projectID: String) -> String {
        DiagnosticRedactor.redactAll(projectID).text
    }

    private func purgeExpiredUnlocked(now: Date) throws -> Int {
        let statement = try prepare(
            "DELETE FROM private_diagnostics WHERE expires_at IS NOT NULL AND expires_at < ?;"
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, now.timeIntervalSince1970)
        try stepDone(statement)
        return Int(sqlite3_changes(db))
    }

    private func evictOldestIfNeeded(maxTotalBytes: Int) throws {
        var current = try totalBytes()
        while current > maxTotalBytes {
            let select = try prepare(
                "SELECT id, byte_count FROM private_diagnostics ORDER BY captured_at ASC, rowid ASC LIMIT 1;"
            )
            defer { sqlite3_finalize(select) }
            guard sqlite3_step(select) == SQLITE_ROW, let id = columnText(select, 0) else {
                break
            }
            let bytes = Int(sqlite3_column_int64(select, 1))
            let delete = try prepare("DELETE FROM private_diagnostics WHERE id = ?;")
            defer { sqlite3_finalize(delete) }
            bind(delete, 1, id)
            try stepDone(delete)
            current -= bytes
        }
    }

    private func entry(from statement: OpaquePointer?) -> RedactedDiagnosticEntry {
        let id = UUID(uuidString: columnText(statement, 0) ?? "") ?? UUID()
        let runID = UUID(uuidString: columnText(statement, 1) ?? "") ?? UUID()
        let projectID = columnText(statement, 2) ?? ""
        let kind = DiagnosticKind(rawValue: columnText(statement, 3) ?? "") ?? .consoleOutput
        let capturedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
        let expiresAt: Date? = sqlite3_column_type(statement, 5) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
        let redactedText = columnText(statement, 6) ?? ""
        let redactionCount = Int(sqlite3_column_int64(statement, 7))
        let wasTruncated = sqlite3_column_int(statement, 8) != 0
        let byteCount = Int(sqlite3_column_int64(statement, 9))
        let linksEnabled = sqlite3_column_int(statement, 10) != 0
        let searchableLines = linksEnabled
            ? DiagnosticRedactor.buildLineLinks(
                from: redactedText,
                entryID: id,
                runID: runID,
                kind: kind
            )
            : []

        return RedactedDiagnosticEntry(
            id: id,
            runID: runID,
            projectID: projectID,
            kind: kind,
            capturedAt: capturedAt,
            expiresAt: expiresAt,
            redactedText: redactedText,
            redactionCount: redactionCount,
            wasTruncated: wasTruncated,
            byteCount: byteCount,
            searchableLines: searchableLines
        )
    }

    private static func migrate(_ db: OpaquePointer?) throws {
        try exec(db, """
            CREATE TABLE IF NOT EXISTS private_diagnostics (
                id TEXT PRIMARY KEY,
                run_id TEXT NOT NULL,
                project_id TEXT NOT NULL,
                kind TEXT NOT NULL,
                captured_at REAL NOT NULL,
                expires_at REAL,
                redacted_text TEXT NOT NULL,
                redaction_count INTEGER NOT NULL,
                was_truncated INTEGER NOT NULL,
                byte_count INTEGER NOT NULL,
                line_links_enabled INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_private_diagnostics_run ON private_diagnostics(run_id);
            CREATE INDEX IF NOT EXISTS idx_private_diagnostics_project ON private_diagnostics(project_id);
            CREATE INDEX IF NOT EXISTS idx_private_diagnostics_captured ON private_diagnostics(captured_at);
            CREATE INDEX IF NOT EXISTS idx_private_diagnostics_expires ON private_diagnostics(expires_at);
            """)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw GradleLensError.database(lastError())
        }
        return statement
    }

    private static func exec(_ db: OpaquePointer?, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &error)
        if let error {
            let message = String(cString: error)
            sqlite3_free(error)
            if status != SQLITE_OK {
                throw GradleLensError.database(message)
            }
        } else if status != SQLITE_OK {
            throw GradleLensError.database(Self.errorMessage(from: db))
        }
    }

    private static func errorMessage(from db: OpaquePointer?) -> String {
        if let db, let cString = sqlite3_errmsg(db) {
            return String(cString: cString)
        }
        return "Unknown SQLite error"
    }

    private func stepDone(_ statement: OpaquePointer?) throws {
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE else {
            throw GradleLensError.database(lastError())
        }
    }

    private func lastError() -> String {
        Self.errorMessage(from: db)
    }

    private func columnText(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index)
        else { return nil }
        return String(cString: pointer)
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, Self.sqliteTransient)
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: Double) {
        sqlite3_bind_double(statement, index, value)
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private final class Connection: @unchecked Sendable {
        let handle: OpaquePointer?

        init(handle: OpaquePointer?) {
            self.handle = handle
        }

        deinit {
            sqlite3_close(handle)
        }
    }
}
