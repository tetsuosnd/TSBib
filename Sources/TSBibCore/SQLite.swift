import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { "SQLite: \(message)" }
}

/// Minimal wrapper around the system SQLite library.
public final class SQLiteDB {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let error = lastError("open \(path)")
            sqlite3_close_v2(handle)
            throw error
        }
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit { sqlite3_close_v2(handle) }

    private func lastError(_ context: String) -> SQLiteError {
        SQLiteError(message: "\(String(cString: sqlite3_errmsg(handle))) [\(context)]")
    }

    public func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError(sql) }
    }

    public func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(sql)
        }
        return Statement(stmt, db: self)
    }

    public func query<T>(_ sql: String, _ params: [Value] = [], _ map: (Row) throws -> T) throws -> [T] {
        let stmt = try prepare(sql)
        try stmt.bind(params)
        var out: [T] = []
        while try stmt.step() { out.append(try map(Row(stmt: stmt.stmt))) }
        return out
    }

    public func scalar(_ sql: String, _ params: [Value] = []) throws -> Int {
        try query(sql, params) { $0.int(0) ?? 0 }.first ?? 0
    }

    public func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public enum Value {
        case text(String?)
        case int(Int?)
    }

    public struct Row {
        let stmt: OpaquePointer
        public func text(_ i: Int32) -> String? {
            sqlite3_column_text(stmt, i).map { String(cString: $0) }
        }
        public func int(_ i: Int32) -> Int? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, i))
        }
        public func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    }

    public final class Statement {
        let stmt: OpaquePointer
        private let db: SQLiteDB
        init(_ stmt: OpaquePointer, db: SQLiteDB) { self.stmt = stmt; self.db = db }
        deinit { sqlite3_finalize(stmt) }

        func bind(_ params: [Value]) throws {
            for (i, p) in params.enumerated() {
                let n = Int32(i + 1)
                let rc: Int32
                switch p {
                case .text(let s?): rc = sqlite3_bind_text(stmt, n, s, -1, SQLiteDB.transient)
                case .int(let v?): rc = sqlite3_bind_int64(stmt, n, Int64(v))
                case .text(nil), .int(nil): rc = sqlite3_bind_null(stmt, n)
                }
                guard rc == SQLITE_OK else { throw db.lastError("bind \(n)") }
            }
        }

        func step() throws -> Bool {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw db.lastError("step")
            }
        }

        /// Runs a statement that returns no rows, then resets it for reuse.
        public func run(_ params: Value...) throws {
            try bind(params)
            while try step() {}
            sqlite3_reset(stmt)
        }
    }
}
