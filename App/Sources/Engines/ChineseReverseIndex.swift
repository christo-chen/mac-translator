import Foundation

/// Shared by the offline importer and the read-only query engine.
enum ChineseReverseIndex {
    static let schemaVersion = 2
    static let maximumWords = 3
    static let frequencyLimit = 30_000
    static let panelLimit = 5
    static let detailLimit = 10
    static let primarySenseBand = 1
    static let secondarySenseBand = 3
    static let repeatedPrimaryThreshold = 2
    static let suffixes = ["的", "地"]
    private static let prefixes = try! NSRegularExpression(pattern: "^(?:(?:n|v|vt|vi|adj|a|adv|prep|conj|pron|int|interj|num|art|abbr|aux|phr)\\.\\s*)+")
    static func eligible(word: String,collins: String,oxford: String,tag: String,bnc: String,frq: String) -> Bool {
        guard let first = word.utf8.first,(97...122).contains(first),word.split(whereSeparator: \.isWhitespace).count <= maximumWords else { return false }
        return (Int(collins) ?? 0) > 0 || oxford == "1" || !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || [bnc,frq].contains { (1...frequencyLimit).contains(Int($0) ?? 0) }
    }
    static func terms(_ translation: String) -> [(term: String,position: Int,occurrences: Int)] {
        let lines = translation.replacingOccurrences(of: "\\n",with: "\n").components(separatedBy: .newlines)
        var result: [(String,Int)] = [],seen = Set<String>(),position = 0,counts: [String:Int] = [:]
        let closes: [Character:Character] = ["(":")","（":"）","[":"]","【":"】"]
        for line in lines {
            let line = prefixes.stringByReplacingMatches(in: line.trimmingCharacters(in: .whitespaces),range: NSRange(location: 0,length: line.trimmingCharacters(in: .whitespaces).utf16.count),withTemplate: "")
            if line.hasPrefix("[网络]") || line.hasPrefix("【网络】") { continue }
            var cleaned = "",stack: [Character] = []
            for character in line {
                if let close = closes[character] { stack.append(close) }
                else if stack.last == character { stack.removeLast() }
                else if stack.isEmpty { cleaned.append(character) }
            }
            for piece in cleaned.components(separatedBy: CharacterSet(charactersIn: "；;，,、")) {
                let raw = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                let term = prefixes.stringByReplacingMatches(in: raw,range: NSRange(location: 0,length: raw.utf16.count),withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
                defer { position += 1 }
                guard term.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) || (0x20000...0x3134F).contains($0.value) }) else { continue }
                counts[term,default: 0] += 1
                guard seen.insert(term).inserted else { continue }
                result.append((term,position))
            }
        }
        return result.map { (term: $0.0,position: $0.1,occurrences: counts[$0.0,default: 1]) }
    }
    static func rank(collins: String,oxford: String,bnc: String,frq: String,position: Int,occurrences: Int = 1) -> Int {
        let stars = min(5,max(0,Int(collins) ?? 0))
        let frequency = [bnc,frq].compactMap(Int.init).filter { $0 > 0 }.min() ?? frequencyLimit+1
        let effectivePosition = occurrences >= repeatedPrimaryThreshold ? 0 : position
        let band = effectivePosition < primarySenseBand ? 2 : effectivePosition < secondarySenseBand ? 1 : 0
        return band*1_000_000_000_000_000 + stars*1_000_000_000_000 + (oxford == "1" ? 100_000_000_000 : 0) + max(0,frequencyLimit+1-frequency)*1_000_000 + max(0,10_000-position)
    }
}
