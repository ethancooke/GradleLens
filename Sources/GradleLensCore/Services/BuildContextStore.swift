import Foundation
import SQLite3

public actor BuildContextStore {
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
            throw GradleLensError.database("Unable to open build context database at \(path)")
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

    public static func inMemory() throws -> BuildContextStore {
        try BuildContextStore(databaseURL: nil)
    }

    private var db: OpaquePointer? { connection.handle }

    public func save(
        _ metadata: BuildContextMetadata,
        policy: ApprovedCustomFieldPolicy = .default
    ) throws -> BuildContextMetadata {
        let sanitized = BuildContextMetadata(
            runID: metadata.runID,
            tags: metadata.tags,
            customFields: metadata.customFields,
            trigger: metadata.trigger,
            policy: policy
        )
        try persist(sanitized)
        return sanitized
    }

    public func addTag(_ tag: String, to runID: UUID) throws -> BuildContextMetadata {
        guard let normalized = BuildContextMetadata.normalizeTag(tag) else {
            throw GradleLensError.io(
                "Tag '\(tag)' must use 1-40 lowercase letters, digits, '_', '.', ':', or '-' and start with a letter or digit."
            )
        }
        let existing = try metadata(for: runID)
            ?? BuildContextMetadata(structurallyValidatedRunID: runID, tags: [], customFields: [:], trigger: .unknown)
        var tags = Set(existing.tags)
        if !tags.contains(normalized) {
            guard tags.count < BuildContextMetadata.maxTagCount else {
                throw GradleLensError.io("Maximum of \(BuildContextMetadata.maxTagCount) tags per run reached.")
            }
            tags.insert(normalized)
        }
        let updated = BuildContextMetadata(
            structurallyValidatedRunID: runID,
            tags: Array(tags),
            customFields: existing.customFields,
            trigger: existing.trigger
        )
        try persist(updated)
        return updated
    }

    public func removeTag(_ tag: String, from runID: UUID) throws -> BuildContextMetadata {
        let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let existing = try metadata(for: runID)
            ?? BuildContextMetadata(structurallyValidatedRunID: runID, tags: [], customFields: [:], trigger: .unknown)
        let remaining = existing.tags.filter { $0 != normalized }
        let updated = BuildContextMetadata(
            structurallyValidatedRunID: runID,
            tags: remaining,
            customFields: existing.customFields,
            trigger: existing.trigger
        )
        try persist(updated)
        return updated
    }

    public func setTrigger(_ trigger: BuildTrigger, for runID: UUID) throws -> BuildContextMetadata {
        let existing = try metadata(for: runID)
            ?? BuildContextMetadata(structurallyValidatedRunID: runID, tags: [], customFields: [:], trigger: .unknown)
        let updated = BuildContextMetadata(
            structurallyValidatedRunID: runID,
            tags: existing.tags,
            customFields: existing.customFields,
            trigger: trigger
        )
        try persist(updated)
        return updated
    }

    public func setCustomField(
        key: String,
        value: String,
        for runID: UUID,
        policy: ApprovedCustomFieldPolicy = .default
    ) throws -> BuildContextMetadata {
        let validated = try policy.validate(key: key, value: value)
        let existing = try metadata(for: runID)
            ?? BuildContextMetadata(structurallyValidatedRunID: runID, tags: [], customFields: [:], trigger: .unknown)
        var fields = existing.customFields
        if fields[validated.key] == nil && fields.count >= BuildContextMetadata.maxCustomFieldCount {
            throw GradleLensError.io(
                "Maximum of \(BuildContextMetadata.maxCustomFieldCount) custom fields per run reached."
            )
        }
        fields[validated.key] = validated.value
        let updated = BuildContextMetadata(
            structurallyValidatedRunID: runID,
            tags: existing.tags,
            customFields: fields,
            trigger: existing.trigger
        )
        try persist(updated)
        return updated
    }

    public func removeCustomField(key: String, from runID: UUID) throws -> BuildContextMetadata {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = try metadata(for: runID)
            ?? BuildContextMetadata(structurallyValidatedRunID: runID, tags: [], customFields: [:], trigger: .unknown)
        var fields = existing.customFields
        fields.removeValue(forKey: trimmed)
        let updated = BuildContextMetadata(
            structurallyValidatedRunID: runID,
            tags: existing.tags,
            customFields: fields,
            trigger: existing.trigger
        )
        try persist(updated)
        return updated
    }

    public func metadata(for runID: UUID) throws -> BuildContextMetadata? {
        let sql = """
            SELECT run_id, tags_json, custom_fields_json, trigger
            FROM build_context
            WHERE run_id = ?;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, runID.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        return decodeRow(statement)
    }

    public func allMetadata() throws -> [UUID: BuildContextMetadata] {
        let sql = """
            SELECT run_id, tags_json, custom_fields_json, trigger
            FROM build_context;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        var result: [UUID: BuildContextMetadata] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            if let item = decodeRow(statement) {
                result[item.runID] = item
            }
        }
        return result
    }

    public func allTags() throws -> [String] {
        let records = try allMetadata()
        let unique = Set(records.values.flatMap(\.tags))
        return unique.sorted()
    }

    public func remove(for runID: UUID) throws {
        let statement = try prepare("DELETE FROM build_context WHERE run_id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, runID.uuidString)
        try stepDone(statement)
    }

    private func persist(_ metadata: BuildContextMetadata) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let tagsData = try encoder.encode(metadata.tags)
        let fieldsData = try encoder.encode(metadata.customFields)
        guard let tagsJSON = String(data: tagsData, encoding: .utf8),
              let fieldsJSON = String(data: fieldsData, encoding: .utf8)
        else {
            throw GradleLensError.database("Failed to encode build context metadata as UTF-8 JSON.")
        }

        let sql = """
            INSERT INTO build_context (run_id, tags_json, custom_fields_json, trigger, updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(run_id) DO UPDATE SET
                tags_json = excluded.tags_json,
                custom_fields_json = excluded.custom_fields_json,
                trigger = excluded.trigger,
                updated_at = excluded.updated_at;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, metadata.runID.uuidString)
        bind(statement, 2, tagsJSON)
        bind(statement, 3, fieldsJSON)
        bind(statement, 4, metadata.trigger.rawValue)
        bind(statement, 5, Date.now.timeIntervalSince1970)
        try stepDone(statement)
    }

    private func decodeRow(_ statement: OpaquePointer?) -> BuildContextMetadata? {
        guard let idText = columnText(statement, 0),
              let runID = UUID(uuidString: idText)
        else {
            return nil
        }
        let decoder = JSONDecoder()
        let tags: [String]
        if let tagsText = columnText(statement, 1), let data = tagsText.data(using: .utf8) {
            tags = (try? decoder.decode([String].self, from: data)) ?? []
        } else {
            tags = []
        }
        let fields: [String: String]
        if let fieldsText = columnText(statement, 2), let data = fieldsText.data(using: .utf8) {
            fields = (try? decoder.decode([String: String].self, from: data)) ?? [:]
        } else {
            fields = [:]
        }
        let trigger = BuildTrigger.parse(columnText(statement, 3))
        return BuildContextMetadata(
            structurallyValidatedRunID: runID,
            tags: tags,
            customFields: fields,
            trigger: trigger
        )
    }

    private static func migrate(_ db: OpaquePointer?) throws {
        try exec(db, """
            CREATE TABLE IF NOT EXISTS build_context (
                run_id TEXT PRIMARY KEY,
                tags_json TEXT NOT NULL,
                custom_fields_json TEXT NOT NULL,
                trigger TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_build_context_trigger ON build_context(trigger);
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
