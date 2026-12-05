import Foundation

/// Presentation only: never changes the stored dictionary entry or query routing.
enum DictionaryPresentation {
    struct DefinitionLine: Equatable, Identifiable {
        let id: Int
        let label: String
        let text: String
    }
    private static let parts = ["v.": "动词","vt.": "及物","vi.": "不及物","n.": "名词","adj.": "形容","a.": "形容","adv.": "副词","prep.": "介词","conj.": "连词","pron.": "代词","int.": "感叹","interj.": "感叹","num.": "数词","art.": "冠词","abbr.": "缩写","aux.": "助动"]
    static func definitions(_ value: String) -> [DefinitionLine] {
        value.replacingOccurrences(of: "\\n",with: "\n").components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.enumerated().map { index,line in
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("["),let end = text.firstIndex(of: "]") {
                return DefinitionLine(id: index,label: String(text[text.index(after: text.startIndex)..<end]),text: String(text[text.index(after: end)...]).trimmingCharacters(in: .whitespaces))
            }
            if let first = text.split(whereSeparator: \.isWhitespace).first,first.hasSuffix(".") {
                return DefinitionLine(id: index,label: parts[String(first)] ?? String(first),text: String(text.dropFirst(first.count)).trimmingCharacters(in: .whitespaces))
            }
            return DefinitionLine(id: index,label: "",text: text)
        }
    }
    static func exams(_ value: String) -> String {
        let names = ["zk":"中考","gk":"高考","cet4":"CET4","cet6":"CET6","ky":"考研","ielts":"IELTS","toefl":"TOEFL","gre":"GRE"]
        return value.split(whereSeparator: { $0.isWhitespace || "/,;".contains($0) }).map { names[$0.lowercased()] ?? String($0) }.joined(separator: " / ")
    }
    static func relation(input: String,lemma: String,relations: [Inflection]) -> String {
        let labels = ["s":"复数","3":"第三人称单数","p":"过去式","d":"过去分词","i":"现在分词","r":"比较级","t":"最高级","0":"变形"]
        let order = ["s","3","p","d","i","r","t","0"]
        let matching = relations.filter { $0.lemma == lemma }
        let specific = matching.filter { $0.kind != "0" }
        let kinds = (specific.isEmpty ? matching : specific).sorted { (order.firstIndex(of: $0.kind) ?? order.count) < (order.firstIndex(of: $1.kind) ?? order.count) }.map { labels[$0.kind] ?? "变形" }
        return "你查的 \(TextRouter.normalize(input)) 是 \(lemma) 的"+kinds.joined(separator: " / ")
    }
    static func firstSentence(_ value: String) -> String {
        let text = value.replacingOccurrences(of: "\\n",with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let end = text.range(of: "[。！？!?]|\\.(?=\\s|$)|\\n",options: .regularExpression) else { return text }
        let boundary = text[end] == "\n" ? end.lowerBound : end.upperBound
        return String(text[..<boundary]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static let bracketPairs: [Character:Character] = ["(":")","（":"）","[":"]","【":"】"]
    static func firstMeaning(_ value: String,keepingBracketNotes: Bool = false) -> String {
        let expanded = value.replacingOccurrences(of: "\\n",with: "\n")
        let separators = CharacterSet(charactersIn: ";；,，").union(.newlines)
        var closing: [Character] = []
        let first = String(expanded.prefix { character in
            if keepingBracketNotes {
                if let end = bracketPairs[character] { closing.append(end) }
                else if character == closing.last { closing.removeLast() }
            }
            return !closing.isEmpty || !character.unicodeScalars.contains(where: { separators.contains($0) })
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = "^(?:(?:n|v|vt|vi|adj|a|adv|prep|conj|pron|int|interj|num|art|abbr|aux|phr)\\.\\s*|(?:及物动词|不及物动词|名词|动词|形容词|副词)[:：\\s]+)"
        return first.replacingOccurrences(of: pattern,with: "",options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func reverseMeaning(_ entry: DictionaryEntry) -> String {
        let first = firstMeaning(entry.displayDefinition,keepingBracketNotes: true)
        guard let matched = entry.matchedMeaning,!matched.isEmpty else { return first }
        if first.isEmpty { return matched }
        let left = reverseComparison(matched),right = reverseComparison(first)
        if !left.isEmpty,!right.isEmpty,(left.hasPrefix(right) || right.hasPrefix(left)) {
            return first.count >= matched.count ? first : matched
        }
        return matched+" · "+first
    }
    private static func reverseComparison(_ value: String) -> String {
        var output = "",note = "",closing: [Character] = []
        for character in value {
            if let end = bracketPairs[character] {
                closing.append(end); note.append(character)
            } else if !closing.isEmpty {
                note.append(character)
                if character == closing.last { closing.removeLast(); if closing.isEmpty { note = "" } }
            } else { output.append(character) }
        }
        // An unfinished note is real text until a matching closing bracket arrives.
        output += note
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.last == "的" || output.last == "地" { output.removeLast() }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static let recentLimit = 3
    /// The panel's "recently looked up" list skips one-letter entries (usually a pause while
    /// typing); they stay in the full history.
    static func showsInRecent(_ text: String) -> Bool {
        let value = TextRouter.normalize(text)
        return value.count > 1 || TextRouter.hasChinese(value)
    }
    static func recentSummary(_ record: HistoryRecord) -> String {
        let lines = record.plainResult.replacingOccurrences(of: "\\n",with: "\n").components(separatedBy: .newlines)
        if record.kind == "lookup",lines.count > 1,lines[0].contains(" ["),lines[0].hasSuffix("]") {
            return firstSentence(definitions(lines[1]).first?.text ?? lines[1])
        }
        return firstSentence(record.plainResult)
    }
}

#if !APP_STORE
/// Turns the system Oxford Chinese–English dictionary's plain-text entry (one long line such as
/// "what | BrE wɒt, AmE … | A. pronoun ① (in direct …) 什么 ▸ what is happening? 出什么事了？ ▸ …")
/// into structured blocks: pronunciation, part of speech, numbered senses and examples.
enum OxfordFormatter {
    enum Block: Equatable {
        case pronunciation(String)
        case part(String)
        case sense(number: String, text: String)
        case example(String)
        case more(Int)
        case text(String)
    }
    static let examplesPerSense = 3
    static let partNames: [String: String] = [
        "transitive verb": "及物动词", "intransitive verb": "不及物动词", "modal verb": "情态动词",
        "auxiliary verb": "助动词", "phrasal verb": "短语动词", "pronoun": "代词", "noun": "名词",
        "verb": "动词", "adjective": "形容词", "adverb": "副词", "determiner": "限定词",
        "preposition": "介词", "conjunction": "连词", "exclamation": "感叹词", "interjection": "感叹词",
        "abbreviation": "缩写", "prefix": "前缀", "suffix": "后缀", "numeral": "数词", "article": "冠词", "measure word": "量词",
    ]
    private static let pattern: NSRegularExpression = {
        let names = partNames.keys.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        // 1: part letter, 2: part name, 3: circled sense number, 4: example marker
        return try! NSRegularExpression(pattern: "(?:^|(?<=\\s))([A-Z])\\.\\s+(\(names))\\b|([\\u2460-\\u2473\\u3251-\\u325F\\u32B1-\\u32BF])|(\\u25B8)")
    }()

    static func blocks(_ raw: String, exampleLimit: Int = examplesPerSense) -> [Block] {
        let flat = raw.components(separatedBy: .newlines).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var blocks: [Block] = []
        var body = flat
        let pieces = flat.components(separatedBy: " | ")
        if pieces.count >= 3 {
            let pronunciation = pieces[1].trimmingCharacters(in: .whitespaces)
            if !pronunciation.isEmpty { blocks.append(.pronunciation(pronunciation)) }
            body = pieces.dropFirst(2).joined(separator: " | ")
        }
        // Single, unnumbered entries omit the A. section marker. Recognize only
        // a leading part of speech, preserving all following definition text.
        for name in partNames.keys.sorted(by: { $0.count > $1.count }) {
            if body == name || body.hasPrefix(name+" ") {
                body = "A. "+body; break
            }
        }
        let ns = body as NSString
        let matches = pattern.matches(in: body, range: NSRange(location: 0, length: ns.length))
        func content(from start: Int, to end: Int) -> String {
            guard end > start else { return "" }
            return ns.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespaces)
        }
        let leading = content(from: 0, to: matches.first?.range.location ?? ns.length)
        if !leading.isEmpty { blocks.append(.text(leading)) }
        var hidden = 0, shownExamples = 0
        func closeExamples() { if hidden > 0 { blocks.append(.more(hidden)) }; hidden = 0; shownExamples = 0 }
        for (index, match) in matches.enumerated() {
            let end = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            let text = content(from: match.range.location + match.range.length, to: end)
            if match.range(at: 2).location != NSNotFound {
                closeExamples()
                let name = ns.substring(with: match.range(at: 2))
                blocks.append(.part(partNames[name] ?? name))
                if !text.isEmpty { blocks.append(.text(text)) }
            } else if match.range(at: 3).location != NSNotFound {
                closeExamples()
                blocks.append(.sense(number: ns.substring(with: match.range(at: 3)), text: text))
            } else if !text.isEmpty {
                if shownExamples < exampleLimit { blocks.append(.example(text)); shownExamples += 1 } else { hidden += 1 }
            }
        }
        closeExamples()
        return blocks.isEmpty ? [.text(flat)] : blocks
    }
}
#endif
