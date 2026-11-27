import Foundation
import NaturalLanguage

enum CaptionApplePolicy {
    static let preparationTimeout: TimeInterval = 10
    static let requestTimeout: TimeInterval = 10
    static let attempts = 2
    static let endGrace: TimeInterval = 2
    static let endedText = "（结束时未完成）"
}

enum CaptionRefinementPolicy {
    static let requestTimeout: TimeInterval = 5
    static let totalTimeout: TimeInterval = 8
    static func deadline(finalizedAt: TimeInterval,requestedAt: TimeInterval?) -> TimeInterval {
        min(finalizedAt+totalTimeout,requestedAt.map { $0+requestTimeout } ?? .infinity)
    }
    static func expired(finalizedAt: TimeInterval,requestedAt: TimeInterval?,now: TimeInterval) -> Bool {
        now >= deadline(finalizedAt: finalizedAt,requestedAt: requestedAt)
    }
}

enum CaptionWords {
    static func ranges(_ text: String) -> [Range<String.Index>] {
        let tokenizer = NLTokenizer(unit: .word); tokenizer.string = text
        var ranges: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range,_ in ranges.append(range); return true }
        return ranges
    }
    static func boundaries(_ text: String) -> [String.Index] {
        text.indices.filter {
            if ",，".contains(text[$0]),$0 > text.startIndex {
                let next = text.index(after: $0)
                if next < text.endIndex,text[text.index(before: $0)].isNumber,text[next].isNumber { return false }
            }
            return ",，;；:：—–".contains(text[$0]) || (text[$0] == "-" && text[text.index(after: $0)...].hasPrefix("-"))
        }
            .map { index in text[index] == "-" ? text.index(index,offsetBy: 2) : text.index(after: index) }
    }
}
struct CaptionProvisionalGate {
    static let interval: TimeInterval = 1.5
    private var firstAt: TimeInterval?
    private var lastAt: TimeInterval?
    private var wordCount = 0
    private var boundaryCount = 0
    mutating func observe(_ text: String,now: TimeInterval) { if firstAt == nil && !CaptionWords.ranges(text).isEmpty { firstAt = now } }
    func eligible(_ text: String,now: TimeInterval) -> Bool {
        let words = CaptionWords.ranges(text), boundaries = CaptionWords.boundaries(text)
        for boundary in boundaries.dropFirst(boundaryCount) where words.filter({ $0.lowerBound >= boundary }).count >= 3 { return true }
        return now-(lastAt ?? firstAt ?? now) >= Self.interval && words.count-wordCount >= 4
    }
    mutating func attempted(_ text: String,now: TimeInterval) {
        let words = CaptionWords.ranges(text)
        lastAt = now; wordCount = words.count
        boundaryCount = CaptionWords.boundaries(text).prefix(while: { boundary in words.filter { $0.lowerBound >= boundary }.count >= 3 }).count
    }
}
