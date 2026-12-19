import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class HistoryStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    public let databaseURL: URL

    public init(databaseURL: URL? = nil) throws {
        let resolvedURL: URL
        if let databaseURL {
            resolvedURL = databaseURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = appSupport.appendingPathComponent("S2T", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            resolvedURL = dir.appendingPathComponent("history.sqlite")
        }

        self.databaseURL = resolvedURL
        let parentDir = resolvedURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        if sqlite3_open(resolvedURL.path, &handle) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open failed"
            sqlite3_close(handle)
            throw NSError(domain: "S2T.SQLite", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        self.db = handle
        try createTable()
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func createTable() throws {
        let sql = """
        CREATE TABLE IF NOT EXISTS transcripts (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            title TEXT NOT NULL,
            text TEXT NOT NULL,
            language TEXT NOT NULL,
            duration_seconds REAL NOT NULL,
            insertion_mode TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_transcripts_created_at ON transcripts(created_at DESC);
        """
        try execute(sql: sql)
    }

    public func fetchAll(query: String = "") throws -> [TranscriptRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql = """
        SELECT id, created_at, updated_at, title, text, language, duration_seconds, insertion_mode
        FROM transcripts
        ORDER BY created_at DESC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }

        var records: [TranscriptRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0),
                  let id = UUID(uuidString: String(cString: idC)) else {
                continue
            }
            let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
            let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            let title = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
            let text = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
            let language = sqlite3_column_text(stmt, 5).map { String(cString: $0) } ?? "auto"
            let duration = sqlite3_column_double(stmt, 6)
            let insertionMode = sqlite3_column_text(stmt, 7).map { String(cString: $0) } ?? "streaming"

            if !trimmed.isEmpty {
                let matches = title.localizedCaseInsensitiveContains(trimmed)
                    || text.localizedCaseInsensitiveContains(trimmed)
                if !matches { continue }
            }

            records.append(TranscriptRecord(
                id: id,
                createdAt: createdAt,
                updatedAt: updatedAt,
                title: title,
                text: text,
                language: language,
                durationSeconds: duration,
                insertionMode: insertionMode
            ))
        }
        return records
    }

    public func insert(_ record: TranscriptRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT OR REPLACE INTO transcripts
        (id, created_at, updated_at, title, text, language, duration_seconds, insertion_mode)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, record.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, record.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 3, record.updatedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 4, record.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 5, record.text, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 6, record.language, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 7, record.durationSeconds)
        sqlite3_bind_text(stmt, 8, record.insertionMode, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError(db)
        }
    }

    public func update(_ record: TranscriptRecord) throws {
        var updated = record
        updated.updatedAt = Date()
        try insert(updated)
    }

    public func delete(id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = "DELETE FROM transcripts WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError(db)
        }
    }

    public static func formatTXT(_ record: TranscriptRecord) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return """
        \(record.title)
        Дата: \(formatter.string(from: record.createdAt))
        Язык: \(record.language.uppercased()) | Длительность: \(String(format: "%.1f", record.durationSeconds)) с

        \(record.text)
        """
    }

    public static func formatMarkdown(_ record: TranscriptRecord) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return """
        # \(record.title)

        - **Дата:** \(formatter.string(from: record.createdAt))
        - **Язык:** \(record.language.uppercased())
        - **Длительность:** \(String(format: "%.1f", record.durationSeconds)) с

        ---

        \(record.text)
        """
    }

    private func execute(sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(errMsg)
            throw NSError(domain: "S2T.SQLite", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func lastError(_ db: OpaquePointer) -> NSError {
        let msg = String(cString: sqlite3_errmsg(db))
        return NSError(domain: "S2T.SQLite", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
