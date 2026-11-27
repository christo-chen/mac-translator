import Foundation

@main struct OpenDictionaryBenchmark {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let local = try LocalDictionary(path: root.appendingPathComponent("Resources/ecdict.sqlite").path)
        let wordnet = WordNetDictionary(path: root.appendingPathComponent("Resources/wordnet.sqlite").path)
        let cedict = CEDICTDictionary(path: root.appendingPathComponent("Resources/cedict.sqlite").path)
        var records: [[String:Any]] = []
        for kind in ["wordnet_definition","wordnet_synonyms","cedict"] {
            for term in kind == "cedict" ? ["方便","省略","蘋果"] : ["commit","run","went"] {
                let roots = (try? await local.wordForms([term]))?[term] ?? []
                var samples: [Double] = []
                for index in 0..<110 {
                    let start = Performance.now(),count: Int
                    if kind == "wordnet_definition" { count = await wordnet.definitions(term,lemmas: roots).flatMap(\.senses).count }
                    else if kind == "wordnet_synonyms" { count = await wordnet.synonyms(term,lemmas: roots).count }
                    else { count = await cedict.lookup(term).count }
                    let elapsed = Performance.milliseconds(since: start)
                    guard count > 0 else { throw AppFailure("Open dictionary benchmark lookup returned no result") }
                    if index >= 10 { samples.append(elapsed) }
                }
                let sorted = samples.sorted()
                records.append(["kind":kind,"fixture":term,"count":samples.count,"median_ms":(sorted[49]+sorted[50])/2,"p95_ms":sorted[94],"samples_ms":samples])
            }
        }
        let report: [String:Any] = ["method":"real read-only databases and production actors; ten warmups then one hundred sequential samples per fixed fixture; monotonic await-to-return elapsed time includes actor scheduling/SQL/grouping/pinyin, morphology prepared before timing; no UI, network, KeyStore or user stores","results":records]
        try JSONSerialization.data(withJSONObject: report,options: [.prettyPrinted,.sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
        print("Open dictionary benchmark completed: \(records.count) fixture groups")
    }
}
