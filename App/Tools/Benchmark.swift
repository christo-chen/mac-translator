import Foundation

@main struct Benchmark {
    static func main() async throws {
        let path = CommandLine.arguments[1]
        let opening = Performance.now()
        let dictionary = try LocalDictionary(path: path)
        let openMS = Performance.milliseconds(since: opening)
        let firstStart = Performance.now(); _ = try await dictionary.lookup("duplicates")
        let first = Performance.milliseconds(since: firstStart)
        let db = try SQLiteDatabase(path: path, readOnly: true)
        let sample = try db.prepare("SELECT word FROM entries ORDER BY word COLLATE NOCASE LIMIT 1000 OFFSET 10000")
        var terms: [String] = []
        while try sample.row() { terms.append(sample.text(0)) }
        var values: [Double] = []
        for term in terms {
            let start = Performance.now()
            _ = try await dictionary.lookup(term)
            _ = try await dictionary.candidates(term)
            values.append(Performance.milliseconds(since: start))
        }
        let sorted = values.sorted(), n = sorted.count
        let output: [String: Any] = ["method": "Release -O; actual ECDICT; 1000 lexicographically ordered rows offset 10000; actor roundtrip, normalization, exact, lemma, relation and prefix; warm filesystem cache; no UI rendering", "count": n, "open_and_prepare_and_warmup_ms": openMS, "first_user_query_after_warmup_ms": first, "median_ms": (sorted[(n-1)/2]+sorted[n/2])/2, "p95_ms": sorted[Int(ceil(Double(n)*0.95))-1], "max_ms": sorted[n-1], "samples_ms": values]
        print(String(decoding: try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted,.sortedKeys]), as: UTF8.self))
    }
}
