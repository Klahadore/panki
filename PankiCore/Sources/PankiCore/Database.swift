import Foundation
import SQLite3

public struct DatabaseError: Error, LocalizedError, Equatable {
    public let code: Int32
    public let message: String
    public var errorDescription: String? { "Database error \(code): \(message)" }
}

/// Something that can be bound to a `?` in a statement.
protocol DatabaseValue {
    func bind(to statement: OpaquePointer?, at index: Int32) -> Int32
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

extension Int64: DatabaseValue {
    func bind(to statement: OpaquePointer?, at index: Int32) -> Int32 {
        sqlite3_bind_int64(statement, index, self)
    }
}

extension Int: DatabaseValue {
    func bind(to statement: OpaquePointer?, at index: Int32) -> Int32 {
        sqlite3_bind_int64(statement, index, Int64(self))
    }
}

extension Bool: DatabaseValue {
    func bind(to statement: OpaquePointer?, at index: Int32) -> Int32 {
        sqlite3_bind_int64(statement, index, self ? 1 : 0)
    }
}

extension Double: DatabaseValue {
    func bind(to statement: OpaquePointer?, at index: Int32) -> Int32 {
        sqlite3_bind_double(statement, index, self)
    }
}

extension String: DatabaseValue {
    func bind(to statement: OpaquePointer?, at index: Int32) -> Int32 {
        sqlite3_bind_text(statement, index, self, -1, transient)
    }
}

extension Date: DatabaseValue {
    func bind(to statement: OpaquePointer?, at index: Int32) -> Int32 {
        sqlite3_bind_double(statement, index, timeIntervalSince1970)
    }
}

/// One result row. Columns are read by position.
struct Row {
    let statement: OpaquePointer?

    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func bool(_ column: Int32) -> Bool { sqlite3_column_int64(statement, column) != 0 }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func optionalDouble(_ column: Int32) -> Double? { isNull(column) ? nil : double(column) }
    func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: double(column)) }
    func optionalDate(_ column: Int32) -> Date? { isNull(column) ? nil : date(column) }
    func string(_ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
}

/// A thin wrapper over the system SQLite.
final class Database {
    private var handle: OpaquePointer?
    private var transactionDepth = 0

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let error = lastError()
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
        sqlite3_busy_timeout(handle, 2000)
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA journal_mode = WAL")
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// Runs one or more statements that take no parameters.
    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    /// Runs a statement and returns the rowid of the last inserted row.
    @discardableResult
    func run(_ sql: String, _ values: [DatabaseValue?] = []) throws -> Int64 {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW { result = sqlite3_step(statement) }
        guard result == SQLITE_DONE else { throw lastError() }
        return sqlite3_last_insert_rowid(handle)
    }

    func query<T>(_ sql: String, _ values: [DatabaseValue?] = [], _ map: (Row) throws -> T) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw lastError() }
            rows.append(try map(Row(statement: statement)))
        }
        return rows
    }

    func count(_ sql: String, _ values: [DatabaseValue?] = []) throws -> Int {
        try query(sql, values) { $0.int(0) }.first ?? 0
    }

    /// All-or-nothing. Nested calls join the outer transaction.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        if transactionDepth > 0 { return try body() }
        try execute("BEGIN IMMEDIATE")
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ values: [DatabaseValue?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError() }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result = value?.bind(to: statement, at: index) ?? sqlite3_bind_null(statement, index)
            guard result == SQLITE_OK else {
                let error = lastError()
                sqlite3_finalize(statement)
                throw error
            }
        }
        return statement
    }

    private func lastError() -> DatabaseError {
        DatabaseError(
            code: sqlite3_errcode(handle),
            message: handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "unknown error"
        )
    }
}
