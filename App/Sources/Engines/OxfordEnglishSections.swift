#if !APP_STORE
import Foundation

/// Display-only boundaries in OCD plain text. The original record is never changed.
enum OxfordEnglishSections {
    static let combinedPhrasalPart = "(?:intransitive\\s+or\\s+transitive|transitive\\s+or\\s+intransitive)\\s+verb"
    enum Kind: String, CaseIterable {
        case phrasal, idioms
        var title: String { self == .phrasal ? "短语动词" : "习语" }
    }
    struct Segment {
        let kind: Kind
        let headword: String
        let body: String
        let original: String
    }
    struct Split {
        var main: String
        var segments: [Segment] = []
    }
    private static let names = OxfordFormatter.partNames.keys.sorted { $0.count > $1.count }
        .map(NSRegularExpression.escapedPattern).joined(separator: "|")
    private static let marker = try! NSRegularExpression(pattern: "(?<![A-Za-z])(?:PHRASAL VERBS?|IDIOMS?)(?![A-Za-z])")
    // Bracketed valency may precede the POS, and the letter may touch the previous
    // meaning's closing bracket. Neither requires changing the shared formatter.
    private static let part = try! NSRegularExpression(pattern: "(?<![A-Za-z])([A-Z])\\.\\s+(\\[[^\\]▸]*\\]\\s*)?("+names+")\\b")
    static func preparingParts(_ raw: String) -> String {
        let ns = raw as NSString,output = NSMutableString(string: raw)
        for match in part.matches(in: raw,range: NSRange(location: 0,length: ns.length)).reversed() {
            let note = match.range(at: 2).location == NSNotFound ? "" : ns.substring(with: match.range(at: 2))
            output.replaceCharacters(in: match.range,with: " "+ns.substring(with: match.range(at: 1))+". "+ns.substring(with: match.range(at: 3))+" "+note)
        }
        return output as String
    }
    static func withoutPartLetters(_ raw: String) -> String {
        let output = NSMutableString(string: raw)
        for match in part.matches(in: raw,range: NSRange(raw.startIndex...,in: raw)).reversed() {
            output.replaceCharacters(in: NSRange(location: match.range(at: 1).location,length: 2),with: "")
        }
        return output as String
    }
    static func split(_ raw: String,headword: String) -> Split {
        let ns = raw as NSString
        let markers = marker.matches(in: raw,range: NSRange(location: 0,length: ns.length))
        var result = Split(main: ""),cursor = 0
        for (index,match) in markers.enumerated() {
            let end = index+1 < markers.count ? markers[index+1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: NSMaxRange(match.range),length: end-NSMaxRange(match.range)))
            let label = ns.substring(with: match.range)
            let kind: Kind = label.hasPrefix("PHRASAL") ? .phrasal : .idioms
            let heads = headings(body,headword: headword,roots: phrasalRoots(raw,headword: headword),kind: kind)
            // A word mentioned in prose is not a verified section boundary.
            let prefix = (body as NSString).substring(to: heads.first?.range.location ?? (body as NSString).length)
            let base = headword.replacingOccurrences(of: "[0-9¹²³⁴⁵⁶⁷⁸⁹⁰]+$",with: "",options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            let opaquePhrase = kind == .phrasal && !base.isEmpty && prefix.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(base+" ") && TextRouter.hasChinese(prefix)
            guard (prefix.allSatisfy(\.isWhitespace) && !heads.isEmpty) || opaquePhrase else { continue }
            result.main += ns.substring(with: NSRange(location: cursor,length: match.range.location-cursor))
            if !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.segments.append(Segment(kind: kind,headword: "",body: "",original: prefix.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            let bodyNS = body as NSString
            for (i,head) in heads.enumerated() {
                let stop = i+1 < heads.count ? heads[i+1].range.location : bodyNS.length
                let original = bodyNS.substring(with: NSRange(location: head.range.location,length: stop-head.range.location)).trimmingCharacters(in: .whitespacesAndNewlines)
                let name = bodyNS.substring(with: head.range).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":")))
                let content = bodyNS.substring(with: NSRange(location: NSMaxRange(head.range),length: stop-NSMaxRange(head.range)))
                result.segments.append(Segment(kind: kind,headword: name,body: content,original: original))
            }
            cursor = end
        }
        result.main += ns.substring(from: cursor)
        return result
    }
    /// Only explicit verb-form fields before the first sense/example are trusted.
    static func phrasalRoots(_ raw: String,headword: String) -> [String] {
        let base = headword.replacingOccurrences(of: "[0-9¹²³⁴⁵⁶⁷⁸⁹⁰]+$",with: "",options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        var values = base.isEmpty ? [] : [base]
        let prefix = String(raw.prefix { character in
            !character.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || (0x2460...0x2473).contains($0.value) || (0x3251...0x325F).contains($0.value) || (0x32B1...0x32BF).contains($0.value) } && character != "▸"
        }).components(separatedBy: "PHRASAL VERB")[0]
        let label = "(?:present participle|past tense|past participle|third person singular|3rd person singular)"
        let regions = "(?:US|British|American|BrE|AmE)"
        let form = "(?!"+label+"\\b)(?!"+regions+"\\b)[A-Za-z][A-Za-z'’-]*(?=\\s|,|$)"
        let variant = "(?:"+regions+"\\s+)?"+form
        let forms = try! NSRegularExpression(pattern: "\\b"+label+"(?:,\\s*"+label+")*\\s+("+variant+"(?:(?:,\\s*"+variant+")|(?:\\s+"+regions+"\\s+"+form+"))*)")
        for match in forms.matches(in: prefix,range: NSRange(prefix.startIndex...,in: prefix)) {
            for value in (prefix as NSString).substring(with: match.range(at: 1)).split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) where !["US","British","American","BrE","AmE"].contains(value) {
                if !values.contains(value) { values.append(value) }
            }
        }
        return values
    }
    private struct Heading { let range: NSRange }
    private static func headings(_ body: String,headword: String,roots: [String],kind: Kind) -> [Heading] {
        let base = NSRegularExpression.escapedPattern(for: headword.replacingOccurrences(of: "[0-9¹²³⁴⁵⁶⁷⁸⁹⁰]+$",with: "",options: .regularExpression).trimmingCharacters(in: .whitespaces))
        guard !base.isEmpty else { return [] }
        let grammarWords = "transitive|intransitive|modal|auxiliary|verb|noun|adjective|adverb|pronoun|preposition|conjunction|exclamation|interjection|determiner"
        let root = "(?:"+roots.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")+")"
        // A particle ending in another root is a glued boundary, not one word.
        // Looking ahead at every root also finds the next header inside withplim.
        let word = "(?!(?:"+grammarWords+")\\b)"+(kind == .phrasal ? "(?!"+root+"\\b)(?![A-Za-z'’/()–-]*"+root+"(?=\\s))" : "")+"[A-Za-z][A-Za-z'’/()–-]*"
        let phrase = kind == .phrasal ? root+"(?:\\s+"+word+"){1,7}" : "[A-Za-z][A-Za-z'’–-]*(?:\\s+"+word+"){0,7}"
        let aliases = kind == .phrasal ? "(?:,\\s*"+phrase+")*" : ""
        let headingNames = OxfordFormatter.partNames.keys.sorted { $0.count > $1.count }
            .map { $0.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+") }.joined(separator: "|")
        let phrasalNames = kind == .phrasal ? Self.combinedPhrasalPart+"|"+headingNames : headingNames
        let grammar = "(?=(?:[A-Z]\\.\\s+)?(?:\\[[^\\]▸]*\\]\\s*)?(?:"+phrasalNames+")\\b)"
        let header = phrase+aliases+"\\s*:?\\s+"+grammar
        let pattern = kind == .phrasal ? "(?=("+header+"))" : "(?<![\\p{Latin}'’])"+header
        let regex = try! NSRegularExpression(pattern: pattern)
        var output: [Heading] = []
        for match in regex.matches(in: body,range: NSRange(body.startIndex...,in: body)) {
            let range = kind == .phrasal ? match.range(at: 1) : match.range
            guard range.location >= (output.last.map({ NSMaxRange($0.range) }) ?? 0) else { continue }
            if kind == .phrasal,(body as NSString).substring(to: range.location).trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("=") { continue }
            output.append(Heading(range: range))
        }
        return output
    }
}
#endif
