import Foundation
import CryptoKit

struct DocumentParagraph: Identifiable, Equatable, Sendable {
    var id = UUID()
    let page: Int
    let source: String
    var verbatim = false
    var translation: String?
    var error: String?
    var working = false
    var individual = false
}
struct DocumentContent: Sendable {
    let name: String
    let pageCount: Int
    let characterCount: Int
    var paragraphs: [DocumentParagraph]
}
enum DocumentText {
    static let maximumPages = 200, maximumCharacters = 300_000, requestLimit = 1500
    static func validate(pages: Int, characters: Int) throws {
        guard pages <= maximumPages else { throw AppFailure("文档超过 200 页，无法读取") }
        guard characters <= maximumCharacters else { throw AppFailure("文档超过 30 万字符，无法读取") }
    }
    static func content(name: String, pages: [String], markdown: Bool = false, reflow: Bool = false,layoutPages: [[DocumentLayoutLine]?]? = nil) throws -> DocumentContent {
        let count = pages.reduce(0) { $0 + $1.count }
        try validate(pages: pages.count,characters: count)
        let cleaned = reflow ? removeFurniture(pages) : pages
        let layouts = layoutPages.map(DocumentLayout.removeFurniture)
        let paragraphs = cleaned.enumerated().flatMap { index, text in
            let parts: [(String,Bool)]
            if let lines = layouts?[index] {
                let values = lines.isEmpty ? pages[index].components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } : DocumentLayout.paragraphs(lines)
                parts = values.map { ($0,false) }
            } else { parts = blocks(text,markdown: markdown,reflow: reflow) }
            return parts.flatMap { source, verbatim in
                (verbatim ? [source] : splitLong(source)).map { DocumentParagraph(page: index+1,source: $0,verbatim: verbatim) }
            }
        }
        guard paragraphs.contains(where: { !$0.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw AppFailure("未能从文件中读取任何文字") }
        return DocumentContent(name: name,pageCount: pages.count,characterCount: count,paragraphs: paragraphs)
    }
    /// Only repeated short lines at the page edges qualify. Ambiguous body lines are retained.
    static func removeFurniture(_ pages: [String]) -> [String] {
        guard pages.count >= 3 else { return pages }
        let lines = pages.map { $0.components(separatedBy: .newlines) }
        var frequency: [String: Int] = [:]
        for page in lines {
            let useful = page.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard useful.count >= 3 else { continue }
            for edge in Set(useful.prefix(1) + useful.suffix(1)) where edge.count <= 80 { frequency[edge,default: 0] += 1 }
        }
        return lines.map { page in
            let nonempty = page.indices.filter { !page[$0].trimmingCharacters(in: .whitespaces).isEmpty }
            return page.enumerated().compactMap { index,line -> String? in
                let edge = nonempty.count >= 3 && (index == nonempty.first || index == nonempty.last)
                if edge && ((frequency[line] ?? 0) >= max(3,(pages.count*2+2)/3) || line.trimmingCharacters(in: .whitespaces).range(of: "^(?:第\\s*)?\\d+(?:\\s*页)?$",options: .regularExpression) != nil) { return nil }
                return line
            }.joined(separator: "\n")
        }
    }
    static func blocks(_ text: String, markdown: Bool, reflow: Bool) -> [(String,Bool)] {
        var result: [(String,Bool)] = [], buffer: [String] = [], code: [String] = []
        var fenced = false
        func flush() {
            guard !buffer.isEmpty else { return }
            var value = buffer.joined(separator: reflow ? " " : "\n")
            if reflow {
                value = buffer.joined(separator: "\n").replacingOccurrences(of: "([A-Za-z])-\\n([A-Za-z])",with: "$1$2",options: .regularExpression).replacingOccurrences(of: "\n",with: " ")
            }
            result.append((value,false)); buffer = []
        }
        for line in text.replacingOccurrences(of: "\r\n",with: "\n").components(separatedBy: "\n") {
            if markdown && line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if !fenced { flush(); fenced = true; code = [line] }
                else { code.append(line); result.append((code.joined(separator: "\n"),true)); code = []; fenced = false }
            } else if fenced { code.append(line) }
            else if line.trimmingCharacters(in: .whitespaces).isEmpty { flush() }
            else if markdown && line.range(of: "^\\s*(?:#{1,6}\\s|[-*+]\\s|\\d+[.)]\\s|>\\s)",options: .regularExpression) != nil {
                flush(); result.append((line,false))
            } else { buffer.append(line) }
        }
        flush(); if !code.isEmpty { result.append((code.joined(separator: "\n"),true)) }
        return result
    }
    static func splitLong(_ text: String, limit: Int = 1400) -> [String] {
        guard DocumentEnvelope([text]).text.count > requestLimit else { return [text] }
        var atoms: [(String,Bool)] = []
        func prose(_ value: String) {
            guard !value.isEmpty else { return }
            var sentences: [String] = []
            value.enumerateSubstrings(in: value.startIndex..<value.endIndex,options: .bySentences) { substring,_,_,_ in if let substring { sentences.append(substring) } }
            if sentences.isEmpty { sentences = [value] }
            for sentence in sentences {
                var remainder = sentence
                while remainder.count > limit { atoms.append((String(remainder.prefix(limit)),false)); remainder = String(remainder.dropFirst(limit)) }
                if !remainder.isEmpty { atoms.append((remainder,false)) }
            }
        }
        let ns = text as NSString
        let regex = try! NSRegularExpression(pattern: "(?<!`)(`+)(?!`)([\\s\\S]*?)(?<!`)\\1(?!`)")
        var offset = 0
        for match in regex.matches(in: text,range: NSRange(location: 0,length: ns.length)) {
            prose(ns.substring(with: NSRange(location: offset,length: match.range.location-offset)))
            atoms.append((ns.substring(with: match.range),true)); offset = NSMaxRange(match.range)
        }
        prose(ns.substring(from: offset))
        var result: [String] = [], current = ""
        for (atom,code) in atoms {
            let candidate = current+atom
            if !current.isEmpty && (DocumentEnvelope([candidate]).text.count > requestLimit || (!code && candidate.count > limit)) { result.append(current); current = "" }
            current += atom
        }
        if !current.isEmpty { result.append(current) }; return result
    }
    static func packs(_ paragraphs: [DocumentParagraph],maximum: Int = .max) -> [[UUID]] {
        guard maximum > 0 else { return [] }
        var packs: [[UUID]] = [], current: [UUID] = [], sources: [String] = []
        for p in paragraphs where !p.verbatim && p.translation == nil && !p.working {
            if p.individual {
                if !current.isEmpty { packs.append(current); current = []; sources = []; if packs.count == maximum { return packs } }
                packs.append([p.id]); if packs.count == maximum { return packs }; continue
            }
            if DocumentEnvelope(sources+[p.source]).text.count > requestLimit && !current.isEmpty {
                packs.append(current); if packs.count == maximum { return packs }; current = []; sources = []
            }
            current.append(p.id); sources.append(p.source)
        }
        if !current.isEmpty { packs.append(current) }; return packs
    }
    static func cacheKey(_ paragraph: DocumentParagraph, direction: TranslationDirection) -> CacheKey {
        let raw = SHA256.hash(data: Data(paragraph.source.utf8)).map { String(format: "%02x",$0) }.joined()
        return CacheKey(text: paragraph.source,direction: direction,promptVersion: "document-v1-"+raw)
    }
    static func export(_ document: DocumentContent) -> String {
        var output = document.name+"\n\n"
        for page in 1...max(1,document.pageCount) {
            output += "## 第 \(page) 页\n\n"
            for p in document.paragraphs where p.page == page {
                if p.verbatim { output += p.source+"\n\n" }
                else { output += p.source.components(separatedBy: "\n").map { "> "+$0 }.joined(separator: "\n")+"\n\n"+(p.translation ?? "（未翻译）")+"\n\n" }
            }
        }
        return output
    }
}

/// Random per-request delimiters cannot collide with document text; parse the complete envelope.
struct DocumentEnvelope {
    let token: String
    let sources: [String]
    private(set) var protected: [[String: String]] = []
    private(set) var prefixes: [String] = []
    private var masked: [String] = []
    init(_ sources: [String], token: String = UUID().uuidString) {
        self.token = token; self.sources = sources
        for source in sources {
            let prefix = source.range(of: "^\\s*(?:#{1,6}\\s+|[-*+]\\s+|\\d+[.)]\\s+|>\\s+)",options: .regularExpression).map { String(source[$0]) } ?? ""
            prefixes.append(prefix)
            var map: [String: String] = [:]
            let regex = try! NSRegularExpression(pattern: "(?<!`)(`+)(?!`)([\\s\\S]*?)(?<!`)\\1(?!`)")
            let ns = source as NSString
            let replacement = NSMutableString(string: source)
            for (i,match) in regex.matches(in: source,range: NSRange(location: 0,length: ns.length)).enumerated().reversed() {
                let placeholder = "⟪CODE_\(token)_\(i)⟫"
                map[placeholder] = ns.substring(with: match.range); replacement.replaceCharacters(in: match.range,with: placeholder)
            }
            protected.append(map)
            masked.append(String((replacement as String).dropFirst(prefix.count)))
        }
    }
    func marker(_ index: Int) -> String { "⟪P_\(token)_\(index)⟫" }
    var text: String {
        sources.indices.map { marker($0)+"\n"+masked[$0]+"\n" }.joined()+marker(sources.count)
    }
    func parse(_ response: String) -> [String]? {
        var remaining = response.trimmingCharacters(in: .whitespacesAndNewlines), values: [String] = []
        for index in sources.indices {
            guard remaining.hasPrefix(marker(index)) else { return nil }
            remaining.removeFirst(marker(index).count)
            guard let next = remaining.range(of: marker(index+1)) else { return nil }
            var value = String(remaining[..<next.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty,!value.contains("⟪P_\(token)_") else { return nil }
            for (placeholder,code) in protected[index] {
                guard value.components(separatedBy: placeholder).count == 2 else { return nil }
                value = value.replacingOccurrences(of: placeholder,with: code)
            }
            guard !value.contains("⟪CODE_\(token)_") else { return nil }
            values.append(prefixes[index]+value); remaining = String(remaining[next.lowerBound...])
        }
        return remaining == marker(sources.count) ? values : nil
    }
    func messages(direction: TranslationDirection) -> [ChatMessage] {
        var messages = TranslationPrompt.messages(text,direction: direction)
        messages[0] = ChatMessage(role: "system",content: messages[0].content+" Preserve every ⟪P_…⟫ delimiter and ⟪CODE_…⟫ placeholder exactly once and in order. Translate each section independently. Output the delimiters with the translated sections, and nothing outside them.")
        return messages
    }
    func singleMessages(direction: TranslationDirection) -> [ChatMessage] {
        var messages = TranslationPrompt.messages(masked[0],direction: direction)
        messages[0] = ChatMessage(role: "system",content: messages[0].content+" Preserve all ⟪CODE_…⟫ placeholders exactly once. Output only the translated text.")
        return messages
    }
    func parseSingle(_ response: String) -> String? {
        var value = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,!value.contains("⟪P_\(token)_") else { return nil }
        for (placeholder,code) in protected[0] {
            guard value.components(separatedBy: placeholder).count == 2 else { return nil }
            value = value.replacingOccurrences(of: placeholder,with: code)
        }
        guard !value.contains("⟪CODE_\(token)_") else { return nil }
        return prefixes[0]+value
    }
}
