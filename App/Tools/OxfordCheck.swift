import Foundation

/// Real DictionaryServices metadata only. Never serialize definition bodies.
@main struct OxfordCheck {
    static func main() async {
        let engine = OxfordDictionary()
        var rows: [[String: Any]] = []
        for term in ["run","long","man","light","commit","committed","running","打","发展","省略","方便","行","长"] {
            let roots: Set<String> = term == "committed" ? ["commit"] : term == "running" ? ["run"] : []
            let start = Performance.now()
            let result = await engine.lookup(term,lemmas: roots)
            rows.append(["query":term,"found":result != nil,"ms":Performance.milliseconds(since: start),
                         "record_count":result?.records.count ?? 0,
                         "heads":result?.records.map(\.rawHeadword) ?? [],
                         "pronunciations":result?.records.map(\.pronunciation) ?? []])
        }
        let result: [String: Any] = ["dictionary_identifier":OxfordDictionary.identifier,"queries":rows,"metrics":Performance.shared.json()]
        if let data = try? JSONSerialization.data(withJSONObject: result,options: [.prettyPrinted,.sortedKeys]) { print(String(decoding: data,as: UTF8.self)) }
    }
}
