import Foundation

struct HistoryRecord: Identifiable, Equatable, Sendable {
    let id: Int
    let text: String
    let result: String
    let created: Date
    let kind: String
    var resultIsPlain = false
    var plainResult: String { resultIsPlain ? result : MarkdownPlainText.clean(result) }
}
struct SavedWord: Identifiable, Equatable, Sendable {
    var plainResult: String { MarkdownPlainText.clean(result) }
    var id: String { text }
    let text: String
    let result: String
    let created: Date
}
enum HistoryPolicy {
    static func shouldRecord(text: String, elapsed: TimeInterval, submitted: Bool, enabled: Bool) -> Bool {
        enabled && !TextRouter.normalize(text).isEmpty && (submitted || elapsed >= 1.5)
    }
}
actor UserStore {
    static let schemaVersion = 2
    private static let plainKindPrefix = "plain-v1:"
    private let db: SQLiteDatabase
    init(path: String) throws {
        let connection = try SQLiteDatabase(path: path)
        db = connection
        try connection.exec("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON")
        let version = try connection.prepare("PRAGMA user_version"); _ = try version.row(); let old = version.int(0); version.reset()
        guard old <= Self.schemaVersion else { throw AppFailure("用户库版本高于当前 App，请使用较新版本打开") }
        try connection.transaction {
            if old < 1 {
                try connection.exec("CREATE TABLE history(id INTEGER PRIMARY KEY AUTOINCREMENT,text TEXT NOT NULL,result TEXT NOT NULL,created REAL NOT NULL); CREATE TABLE favorites(text TEXT PRIMARY KEY,result TEXT NOT NULL,created REAL NOT NULL); PRAGMA user_version=1")
            }
            if old < 2 {
                try connection.exec("ALTER TABLE history ADD COLUMN kind TEXT NOT NULL DEFAULT 'lookup'; CREATE INDEX history_created ON history(created DESC,id DESC); CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT NOT NULL); PRAGMA user_version=2")
            }
        }
    }
    func historyEnabled() throws -> Bool {
        let statement = try db.prepare("SELECT value FROM settings WHERE key='history_enabled'")
        return try !statement.row() || statement.text(0) != "0"
    }
    func setHistoryEnabled(_ enabled: Bool) throws {
        let statement = try db.prepare("INSERT INTO settings(key,value) VALUES('history_enabled',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value")
        try statement.bind(1, enabled ? "1" : "0"); try statement.execute()
    }
    @discardableResult func record(text: String, result: String, kind: String, elapsed: TimeInterval, submitted: Bool, now: Date = Date(), resultIsPlain: Bool = false) throws -> Bool {
        let term = TextRouter.normalize(text)
        guard HistoryPolicy.shouldRecord(text: term, elapsed: elapsed, submitted: submitted, enabled: try historyEnabled()) else { return false }
        let result = resultIsPlain ? result : MarkdownPlainText.clean(result)
        let storedKind = Self.plainKindPrefix+kind
        // One row per normalized source; revisiting moves it to the top and refreshes its saved result.
        try db.transaction {
            let find = try db.prepare("SELECT id FROM history WHERE text=? ORDER BY created DESC,id DESC LIMIT 1")
            try find.bind(1, term)
            if try find.row() {
                let id = find.int(0); find.reset()
                let update = try db.prepare("UPDATE history SET result=?,kind=?,created=? WHERE id=?")
                try update.bind(1, result); try update.bind(2, storedKind); try update.bind(3, now.timeIntervalSince1970); try update.bind(4, id); try update.execute()
            } else {
                let insert = try db.prepare("INSERT INTO history(text,result,created,kind) VALUES(?,?,?,?)")
                try insert.bind(1, term); try insert.bind(2, result); try insert.bind(3, now.timeIntervalSince1970); try insert.bind(4, storedKind); try insert.execute()
            }
        }
        return true
    }
    func history(search: String = "") throws -> [HistoryRecord] {
        let statement = try db.prepare("SELECT id,text,result,created,kind FROM history WHERE instr(lower(text),lower(?))>0 OR instr(lower(result),lower(?))>0 ORDER BY created DESC,id DESC")
        try statement.bind(1, search); try statement.bind(2, search)
        var records: [HistoryRecord] = []
        while try statement.row() {
            let stored = statement.text(4),plain = stored.hasPrefix(Self.plainKindPrefix)
            let kind = plain ? String(stored.dropFirst(Self.plainKindPrefix.count)) : stored
            records.append(HistoryRecord(id: statement.int(0),text: statement.text(1),result: statement.text(2),created: Date(timeIntervalSince1970: statement.double(3)),kind: kind,resultIsPlain: plain))
        }
        return records
    }
    func deleteHistory(_ id: Int) throws {
        let statement = try db.prepare("DELETE FROM history WHERE id=?"); try statement.bind(1, id); try statement.execute()
    }
    func clearHistory() throws { try db.exec("DELETE FROM history") }
    func favorites(search: String = "") throws -> [SavedWord] {
        let statement = try db.prepare("SELECT text,result,created FROM favorites WHERE instr(lower(text),lower(?))>0 OR instr(lower(result),lower(?))>0 ORDER BY created DESC,text")
        try statement.bind(1, search); try statement.bind(2, search)
        var records: [SavedWord] = []
        while try statement.row() { records.append(SavedWord(text: statement.text(0), result: statement.text(1), created: Date(timeIntervalSince1970: statement.double(2)))) }
        return records
    }
    func isFavorite(_ text: String) throws -> Bool {
        let statement = try db.prepare("SELECT 1 FROM favorites WHERE text=?")
        try statement.bind(1, TextRouter.normalize(text)); return try statement.row()
    }
    @discardableResult func toggleFavorite(text: String, result: String, now: Date = Date()) throws -> Bool {
        let term = TextRouter.normalize(text)
        guard !term.isEmpty else { return false }
        if try isFavorite(term) { try deleteFavorite(term); return false }
        let insert = try db.prepare("INSERT INTO favorites(text,result,created) VALUES(?,?,?)")
        try insert.bind(1, term); try insert.bind(2, result); try insert.bind(3, now.timeIntervalSince1970); try insert.execute(); return true
    }
    func deleteFavorite(_ text: String) throws {
        let statement = try db.prepare("DELETE FROM favorites WHERE text=?"); try statement.bind(1, text); try statement.execute()
    }
    func exportCSV() throws -> String { Self.csv(try favorites()) }
    static func csv(_ words: [SavedWord]) -> String {
        func field(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let date = ISO8601DateFormatter()
        return "word,definition,created_at\r\n" + words.map { [field($0.text),field($0.plainResult),field(date.string(from: $0.created))].joined(separator: ",") + "\r\n" }.joined()
    }
}
