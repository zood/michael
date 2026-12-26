import Foundation
import SQLite3

/// SQLiteError reports a failed SQLite call. The string is SQLite's error
/// message.
nonisolated enum SQLiteError: Error {
    case openFailed(String)
    case prepareFailed(String)
    case bindFailed(String)
    case stepFailed(String)
}

/// A SQLiteValue is a value bound to a statement parameter or read from a
/// result column.
nonisolated enum SQLiteValue: Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    static func optionalBlob(_ value: Data?) -> SQLiteValue {
        guard let value = value else {
            return .null
        }
        return .blob(value)
    }

    static func optionalReal(_ value: Double?) -> SQLiteValue {
        guard let value = value else {
            return .null
        }
        return .real(value)
    }

    static func optionalInteger(_ value: Int64?) -> SQLiteValue {
        guard let value = value else {
            return .null
        }
        return .integer(value)
    }

    static func optionalText(_ value: String?) -> SQLiteValue {
        guard let value = value else {
            return .null
        }
        return .text(value)
    }
}

/// A SQLiteRow is one row of a query result. Columns are looked up by the
/// name in the SELECT list. Each accessor returns nil when the column is
/// NULL, missing, or holds a different type.
nonisolated struct SQLiteRow {
    var columns: [String: SQLiteValue]

    func integer(_ name: String) -> Int64? {
        if case .integer(let value) = columns[name] {
            return value
        }
        return nil
    }

    func real(_ name: String) -> Double? {
        if case .real(let value) = columns[name] {
            return value
        }
        // SQLite stores a REAL column value that has no fractional part as
        // an integer when it fits.
        if case .integer(let value) = columns[name] {
            return Double(value)
        }
        return nil
    }

    func text(_ name: String) -> String? {
        if case .text(let value) = columns[name] {
            return value
        }
        return nil
    }

    func blob(_ name: String) -> Data? {
        if case .blob(let value) = columns[name] {
            return value
        }
        return nil
    }
}

/// A SQLiteConnection is an open SQLite database.
///
/// Statements are plain SQL with ? placeholders, bound in order to the
/// arguments array.
nonisolated final class SQLiteConnection {
    private var handle: OpaquePointer?

    /// Init opens (creating if needed) the database file at path. Pass
    /// ":memory:" for a database that lives only in memory.
    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let message = errorMessage()
            sqlite3_close(handle)
            handle = nil
            throw SQLiteError.openFailed(message)
        }
        // Another connection to the file, such as the location-push
        // extension's, can hold the lock for a moment.
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA foreign_keys = ON")
    }

    deinit {
        sqlite3_close(handle)
    }

    /// Execute runs a statement that returns no rows.
    func execute(_ sql: String, _ arguments: [SQLiteValue] = []) throws {
        _ = try run(sql, arguments)
    }

    /// Query runs a statement and returns all of its rows.
    func query(_ sql: String, _ arguments: [SQLiteValue] = []) throws -> [SQLiteRow] {
        return try run(sql, arguments)
    }

    /// Changes returns the number of rows modified by the most recent
    /// INSERT, UPDATE or DELETE.
    func changes() -> Int {
        return Int(sqlite3_changes(handle))
    }

    /// LastInsertRowID returns the rowid of the most recent INSERT.
    func lastInsertRowID() -> Int64 {
        return sqlite3_last_insert_rowid(handle)
    }

    /// Transaction runs body inside BEGIN/COMMIT, and rolls back if body
    /// throws. Transactions don't nest, so body must not call transaction.
    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            // The original error is more useful to the caller than a
            // failure to roll back.
            try? execute("ROLLBACK")
            throw error
        }
    }

    func userVersion() throws -> Int {
        let rows = try query("PRAGMA user_version")
        guard let first = rows.first, let version = first.integer("user_version") else {
            return 0
        }
        return Int(version)
    }

    func setUserVersion(_ version: Int) throws {
        // PRAGMA statements don't accept bound parameters.
        try execute("PRAGMA user_version = \(version)")
    }

    private func run(_ sql: String, _ arguments: [SQLiteValue]) throws -> [SQLiteRow] {
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(handle, sql, -1, &statement, nil) != SQLITE_OK {
            throw SQLiteError.prepareFailed(errorMessage() + " in: " + sql)
        }
        defer {
            sqlite3_finalize(statement)
        }

        for (index, argument) in arguments.enumerated() {
            try bind(argument, at: Int32(index + 1), to: statement)
        }

        var rows: [SQLiteRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE {
                break
            }
            if result != SQLITE_ROW {
                throw SQLiteError.stepFailed(errorMessage() + " in: " + sql)
            }
            rows.append(readRow(statement))
        }
        return rows
    }

    private func bind(_ value: SQLiteValue, at index: Int32, to statement: OpaquePointer?) throws {
        // SQLITE_TRANSIENT tells SQLite to copy the value before the bind
        // call returns. The C macro is a cast of -1 to a function pointer,
        // which Swift doesn't import, so it is rebuilt here.
        let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        var result: Int32 = SQLITE_OK
        switch value {
        case .null:
            result = sqlite3_bind_null(statement, index)
        case .integer(let number):
            result = sqlite3_bind_int64(statement, index, number)
        case .real(let number):
            result = sqlite3_bind_double(statement, index, number)
        case .text(let string):
            result = sqlite3_bind_text(statement, index, string, -1, sqliteTransient)
        case .blob(let data):
            if data.isEmpty {
                // sqlite3_bind_blob with no bytes would bind NULL.
                result = sqlite3_bind_zeroblob(statement, index, 0)
            } else {
                let bytes = [UInt8](data)
                result = sqlite3_bind_blob(statement, index, bytes, Int32(bytes.count), sqliteTransient)
            }
        }
        if result != SQLITE_OK {
            throw SQLiteError.bindFailed(errorMessage())
        }
    }

    private func readRow(_ statement: OpaquePointer?) -> SQLiteRow {
        var columns: [String: SQLiteValue] = [:]
        let count = sqlite3_column_count(statement)
        for i in 0..<count {
            let name = String(cString: sqlite3_column_name(statement, i))
            switch sqlite3_column_type(statement, i) {
            case SQLITE_INTEGER:
                columns[name] = .integer(sqlite3_column_int64(statement, i))
            case SQLITE_FLOAT:
                columns[name] = .real(sqlite3_column_double(statement, i))
            case SQLITE_TEXT:
                columns[name] = .text(String(cString: sqlite3_column_text(statement, i)))
            case SQLITE_BLOB:
                let length = Int(sqlite3_column_bytes(statement, i))
                if let pointer = sqlite3_column_blob(statement, i), length > 0 {
                    columns[name] = .blob(Data(bytes: pointer, count: length))
                } else {
                    columns[name] = .blob(Data())
                }
            default:
                columns[name] = .null
            }
        }
        return SQLiteRow(columns: columns)
    }

    private func errorMessage() -> String {
        guard let message = sqlite3_errmsg(handle) else {
            return "unknown SQLite error"
        }
        return String(cString: message)
    }
}
