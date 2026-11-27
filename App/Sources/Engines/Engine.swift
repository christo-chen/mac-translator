import Foundation
import CoreGraphics

struct DictionaryEntry: Identifiable, Equatable, Sendable {
    var id: String { word }
    let word: String
    let phonetic: String
    let definition: String
    let translation: String
    let tags: String
    let exchange: String
    var matchedMeaning: String? = nil
    var formsDescription: String {
        let labels = ["s": "复数", "3": "第三人称单数", "p": "过去式", "d": "过去分词", "i": "现在分词", "r": "比较级", "t": "最高级", "0": "原形"]
        return exchange.split(separator: "/").compactMap { part -> String? in
            let pair = part.split(separator: ":", maxSplits: 1)
            guard pair.count == 2, let label = labels[String(pair[0])] else { return nil }
            return label + "：" + pair[1]
        }.joined(separator: "；")
    }
    var displayDefinition: String {
        (translation.isEmpty ? definition : translation).replacingOccurrences(of: "\\n", with: "\n")
    }
}
struct Inflection: Equatable, Sendable {
    let lemma: String
    let kind: String
    var description: String {
        let labels = ["s": "复数", "3": "第三人称单数", "p": "过去式", "d": "过去分词", "i": "现在分词", "r": "比较级", "t": "最高级", "0": "变形"]
        return "\(lemma) 的\(labels[kind] ?? "变形")"
    }
}
struct DictionaryResult: Equatable, Sendable {
    let entries: [DictionaryEntry]
    let lemmas: [DictionaryEntry]
    let relations: [Inflection]
    var isEmpty: Bool { entries.isEmpty && lemmas.isEmpty }
    static let empty = DictionaryResult(entries: [], lemmas: [], relations: [])
}
struct EngineRequest {
    var text: String = ""
    var image: CGImage? = nil
}
enum EngineEvent {
    case dictionary(DictionaryResult)
    case text(String)
    case recognized(String)
    case finished
}
protocol TranslationEngine {
    func events(for request: EngineRequest) async -> AsyncThrowingStream<EngineEvent, Error>
}
