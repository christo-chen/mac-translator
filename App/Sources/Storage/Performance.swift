import Foundation

enum Metric: String, CaseIterable {
    case startup, panel, localResult, firstQuery, oxford, deepSeekFirst, deepSeekTotal, cacheDisplay, selection, screenshotOCR
    case captionTemporaryDisplay, captionAppleDisplay, captionDeepSeekDisplay, captionFirstTranslation
    case detailOfflineDisplay, detailEnglish, detailSynonyms, phraseAIFirst, phraseAICacheDisplay
    case zhReverseLookup, zhAIFirst, zhAICacheDisplay
    case wordNetDefinition, wordNetSynonyms, cedictLookup
}
final class Performance: @unchecked Sendable {
    static let shared = Performance()
    private let lock = NSLock()
    private var samples: [Metric: [Double]] = [:]
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func milliseconds(since start: UInt64) -> Double { Double(now() - start) / 1_000_000 }
    func record(_ metric: Metric, since start: UInt64) { record(metric, milliseconds: Self.milliseconds(since: start)) }
    func record(_ metric: Metric, milliseconds: Double) {
        guard milliseconds.isFinite && milliseconds >= 0 else { return }
        lock.lock(); defer { lock.unlock() }
        samples[metric, default: []].append(milliseconds)
        if samples[metric]!.count > 1000 { samples[metric]!.removeFirst() }
    }
    func json() -> String {
        lock.lock(); let snapshot = samples; lock.unlock()
        let metrics: [String: Any] = Dictionary(uniqueKeysWithValues: Metric.allCases.map { metric in
            let sorted = (snapshot[metric] ?? []).sorted(), n = sorted.count
            let summary: [String: Any] = n == 0 ? ["count": 0, "median_ms": NSNull(), "p95_ms": NSNull(), "max_ms": NSNull()] : ["count": n, "median_ms": (sorted[(n-1)/2] + sorted[n/2])/2, "p95_ms": sorted[Int(ceil(Double(n)*0.95))-1], "max_ms": sorted[n-1]]
            var value = summary
            value["recent_samples_ms"] = snapshot[metric] ?? []
            return (metric.rawValue, value)
        })
        let value: [String: Any] = ["schema_version": 1, "unit": "milliseconds", "sample_limit_per_metric": 1000, "metrics": metrics]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
