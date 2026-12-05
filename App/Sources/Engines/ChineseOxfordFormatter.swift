#if !APP_STORE
import Foundation

enum ChineseOxfordFormatter {
    struct Entry: Equatable {
        let headword: String
        let pinyin: String
        let blocks: [OxfordFormatter.Block]
        var accessibilityText: String {
            let header = [headword,pinyin].filter { !$0.isEmpty }.joined(separator: " ")
            let body = blocks.map { block -> String in
                switch block {
                case .part(let text),.pronunciation(let text),.text(let text): return text
                case .sense(let number,let text): return [number,text].filter { !$0.isEmpty }.joined(separator: " ")
                case .example(let text): return "▸ "+text
                case .more(let count): return "另有 \(count) 条例句"
                }
            }
            return ([header]+body).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }
    static func entry(_ raw: String,exampleLimit: Int = OxfordFormatter.examplesPerSense) -> Entry {
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let headword = String(flat.prefix { !$0.isWhitespace })
        let names = OxfordFormatter.partNames.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let pattern = try! NSRegularExpression(pattern: "(?:^|(?<=\\s))(?:(?:[A-Z])\\.\\s+)?(\(names))\\b|([\\u2460-\\u2473\\u3251-\\u325F\\u32B1-\\u32BF])|(▸)")
        let ns = flat as NSString,matches = pattern.matches(in: flat,range: NSRange(location: 0,length: ns.length))
        let firstPart = matches.first { $0.range(at: 1).location != NSNotFound }
        let headerEnd = firstPart?.range.location ?? headword.utf16.count
        let pinyin = ns.substring(with: NSRange(location: min(headword.utf16.count,headerEnd),length: max(0,headerEnd-headword.utf16.count))).trimmingCharacters(in: .whitespaces)
        guard firstPart != nil else {
            let tail = String(flat.dropFirst(headword.count)).trimmingCharacters(in: .whitespaces)
            return Entry(headword: headword,pinyin: "",blocks: tail.isEmpty ? [] : [.sense(number: "",text: tail)])
        }
        var blocks: [OxfordFormatter.Block] = [],shown = 0,hidden = 0
        func finish() { if hidden > 0 { blocks.append(.more(hidden)) }; shown = 0; hidden = 0 }
        for (index,match) in matches.enumerated() {
            let end = index+1 < matches.count ? matches[index+1].range.location : ns.length
            let text = ns.substring(with: NSRange(location: NSMaxRange(match.range),length: end-NSMaxRange(match.range))).trimmingCharacters(in: .whitespaces)
            if match.range(at: 1).location != NSNotFound {
                finish(); let name = ns.substring(with: match.range(at: 1)); blocks.append(.part(OxfordFormatter.partNames[name] ?? name))
                if !text.isEmpty { blocks.append(.sense(number: "",text: text)) }
            } else if match.range(at: 2).location != NSNotFound {
                finish(); blocks.append(.sense(number: ns.substring(with: match.range(at: 2)),text: text))
            } else if !text.isEmpty {
                if shown < exampleLimit { blocks.append(.example(text)); shown += 1 } else { hidden += 1 }
            }
        }
        finish(); return Entry(headword: headword,pinyin: pinyin,blocks: blocks)
    }
}
#endif
