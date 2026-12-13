import CryptoKit
import Foundation
import SQLite3

public struct CacheStats: Codable, Equatable, Sendable {
    public let entryCount: Int

    public init(entryCount: Int) {
        self.entryCount = entryCount
    }
}

public enum SQLiteAnswerCacheError: Error, Equatable, Sendable {
    case openFailed(message: String)
    case executionFailed(message: String)
    case preparationFailed(message: String)
    case stepFailed(message: String)
    case invalidUTF8
}

public actor SQLiteAnswerCache: AnswerCache {
    private let database: SQLiteDatabase

    public init(path: String) throws {
        var openedDatabase: OpaquePointer?
        let openResult = sqlite3_open(path, &openedDatabase)
        guard openResult == SQLITE_OK, let database = openedDatabase else {
            let message = openedDatabase.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open failed"
            if let openedDatabase {
                sqlite3_close(openedDatabase)
            }
            throw SQLiteAnswerCacheError.openFailed(message: message)
        }
        self.database = SQLiteDatabase(pointer: database)

        do {
            try Self.execute("PRAGMA journal_mode=WAL", database: database)
            try Self.execute("PRAGMA synchronous=NORMAL", database: database)
            try Self.execute("PRAGMA busy_timeout=5000", database: database)
            try Self.execute(
                """
                CREATE TABLE IF NOT EXISTS answers(
                    cache_key TEXT PRIMARY KEY,
                    answer_json TEXT NOT NULL,
                    model TEXT NOT NULL,
                    api_version TEXT NOT NULL,
                    created_at REAL NOT NULL
                )
                """,
                database: database
            )
        } catch {
            throw error
        }
    }

    public static func makeCacheKey(
        renditionSHA256: String,
        model: String,
        apiVersion: String,
        resolution: MediaResolution,
        canonicalQuestionHash: String
    ) -> String {
        let canonical = [
            renditionSHA256,
            model,
            apiVersion,
            resolution.rawValue,
            canonicalQuestionHash,
        ].map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func cachedAnswer(forKey key: String) async throws -> DecisionAnswer? {
        let statement = try prepare("SELECT answer_json FROM answers WHERE cache_key = ?1 LIMIT 1")
        defer { sqlite3_finalize(statement) }
        try bindText(key, at: 1, in: statement)

        let stepResult = sqlite3_step(statement)
        if stepResult == SQLITE_DONE {
            return nil
        }
        guard stepResult == SQLITE_ROW else {
            throw SQLiteAnswerCacheError.stepFailed(message: currentErrorMessage())
        }
        guard let text = sqlite3_column_text(statement, 0) else {
            throw SQLiteAnswerCacheError.invalidUTF8
        }
        let json = String(cString: text)
        guard let data = json.data(using: .utf8) else {
            throw SQLiteAnswerCacheError.invalidUTF8
        }
        return try JSONDecoder().decode(DecisionAnswer.self, from: data)
    }

    public func storeAnswer(_ answer: DecisionAnswer, forKey key: String) async throws {
        try await storeAnswer(answer, forKey: key, model: "unspecified", apiVersion: "unspecified")
    }

    public func storeAnswer(
        _ answer: DecisionAnswer,
        forKey key: String,
        model: String,
        apiVersion: String
    ) async throws {
        let answerData = try JSONEncoder().encode(answer)
        guard let answerJSON = String(data: answerData, encoding: .utf8) else {
            throw SQLiteAnswerCacheError.invalidUTF8
        }
        let statement = try prepare(
            """
            INSERT OR REPLACE INTO answers(cache_key, answer_json, model, api_version, created_at)
            VALUES(?1, ?2, ?3, ?4, ?5)
            """
        )
        defer { sqlite3_finalize(statement) }
        try bindText(key, at: 1, in: statement)
        try bindText(answerJSON, at: 2, in: statement)
        try bindText(model, at: 3, in: statement)
        try bindText(apiVersion, at: 4, in: statement)
        sqlite3_bind_double(statement, 5, Date().timeIntervalSince1970)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SQLiteAnswerCacheError.stepFailed(message: currentErrorMessage())
        }
    }

    public func stats() -> CacheStats {
        guard let statement = try? prepare("SELECT COUNT(*) FROM answers") else {
            return CacheStats(entryCount: 0)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return CacheStats(entryCount: 0)
        }
        return CacheStats(entryCount: Int(sqlite3_column_int(statement, 0)))
    }

    public func purge() {
        try? Self.execute("DELETE FROM answers", database: database.pointer)
    }

    /// Copies every answer from another cache file into `destinationPath`, keeping answers it already has.
    public nonisolated static func importAnswers(from sourcePath: String, into destinationPath: String) throws {
        _ = try SQLiteAnswerCache(path: destinationPath)
        var opened: OpaquePointer?
        guard sqlite3_open(destinationPath, &opened) == SQLITE_OK, let database = opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open failed"
            sqlite3_close(opened)
            throw SQLiteAnswerCacheError.openFailed(message: message)
        }
        defer { sqlite3_close(database) }
        try execute("PRAGMA busy_timeout=5000", database: database)
        try execute("ATTACH DATABASE '\(sourcePath.replacingOccurrences(of: "'", with: "''"))' AS source", database: database)
        try execute(
            "INSERT OR IGNORE INTO answers SELECT cache_key, answer_json, model, api_version, created_at FROM source.answers",
            database: database
        )
        try execute("DETACH DATABASE source", database: database)
    }

    private nonisolated static func execute(_ sql: String, database: OpaquePointer) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let result = sql.withCString { sqlPointer in
            sqlite3_exec(database, sqlPointer, nil, nil, &errorPointer)
        }
        guard result == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(database))
            if let errorPointer {
                sqlite3_free(errorPointer)
            }
            throw SQLiteAnswerCacheError.executionFailed(message: message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database.pointer, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            if let statement {
                sqlite3_finalize(statement)
            }
            throw SQLiteAnswerCacheError.preparationFailed(message: currentErrorMessage())
        }
        return statement
    }

    private func bindText(_ value: String, at index: Int32, in statement: OpaquePointer) throws {
        let result = value.withCString { pointer in
            sqlite3_bind_text(statement, index, pointer, -1, sqliteTransientDestructor)
        }
        guard result == SQLITE_OK else {
            throw SQLiteAnswerCacheError.stepFailed(message: currentErrorMessage())
        }
    }

    private func currentErrorMessage() -> String {
        String(cString: sqlite3_errmsg(database.pointer))
    }
}

private final class SQLiteDatabase: @unchecked Sendable {
    let pointer: OpaquePointer

    init(pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        sqlite3_close(pointer)
    }
}

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
