import Foundation
import CryptoKit

enum StoragePaths {
    static func directory(_ kind: FileManager.SearchPathDirectory) throws -> URL {
        let url = try FileManager.default.url(for: kind, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("com.cwz.mac-translator", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
struct CacheKey: Equatable {
    let model: String
    let direction: TranslationDirection
    let promptVersion: String
    let text: String
    init(text: String, direction: TranslationDirection, model: String = DeepSeekEngine.model, promptVersion: String = TranslationPrompt.version) {
        self.model = model; self.direction = direction; self.promptVersion = promptVersion; self.text = TextRouter.normalize(text)
    }
    var digest: String {
        let data = try! JSONEncoder().encode([model, direction.rawValue, promptVersion, text])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
actor TranslationCache {
    private let db: SQLiteDatabase
    private let limit: Int
    private var access: Int
    init(path: String, limit: Int = 5000) throws {
        db = try SQLiteDatabase(path: path); self.limit = max(1, limit)
        try db.exec("CREATE TABLE IF NOT EXISTS translations (key TEXT PRIMARY KEY, value TEXT NOT NULL, accessed INTEGER NOT NULL)")
        let stmt = try db.prepare("SELECT COALESCE(MAX(accessed),0) FROM translations"); _ = try stmt.row(); access = stmt.int(0)
    }
    func get(_ key: CacheKey) throws -> String? {
        let stmt = try db.prepare("SELECT value FROM translations WHERE key=?")
        try stmt.bind(1, key.digest)
        guard try stmt.row() else { return nil }
        let value = stmt.text(0); access += 1
        let touch = try db.prepare("UPDATE translations SET accessed=? WHERE key=?")
        try touch.bind(1, access); try touch.bind(2, key.digest); try touch.execute()
        return value
    }
    func put(_ key: CacheKey, value: String) throws {
        guard !value.isEmpty else { return }; access += 1
        try db.transaction {
            let stmt = try db.prepare("INSERT INTO translations(key,value,accessed) VALUES(?,?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value,accessed=excluded.accessed")
            try stmt.bind(1, key.digest); try stmt.bind(2, value); try stmt.bind(3, access); try stmt.execute()
            let trim = try db.prepare("DELETE FROM translations WHERE key IN (SELECT key FROM translations ORDER BY accessed DESC,key LIMIT -1 OFFSET ?)")
            try trim.bind(1, limit); try trim.execute()
        }
    }
    func clear() throws { try db.exec("DELETE FROM translations") }
}
