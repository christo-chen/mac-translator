import Foundation

actor LocalDictionary: TranslationEngine {
    /// Prefix suggestions shown while typing in the panel.
    static let candidateLimit = 5
    private let db: SQLiteDatabase
    private let exact: SQLiteStatement
    private let lemmas: SQLiteStatement
    private let relations: SQLiteStatement
    private let prefixes: SQLiteStatement
    init(path: String) throws {
        db = try SQLiteDatabase(path: path, readOnly: true)
        let fields = "word,phonetic,definition,translation,tag,exchange"
        exact = try db.prepare("SELECT \(fields) FROM entries WHERE word=? COLLATE NOCASE ORDER BY id")
        lemmas = try db.prepare("SELECT DISTINCT e.word,e.phonetic,e.definition,e.translation,e.tag,e.exchange FROM forms f JOIN entries e ON e.word=f.lemma COLLATE NOCASE WHERE f.form=? COLLATE NOCASE AND f.form<>f.lemma COLLATE NOCASE ORDER BY e.word COLLATE NOCASE,e.word")
        relations = try db.prepare("SELECT DISTINCT f.lemma,f.kind FROM forms f JOIN entries e ON e.word=f.lemma COLLATE NOCASE WHERE f.form=? COLLATE NOCASE AND f.form<>f.lemma COLLATE NOCASE ORDER BY f.lemma COLLATE NOCASE,f.kind")
        prefixes = try db.prepare("SELECT word FROM entries WHERE word>=? COLLATE NOCASE AND word<? COLLATE NOCASE GROUP BY word COLLATE NOCASE ORDER BY word COLLATE NOCASE,word LIMIT \(LocalDictionary.candidateLimit)")
        // Startup warm-up is separate from the first user query metric.
        try exact.bind(1, "hello"); _ = try exact.row(); exact.reset()
    }
    func lookup(_ input: String) throws -> DictionaryResult {
        let term = TextRouter.normalize(input)
        func fetch(_ statement: SQLiteStatement) throws -> [DictionaryEntry] {
            statement.reset(); defer { statement.reset() }
            try statement.bind(1, term)
            var entries: [DictionaryEntry] = []
            while try statement.row() {
                entries.append(DictionaryEntry(word: statement.text(0), phonetic: statement.text(1), definition: statement.text(2), translation: statement.text(3), tags: statement.text(4), exchange: statement.text(5)))
            }
            return entries
        }
        let direct = try fetch(exact), roots = try fetch(lemmas)
        relations.reset(); defer { relations.reset() }
        try relations.bind(1, term)
        var forms: [Inflection] = []
        while try relations.row() { forms.append(Inflection(lemma: relations.text(0), kind: relations.text(1))) }
        return DictionaryResult(entries: direct, lemmas: roots, relations: forms)
    }
    func candidates(_ input: String) throws -> [String] {
        let text = TextRouter.normalize(input).lowercased()
        guard !text.isEmpty else { return [] }
        prefixes.reset(); defer { prefixes.reset() }
        try prefixes.bind(1, text); try prefixes.bind(2, text + "\u{10FFFF}")
        var words: [String] = []
        while try prefixes.row() { words.append(prefixes.text(0)) }
        return words
    }
    func commonPhrases(_ word: String) throws -> [DictionaryEntry] {
        let prefix = TextRouter.normalize(word).lowercased() + " "
        let stmt = try db.prepare("SELECT word,phonetic,definition,translation,tag,exchange FROM entries WHERE word>=? COLLATE NOCASE AND word<? COLLATE NOCASE GROUP BY word COLLATE NOCASE ORDER BY length(word),word COLLATE NOCASE,word LIMIT 8")
        try stmt.bind(1, prefix); try stmt.bind(2, prefix + "\u{10FFFF}")
        var entries: [DictionaryEntry] = []
        while try stmt.row() { entries.append(DictionaryEntry(word: stmt.text(0),phonetic: stmt.text(1),definition: stmt.text(2),translation: stmt.text(3),tags: stmt.text(4),exchange: stmt.text(5))) }
        return entries
    }
    func reverseLookup(_ input: String,limit: Int = ChineseReverseIndex.panelLimit) throws -> [DictionaryEntry] {
        let started = Performance.now(); defer { Performance.shared.record(.zhReverseLookup,since: started) }
        let term = TextRouter.normalize(input),limit = min(ChineseReverseIndex.detailLimit,max(0,limit))
        guard TextRouter.route(term) == .oxford,limit > 0 else { return [] }
        let fields = "e.word,e.phonetic,e.definition,e.translation,e.tag,e.exchange"
        let terms = [term]+ChineseReverseIndex.suffixes.map { term+$0 }
        let marks = Array(repeating: "?",count: terms.count).joined(separator: ",")
        let statement = try db.prepare("SELECT \(fields),r.term,MAX(r.rank*2+CASE WHEN r.term=? THEN 1 ELSE 0 END) AS score FROM chinese_reverse r JOIN entries e ON e.word=r.word COLLATE NOCASE AND e.word=r.word COLLATE BINARY WHERE r.term IN (\(marks)) GROUP BY e.word COLLATE NOCASE ORDER BY score DESC,e.word COLLATE NOCASE,e.word LIMIT \(limit)")
        try statement.bind(1,term)
        for (index,value) in terms.enumerated() { try statement.bind(Int32(index+2),value) }
        var result: [DictionaryEntry] = []
        while try statement.row() { result.append(DictionaryEntry(word: statement.text(0),phonetic: statement.text(1),definition: statement.text(2),translation: statement.text(3),tags: statement.text(4),exchange: statement.text(5),matchedMeaning: statement.text(6))) }
        return result
    }
    /// Batch morphology lookup on the dictionary actor; no language-model stemming guesses.
    func collectedWords(_ words: Set<String>) throws -> Set<String> {
        let statement = try db.prepare("SELECT 1 FROM entries WHERE word=? COLLATE NOCASE LIMIT 1")
        var found = Set<String>()
        for word in words { statement.reset(); try statement.bind(1,word); if try statement.row() { found.insert(word.lowercased()) } }
        return found
    }
    func wordForms(_ words: Set<String>) throws -> [String: Set<String>] {
        let stmt = try db.prepare("SELECT lemma FROM forms WHERE form=? COLLATE NOCASE")
        var output: [String: Set<String>] = [:]
        for word in words {
            stmt.reset(); try stmt.bind(1, word)
            var roots: Set<String> = [word.lowercased()]
            while try stmt.row() { roots.insert(stmt.text(0).lowercased()) }
            output[word.lowercased()] = roots
        }
        return output
    }
    func events(for request: EngineRequest) -> AsyncThrowingStream<EngineEvent, Error> {
        AsyncThrowingStream { stream in
            do { stream.yield(.dictionary(try lookup(request.text))); stream.yield(.finished); stream.finish() }
            catch { stream.finish(throwing: error) }
        }
    }
}
