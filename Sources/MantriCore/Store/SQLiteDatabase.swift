import Foundation

#if os(macOS)
import SQLite3
#elseif os(Linux)
import CLinuxSystem
#elseif os(Windows)
import SwiftToolchainCSQLite
#else
#error("Give MantriCore SQLite on this platform.")
#endif

struct SQLiteError: Error, CustomStringConvertible {
    var message: String
    var description: String { "The court's records could not be used: \(message)" }
}

/// A value bound to, or read from, a SQL statement.
enum SQLiteValue: Equatable {
    case text(String)
    case real(Double)
    case integer(Int64)
    case null

    var string: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    var double: Double? {
        switch self {
        case .real(let value): return value
        case .integer(let value): return Double(value)
        default: return nil
        }
    }
}

/// The thinnest wrapper over SQLite that the store needs. Not thread-safe:
/// its one owner, the store, is only ever used from the core actor.
final class SQLiteDatabase {
    private var handle: OpaquePointer?

    /// SQLite must copy bound text, because Swift frees it after the call.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// How long a statement waits for another connection's lock to clear.
    static let busyTimeoutMilliseconds = 5000

    init(url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open \(url.path)"
            sqlite3_close(handle)
            throw SQLiteError(message: message)
        }
        // The app and `mantri-court` may have the same records open. A write
        // that meets the other's lock waits for it instead of failing at once.
        try execute("PRAGMA busy_timeout = \(Self.busyTimeoutMilliseconds)")
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA foreign_keys = ON")
    }

    deinit {
        sqlite3_close(handle)
    }

    func execute(_ sql: String, _ values: [SQLiteValue] = []) throws {
        _ = try query(sql, values)
    }

    /// Runs `sql` and returns every row as its column values in order.
    func query(_ sql: String, _ values: [SQLiteValue] = []) throws -> [[SQLiteValue]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(statement) }

        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .text(let text): code = sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .real(let number): code = sqlite3_bind_double(statement, index, number)
            case .integer(let number): code = sqlite3_bind_int64(statement, index, number)
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else { throw lastError() }
        }

        var rows: [[SQLiteValue]] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw lastError() }
            var row: [SQLiteValue] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_TEXT: row.append(.text(String(cString: sqlite3_column_text(statement, column))))
                case SQLITE_FLOAT: row.append(.real(sqlite3_column_double(statement, column)))
                case SQLITE_INTEGER: row.append(.integer(sqlite3_column_int64(statement, column)))
                default: row.append(.null)
                }
            }
            rows.append(row)
        }
        return rows
    }

    /// Runs `body` so that either all of its changes are saved or none are.
    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func lastError() -> SQLiteError {
        SQLiteError(message: String(cString: sqlite3_errmsg(handle)))
    }
}
