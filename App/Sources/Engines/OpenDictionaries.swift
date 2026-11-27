import Foundation

enum OpenDictionarySchema {
    static let version = 1
    static func open(_ path: String?) -> SQLiteDatabase? {
        guard let path,let db = try? SQLiteDatabase(path: path,readOnly: true),let statement = try? db.prepare("PRAGMA user_version"),
              (try? statement.row()) == true,statement.int(0) == version else { return nil }
        return db
    }
}

actor WordNetDictionary {
    static let unavailable = WordNetDictionary()
    static let bundled = WordNetDictionary(path: Bundle.main.url(forResource: "wordnet",withExtension: "sqlite")?.path)
    private let db: SQLiteDatabase?
    init(path: String? = nil) { db = OpenDictionarySchema.open(path) }
    private func senses(_ word: String,lemmas: Set<String>,limit: Int) throws -> [(String,String,String,String?)] {
        guard let db else { return [] }
        let ordered = lemmas.filter { $0.lowercased() != word.lowercased() }.sorted() + [word]
        let statement = try db.prepare("SELECT y.id,y.pos,y.definition,x.text FROM lexical_entries e JOIN senses s ON s.entry_id=e.id JOIN synsets y ON y.id=s.synset_id LEFT JOIN examples x ON x.synset_id=y.id WHERE e.lemma=? COLLATE NOCASE ORDER BY s.ordinal,e.id LIMIT ?")
        var output: [(String,String,String,String?)] = [],seen = Set<String>()
        for lemma in ordered {
            statement.reset(); try statement.bind(1,lemma); try statement.bind(2,limit)
            while try statement.row() {
                if seen.insert(statement.text(0)).inserted {
                    let example = statement.text(3)
                    output.append((statement.text(0),statement.text(1),statement.text(2),example.isEmpty ? nil : example))
                }
                if output.count == limit { return output }
            }
        }
        return output
    }
    func definitions(_ word: String,lemmas: Set<String> = []) -> [EnglishDictionaryFormatter.Part] {
        guard db != nil else { return [] }
        let start = Performance.now(); defer { Performance.shared.record(.wordNetDefinition,since: start) }
        let values = (try? senses(word,lemmas: lemmas,limit: 6)) ?? []
        let names = ["n":"noun","v":"verb","a":"adjective","s":"adjective","r":"adverb"]
        var parts: [EnglishDictionaryFormatter.Part] = []
        for (_,pos,definition,example) in values {
            let name = names[pos] ?? pos,sense = EnglishDictionaryFormatter.Sense(definition: definition,example: example)
            if let index = parts.firstIndex(where: { $0.name == name }) {
                parts[index] = .init(name: name,senses: parts[index].senses + [sense])
            } else { parts.append(.init(name: name,senses: [sense])) }
        }
        return parts
    }
    func synonyms(_ word: String,lemmas: Set<String> = []) -> [ThesaurusFormatter.Group] {
        guard let db else { return [] }
        let start = Performance.now(); defer { Performance.shared.record(.wordNetSynonyms,since: start) }
        let excluded = Set((Array(lemmas)+[word]).map { $0.lowercased() })
        guard let candidates = try? senses(word,lemmas: lemmas,limit: 36),
              let statement = try? db.prepare("SELECT DISTINCT e.lemma FROM senses s JOIN lexical_entries e ON e.id=s.entry_id WHERE s.synset_id=? ORDER BY e.lemma COLLATE NOCASE") else { return [] }
        var groups: [ThesaurusFormatter.Group] = []
        for (identifier,_,definition,_) in candidates {
            statement.reset(); try? statement.bind(1,identifier)
            var words: [String] = [],seen = excluded
            while (try? statement.row()) == true {
                let value = statement.text(0)
                if seen.insert(value.lowercased()).inserted { words.append(value) }
                if words.count == ThesaurusFormatter.wordsPerGroup { break }
            }
            if !words.isEmpty { groups.append(.init(sense: definition,words: words)) }
            if groups.count == ThesaurusFormatter.groupLimit { break }
        }
        return groups
    }
}

struct CEDICTEntry: Equatable,Sendable {
    let traditional: String,simplified: String,pinyin: String
    let definitions: [String]
}
actor CEDICTDictionary {
    static let unavailable = CEDICTDictionary()
    static let bundled = CEDICTDictionary(path: Bundle.main.url(forResource: "cedict",withExtension: "sqlite")?.path)
    private let db: SQLiteDatabase?
    init(path: String? = nil) { db = OpenDictionarySchema.open(path) }
    func lookup(_ text: String) -> [CEDICTEntry] {
        guard let db else { return [] }
        let start = Performance.now(); defer { Performance.shared.record(.cedictLookup,since: start) }
        guard let statement = try? db.prepare("SELECT traditional,simplified,pinyin,glosses FROM entries WHERE simplified=? OR traditional=? ORDER BY rowid"),
              (try? statement.bind(1,text)) != nil,(try? statement.bind(2,text)) != nil else { return [] }
        var entries: [CEDICTEntry] = []
        while (try? statement.row()) == true {
            guard let definitions = try? JSONDecoder().decode([String].self,from: Data(statement.text(3).utf8)) else { continue }
            entries.append(CEDICTEntry(traditional: statement.text(0),simplified: statement.text(1),pinyin: PinyinDisplay.symbols(statement.text(2)),definitions: definitions.map(CEDICTPresentation.definition)))
        }
        return entries
    }
}

enum PinyinDisplay {
    private static let syllable = try! NSRegularExpression(pattern: "[A-Za-züÜêÊ:]+[0-5](?![0-9])")
    private static let vowels: [Character:String] = ["a":"āáǎà","e":"ēéěè","ê":"ê̄ếê̌ề","i":"īíǐì","o":"ōóǒò","u":"ūúǔù","ü":"ǖǘǚǜ","A":"ĀÁǍÀ","E":"ĒÉĚÈ","Ê":"Ê̄ẾÊ̌Ề","I":"ĪÍǏÌ","O":"ŌÓǑÒ","U":"ŪÚǓÙ","Ü":"ǕǗǙǛ"]
    static func symbols(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "u:",with: "ü").replacingOccurrences(of: "U:",with: "Ü")
        let source = normalized as NSString,result = NSMutableString(string: normalized)
        for match in syllable.matches(in: normalized,range: NSRange(location: 0,length: source.length)).reversed() {
            let token = source.substring(with: match.range)
            guard let digit = token.last,let tone = digit.wholeNumberValue else { continue }
            var letters = Array(token.dropLast().replacingOccurrences(of: "v",with: "ü").replacingOccurrences(of: "V",with: "Ü"))
            if tone > 0 && tone < 5 {
                let lower = String(letters).lowercased()
                let index = letters.firstIndex { $0 == "a" || $0 == "A" }
                    ?? letters.firstIndex { $0 == "e" || $0 == "E" }
                    ?? (lower.contains("ou") ? letters.firstIndex { $0 == "o" || $0 == "O" } : nil)
                    ?? letters.lastIndex { vowels[$0] != nil }
                if let index,let marked = vowels[letters[index]] { letters[index] = Array(marked)[tone-1] }
                else if ["m","n","ng","hm","hng"].contains(lower),let index = letters.firstIndex(where: { "mMnN".contains($0) }) {
                    let accent = ["\u{0304}","\u{0301}","\u{030C}","\u{0300}"][tone-1]
                    letters[index] = Character((String(letters[index])+accent).precomposedStringWithCanonicalMapping)
                } else { continue } // Preserve alphanumeric names that are not pinyin syllables.
            }
            result.replaceCharacters(in: match.range,with: String(letters))
        }
        return (result as String).split(whereSeparator: \.isWhitespace).joined().precomposedStringWithCanonicalMapping
    }
}

enum CEDICTPresentation {
    static func definition(_ raw: String) -> String {
        var value = raw.replacingOccurrences(of: "CL:",with: "classifier: ")
            .replacingOccurrences(of: "[[",with: "").replacingOccurrences(of: "]]",with: "")
        value = value.replacingOccurrences(of: "([\\p{Han}]+)\\|([\\p{Han}]+)",with: "$1／$2",options: .regularExpression)
        let regex = try! NSRegularExpression(pattern: "\\[([A-Za-züÜ: ']+[0-5][A-Za-züÜ: '0-5]*)\\]")
        let source = value as NSString,result = NSMutableString(string: value)
        for match in regex.matches(in: value,range: NSRange(location: 0,length: source.length)).reversed() {
            result.replaceCharacters(in: match.range,with: "（"+PinyinDisplay.symbols(source.substring(with: match.range(at: 1)))+"）")
        }
        return (result as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func lookupTerm(_ definition: String) -> String? {
        let pairs: [Character:Character] = ["(":")","（":"）","[":"]","【":"】"]
        var output = "",note = "",stack: [Character] = []
        for c in definition {
            if let close = pairs[c] { stack.append(close); note.append(c) }
            else if !stack.isEmpty { note.append(c); if c == stack.last { stack.removeLast(); if stack.isEmpty { note = "" } } }
            else { output.append(c) }
        }
        var words = TextRouter.normalize(output+note).split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first,["to","a","an","the"].contains(first.lowercased()) { words.removeFirst() }
        let term = words.joined(separator: " ").lowercased()
        guard !term.isEmpty,term.range(of: "^[A-Za-z]+(?:['’-][A-Za-z]+)*(?: [A-Za-z]+(?:['’-][A-Za-z]+)*)*$",options: .regularExpression) != nil else { return nil }
        return term
    }
    static func subitems(_ definition: String) -> [String] {
        definition.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    static func englishWords(_ entries: [CEDICTEntry]) -> Set<String> {
        Set(entries.flatMap(\.definitions).flatMap(subitems).compactMap(lookupTerm))
    }
}

/// Both queries run independently; an early open result can display immediately,
/// while a later Oxford result always takes precedence. Completion is one-shot.
@MainActor final class DictionaryFallback<Native,Open> {
    private var native: Native?,open: Open?
    private var nativeDone = false,openDone = false,finished = false
    private let update: (Native?,Open?) -> Void,complete: () -> Void
    init(update: @escaping (Native?,Open?) -> Void,complete: @escaping () -> Void) { self.update = update; self.complete = complete }
    func nativeCompleted(_ value: Native?) { native = value; nativeDone = true; publish() }
    func openCompleted(_ value: Open?) { open = value; openDone = true; publish() }
    private func publish() {
        if native != nil || open != nil || (nativeDone && openDone) { update(native,open) }
        if !finished && (native != nil || (nativeDone && openDone)) { finished = true; complete() }
    }
}
