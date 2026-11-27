import Foundation

@main struct OxfordCheck {
    static func main() async {
        let engine = OxfordDictionary()
        var rows: [[String: Any]] = []
        for term in ["duplicate", "苹果"] {
            let start = Performance.now()
            let definition = await engine.definition(term)
            rows.append(["fixture": term, "found": definition != nil, "characters": definition?.count ?? 0, "ms": Performance.milliseconds(since: start)])
        }
        let result: [String: Any] = ["dictionary_identifier": OxfordDictionary.identifier, "queries": rows, "metrics": Performance.shared.json()]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys]) { print(String(decoding: data, as: UTF8.self)) }
    }
}
