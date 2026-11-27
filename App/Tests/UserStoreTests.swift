import XCTest
import Foundation

final class UserStoreTests: XCTestCase {
    func testHistoryPolicy() {
        XCTAssertFalse(HistoryPolicy.shouldRecord(text: "a", elapsed: 1.49, submitted: false, enabled: true))
        XCTAssertTrue(HistoryPolicy.shouldRecord(text: "a", elapsed: 1.5, submitted: false, enabled: true))
        XCTAssertTrue(HistoryPolicy.shouldRecord(text: "a", elapsed: 0, submitted: true, enabled: true))
        XCTAssertFalse(HistoryPolicy.shouldRecord(text: "a", elapsed: 5, submitted: true, enabled: false))
        XCTAssertFalse(HistoryPolicy.shouldRecord(text: "  ", elapsed: 5, submitted: true, enabled: true))
    }
    func testReopenPersistence() async throws {
        let path = try testDatabasePath()
        var store: UserStore? = try UserStore(path: path)
        try await store?.record(text: "hello", result: "你好", kind: "lookup", elapsed: 2, submitted: false)
        try await store?.toggleFavorite(text: "hello", result: "你好")
        store = nil
        let reopened = try UserStore(path: path)
        let history = try await reopened.history(), words = try await reopened.favorites()
        XCTAssertEqual(history.map(\.text), ["hello"]); XCTAssertEqual(words.map(\.text), ["hello"])
        let db = try SQLiteDatabase(path: path), version = try db.prepare("PRAGMA user_version"); _ = try version.row()
        XCTAssertEqual(version.int(0), UserStore.schemaVersion)
    }
    func testMigrationFromVersionOneKeepsRecords() async throws {
        let path = try testDatabasePath()
        do {
            let db = try SQLiteDatabase(path: path)
            try db.exec("CREATE TABLE history(id INTEGER PRIMARY KEY AUTOINCREMENT,text TEXT NOT NULL,result TEXT NOT NULL,created REAL NOT NULL); CREATE TABLE favorites(text TEXT PRIMARY KEY,result TEXT NOT NULL,created REAL NOT NULL); INSERT INTO history(text,result,created) VALUES('old','旧记录',1); INSERT INTO favorites VALUES('saved','收藏',1); PRAGMA user_version=1")
        }
        let store = try UserStore(path: path), history = try await store.history(), words = try await store.favorites()
        XCTAssertEqual(history.first?.kind, "lookup"); XCTAssertEqual(history.first?.result, "旧记录"); XCTAssertEqual(words.first?.text, "saved")
        try await store.setHistoryEnabled(false); let enabled = try await store.historyEnabled(); XCTAssertFalse(enabled)
    }
    func testFutureSchemaRejectedWithoutResetting() throws {
        let path = try testDatabasePath()
        let db = try SQLiteDatabase(path: path); try db.exec("PRAGMA user_version=99")
        XCTAssertThrowsError(try UserStore(path: path))
        let version = try db.prepare("PRAGMA user_version"); _ = try version.row(); XCTAssertEqual(version.int(0), 99)
    }
    func testSearchOrderingDeleteClearAndDeduplication() async throws {
        let store = try UserStore(path: testDatabasePath())
        for (i, term) in ["apple", "banana", "APPLE test"].enumerated() {
            try await store.record(text: term, result: "释义", kind: "lookup", elapsed: 2, submitted: false, now: Date(timeIntervalSince1970: Double(i)))
        }
        let all = try await store.history(); XCTAssertEqual(all.map(\.text), ["APPLE test", "banana", "apple"])
        let matches = try await store.history(search: "apple"); XCTAssertEqual(matches.count, 2)
        try await store.record(text: "apple", result: "更新", kind: "lookup", elapsed: 0, submitted: true, now: Date(timeIntervalSince1970: 10))
        let updated = try await store.history(); XCTAssertEqual(updated.count, 3); XCTAssertEqual(updated.first?.result, "更新")
        try await store.deleteHistory(updated[0].id); let remaining = try await store.history(); XCTAssertEqual(remaining.count, 2)
        try await store.clearHistory(); let empty = try await store.history(); XCTAssertTrue(empty.isEmpty)
    }
    func testDisabledHistoryPersistsAndWritesNothing() async throws {
        let path = try testDatabasePath(), store = try UserStore(path: path)
        try await store.setHistoryEnabled(false)
        let recorded = try await store.record(text: "private", result: "result", kind: "lookup", elapsed: 10, submitted: true)
        XCTAssertFalse(recorded)
        let reopened = try UserStore(path: path), enabled = try await reopened.historyEnabled(), rows = try await reopened.history()
        XCTAssertFalse(enabled); XCTAssertTrue(rows.isEmpty)
    }
    func testFavoriteToggleSearchDeleteAndCSV() async throws {
        let store = try UserStore(path: testDatabasePath())
        let added = try await store.toggleFavorite(text: "hello", result: "你好\n含逗号,与\"引号\"", now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(added)
        let matches = try await store.favorites(search: "HELLO"); XCTAssertEqual(matches.count, 1)
        let csv = try await store.exportCSV()
        XCTAssertEqual(csv, "word,definition,created_at\r\n\"hello\",\"你好\n含逗号,与\"\"引号\"\"\",\"1970-01-01T00:00:00Z\"\r\n")
        let removed = try await store.toggleFavorite(text: "hello", result: "ignored"); XCTAssertFalse(removed)
        _ = try await store.toggleFavorite(text: "new", result: "新"); try await store.deleteFavorite("new")
        let empty = try await store.favorites(); XCTAssertTrue(empty.isEmpty)
    }
}
