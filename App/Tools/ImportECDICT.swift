import Foundation
import SQLite3
import Darwin

struct SpikeError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class Database {
    let handle: OpaquePointer
    init(_ path: String, readOnly: Bool) throws {
        var pointer: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let code = sqlite3_open_v2(path, &pointer, flags, nil)
        guard code == SQLITE_OK, let pointer else {
            let message = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "no database handle"
            if let pointer { sqlite3_close(pointer) }
            throw SpikeError("SQLite open failed (\(code)): \(message)")
        }
        handle = pointer
    }
    deinit { sqlite3_close(handle) }
    func check(_ code: Int32, expected: Int32 = SQLITE_OK) throws {
        guard code == expected else { throw SpikeError("SQLite (\(code)): \(String(cString: sqlite3_errmsg(handle)))") }
    }
    func exec(_ sql: String) throws { try check(sqlite3_exec(handle, sql, nil, nil, nil)) }
    func prepare(_ sql: String) throws -> Statement { try Statement(self, sql) }
}

final class Statement {
    let db: Database
    let handle: OpaquePointer
    init(_ db: Database, _ sql: String) throws {
        self.db = db
        var pointer: OpaquePointer?
        try db.check(sqlite3_prepare_v2(db.handle, sql, -1, &pointer, nil))
        guard let pointer else { throw SpikeError("Empty SQLite statement") }
        handle = pointer
    }
    deinit { sqlite3_finalize(handle) }
    func bind(_ index: Int32, _ value: String) throws {
        try db.check(sqlite3_bind_text(handle, index, value, -1, transient))
    }
    func reset() {
        sqlite3_reset(handle)
        sqlite3_clear_bindings(handle)
    }
    func row() throws -> Bool {
        let code = sqlite3_step(handle)
        if code == SQLITE_ROW { return true }
        try db.check(code, expected: SQLITE_DONE)
        return false
    }
    func execute() throws {
        try db.check(sqlite3_step(handle), expected: SQLITE_DONE)
        reset()
    }
    func text(_ index: Int32) -> String {
        sqlite3_column_text(handle, index).map { String(cString: $0) } ?? ""
    }
}

// RFC 4180 quoting: embedded commas/newlines, CRLF and doubled quote escapes.
// The entire source is read once; import time is separate from lookup timings.
func readCSV(_ url: URL, consume: ([String]) throws -> Void) throws {
    let bytes = Array(try Data(contentsOf: url, options: .mappedIfSafe))
    var fields: [String] = []
    var field: [UInt8] = []
    var quoted = false
    var closedQuote = false
    var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    func finishField() throws {
        guard let value = String(bytes: field, encoding: .utf8) else { throw SpikeError("CSV contains invalid UTF-8") }
        fields.append(value)
        field.removeAll(keepingCapacity: true)
        closedQuote = false
    }
    while index < bytes.count {
        let byte = bytes[index]
        if quoted {
            if byte == 34 {
                if index + 1 < bytes.count && bytes[index + 1] == 34 {
                    field.append(34)
                    index += 1
                } else { quoted = false; closedQuote = true }
            } else { field.append(byte) }
        } else if byte == 44 {
            try finishField()
        } else if byte == 10 || byte == 13 {
            try finishField()
            try consume(fields)
            fields.removeAll(keepingCapacity: true)
            if byte == 13 && index + 1 < bytes.count && bytes[index + 1] == 10 { index += 1 }
        } else if byte == 34 && field.isEmpty && !closedQuote {
            quoted = true
        } else {
            guard !closedQuote && byte != 34 else { throw SpikeError("Malformed CSV quote at byte \(index)") }
            field.append(byte)
        }
        index += 1
    }
    guard !quoted else { throw SpikeError("Unclosed CSV quote") }
    if !field.isEmpty || !fields.isEmpty || closedQuote {
        try finishField()
        try consume(fields)
    }
}

func emit(_ value: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

func importCSV(_ csv: String, _ output: String) throws {
    guard !FileManager.default.fileExists(atPath: output) else { throw SpikeError("Refusing to overwrite existing database: \(output)") }
    guard FileManager.default.fileExists(atPath: csv) else { throw SpikeError("CSV not found: \(csv)") }
    let started = DispatchTime.now().uptimeNanoseconds
    let columns = ["word", "phonetic", "definition", "translation", "pos", "collins", "oxford", "tag", "bnc", "frq", "exchange", "detail", "audio"]
    let db = try Database(output, readOnly: false)
    var complete = false
    defer { if !complete { try? FileManager.default.removeItem(atPath: output) } }
    try db.exec("PRAGMA journal_mode=DELETE; PRAGMA synchronous=NORMAL; BEGIN IMMEDIATE;")
    try db.exec("CREATE TABLE entries (id INTEGER PRIMARY KEY, " + columns.map { "\($0) TEXT NOT NULL" }.joined(separator: ", ") + ");")
    try db.exec("CREATE TABLE forms (form TEXT COLLATE NOCASE NOT NULL, lemma TEXT COLLATE NOCASE NOT NULL, kind TEXT NOT NULL, PRIMARY KEY(form, lemma, kind)) WITHOUT ROWID;")
    let entry = try db.prepare("INSERT INTO entries (\(columns.joined(separator: ","))) VALUES (\(Array(repeating: "?", count: columns.count).joined(separator: ",")))")
    try db.exec("CREATE TABLE chinese_reverse (term TEXT NOT NULL, word TEXT COLLATE NOCASE NOT NULL, rank INTEGER NOT NULL, PRIMARY KEY(term,word)) WITHOUT ROWID;")
    let reverse = try db.prepare("INSERT OR IGNORE INTO chinese_reverse(term,word,rank) VALUES(?,?,?)")
    var reverseCount = 0
    let form = try db.prepare("INSERT OR IGNORE INTO forms(form,lemma,kind) VALUES(?,?,?)")
    var header: [String]?
    var count = 0
    var records = 0
    var emptyWords = 0
    var ignoredExchange = 0
    var headerIndices: [Int] = []
    try readCSV(URL(fileURLWithPath: csv)) { row in
        records += 1
        if header == nil {
            guard Set(row).count == row.count, columns.allSatisfy({ row.contains($0) }) else { throw SpikeError("Unexpected ECDICT CSV header") }
            header = row
            headerIndices = columns.map { row.firstIndex(of: $0)! }
            return
        }
        if row == [""] { return }
        guard row.count == header!.count else { throw SpikeError("CSV record \(records): expected \(header!.count) fields, got \(row.count)") }
        var values = headerIndices.map { row[$0] }
        values[0] = values[0].trimmingCharacters(in: .whitespacesAndNewlines)
        if values[0].isEmpty { emptyWords += 1; return }
        for (index, value) in values.enumerated() { try entry.bind(Int32(index + 1), value) }
        try entry.execute()
        count += 1
        let word = values[0]
        if ChineseReverseIndex.eligible(word: word,collins: values[5],oxford: values[6],tag: values[7],bnc: values[8],frq: values[9]) {
            for item in ChineseReverseIndex.terms(values[3]) {
                let rank = ChineseReverseIndex.rank(collins: values[5],oxford: values[6],bnc: values[8],frq: values[9],position: item.position,occurrences: item.occurrences)
                try reverse.bind(1,item.term); try reverse.bind(2,word); try reverse.bind(3,String(rank)); try reverse.execute()
                reverseCount += Int(sqlite3_changes(db.handle))
            }
        }
        for part in values[10].split(separator: "/") {
            let pair = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { ignoredExchange += 1; continue }
            let kind = String(pair[0])
            // '1' describes the source word's relationship to its lemma, not a word.
            if kind == "1" { continue }
            guard ["p", "d", "i", "3", "r", "t", "s", "0"].contains(kind) else { ignoredExchange += 1; continue }
            for variant in pair[1].split(separator: ",") {
                let text = variant.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { continue }
                // '0' points from the current (inflected) row to its lemma.
                let (inflection, lemma) = kind == "0" ? (word, text) : (text, word)
                try form.bind(1, inflection)
                try form.bind(2, lemma)
                try form.bind(3, kind)
                try form.execute()
            }
        }
    }
    guard count > 0 else { throw SpikeError("CSV contains no entries") }
    try db.exec("CREATE INDEX idx_entries_word_nocase ON entries(word COLLATE NOCASE); CREATE INDEX idx_chinese_reverse_rank ON chinese_reverse(term,rank DESC,word); PRAGMA user_version=\(ChineseReverseIndex.schemaVersion); COMMIT; ANALYZE;")
    let integrity = try db.prepare("PRAGMA integrity_check")
    guard try integrity.row(), integrity.text(0) == "ok" else { throw SpikeError("SQLite integrity check failed") }
    let forms = try db.prepare("SELECT count(*) FROM forms")
    _ = try forms.row()
    let missing = try db.prepare("SELECT count(*) FROM forms f WHERE NOT EXISTS (SELECT 1 FROM entries e WHERE e.word=f.lemma COLLATE NOCASE)")
    _ = try missing.row()
    let size = try FileManager.default.attributesOfItem(atPath: output)[.size] as! NSNumber
    complete = true
    try emit(["date_utc": ISO8601DateFormatter().string(from: Date()), "entries": count,
              "forms": Int(forms.text(0))!, "unresolved_form_rows": Int(missing.text(0))!,
              "skipped_empty_words": emptyWords, "unrecognized_exchange_parts": ignoredExchange,
              "schema_version": ChineseReverseIndex.schemaVersion, "chinese_reverse_rows": reverseCount, "database_bytes": size, "import_seconds": Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9])
}

// App build tool; the original spike remains unchanged.
@main struct ImportECDICT {
static func main() {
do {
    guard CommandLine.arguments.count == 3 else { throw SpikeError("Usage: import-ecdict CSV OUTPUT") }
    try importCSV(CommandLine.arguments[1], CommandLine.arguments[2])
} catch {
    FileHandle.standardError.write(Data("ECDICT import failed: \(error)\n".utf8))
    exit(1)
}

}
}
