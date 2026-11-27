import Foundation

enum QueryRoute: Equatable { case empty, local, oxford, translation }
enum TextRouter {
    static func normalize(_ value: String) -> String {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        // Web pages usually set apostrophes as typographic ’ (U+2019); the dictionary stores
        // the ASCII ' ("what's"), so unify them before anything else.
        let value = value.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{02BC}", with: "'")
        return value.trimmingCharacters(in: edges).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    static func hasChinese(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || (0x20000...0x3134F).contains($0.value) }
    }
    static func route(_ value: String) -> QueryRoute {
        let text = normalize(value)
        guard !text.isEmpty else { return .empty }
        if hasChinese(text) {
            let punctuationInside = text.unicodeScalars.contains { CharacterSet.punctuationCharacters.contains($0) }
            return text.count <= 8 && !punctuationInside ? .oxford : .translation
        }
        let english = text.unicodeScalars.allSatisfy {
            (65...90).contains($0.value) || (97...122).contains($0.value) || " '-’".unicodeScalars.contains($0)
        }
        return english && text.split(separator: " ").count <= 5 ? .local : .translation
    }
    static func canTranslateMiss(_ text: String, result: DictionaryResult, oxford: String?) -> Bool {
        switch route(text) {
        case .translation: return true
        case .oxford: return oxford == nil
        case .local: return result.isEmpty
        case .empty: return false
        }
    }
}
