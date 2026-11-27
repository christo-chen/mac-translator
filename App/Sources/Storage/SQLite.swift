import Foundation
import SQLite3

struct AppFailure: Error, LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class SQLiteDatabase {
    let handle: OpaquePointer
    init(path: String, readOnly: Bool = false) throws {
        var pointer: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(path, &pointer, flags, nil)
        guard code == SQLITE_OK, let pointer else {
            if let pointer { sqlite3_close(pointer) }
            throw AppFailure("无法打开数据库（SQLite \(code)）")
        }
        handle = pointer
        sqlite3_busy_timeout(handle, 3000)
    }
    deinit { sqlite3_close(handle) }
    func check(_ code: Int32, expected: Int32 = SQLITE_OK) throws {
        guard code == expected else { throw AppFailure("数据库操作失败（SQLite \(code)）") }
    }
    func exec(_ sql: String) throws { try check(sqlite3_exec(handle, sql, nil, nil, nil)) }
    func prepare(_ sql: String) throws -> SQLiteStatement { try SQLiteStatement(db: self, sql: sql) }
    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }
}

final class SQLiteStatement {
    private let db: SQLiteDatabase
    let handle: OpaquePointer
    init(db: SQLiteDatabase, sql: String) throws {
        self.db = db
        var pointer: OpaquePointer?
        try db.check(sqlite3_prepare_v2(db.handle, sql, -1, &pointer, nil))
        guard let pointer else { throw AppFailure("数据库语句为空") }
        handle = pointer
    }
    deinit { sqlite3_finalize(handle) }
    func reset() { sqlite3_reset(handle); sqlite3_clear_bindings(handle) }
    func bind(_ index: Int32, _ value: String) throws {
        try db.check(sqlite3_bind_text(handle, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
    }
    func bind(_ index: Int32, _ value: Double) throws { try db.check(sqlite3_bind_double(handle, index, value)) }
    func bind(_ index: Int32, _ value: Int) throws { try db.check(sqlite3_bind_int64(handle, index, Int64(value))) }
    func row() throws -> Bool {
        let code = sqlite3_step(handle)
        if code == SQLITE_ROW { return true }
        try db.check(code, expected: SQLITE_DONE)
        return false
    }
    func execute() throws { defer { reset() }; try db.check(sqlite3_step(handle), expected: SQLITE_DONE) }
    func text(_ index: Int32) -> String { sqlite3_column_text(handle, index).map { String(cString: $0) } ?? "" }
    func int(_ index: Int32) -> Int { Int(sqlite3_column_int64(handle, index)) }
    func double(_ index: Int32) -> Double { sqlite3_column_double(handle, index) }
}
