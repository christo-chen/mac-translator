import AppKit
import Combine

/// Executes production engines and the real translation page/cache. No keychain access.
/// Output contains only fixed public fixtures, their results, and sanitized measurements.
private final class Measurements: @unchecked Sendable {
    private let lock = NSLock()
    private var networkValues: [NetworkTiming] = [], engineValues: [DeepSeekTiming] = []
    func network(_ value: NetworkTiming) { lock.lock(); networkValues.append(value); lock.unlock() }
    func engine(_ value: DeepSeekTiming) { lock.lock(); engineValues.append(value); lock.unlock() }
    var networks: [NetworkTiming] { lock.lock(); defer { lock.unlock() }; return networkValues }
    var engines: [DeepSeekTiming] { lock.lock(); defer { lock.unlock() }; return engineValues }
}
private final class CountingTransport: NetworkTransport {
    let base: URLSessionTransport
    private let lock = NSLock()
    private var total = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return total }
    init(_ base: URLSessionTransport) { self.base = base }
    func prewarm() { base.prewarm() }
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent,Error> {
        lock.lock(); total += 1; lock.unlock(); return base.events(for: request)
    }
}
@main struct RealEnvironmentCheck {
    static let fixtures: [(String,String)] = [
        ("short-1","Please close the window before you leave."),
        ("short-2","The next train arrives in ten minutes."),
        ("short-3","I saved the report in the shared folder."),
        ("short-4","请在明天上午十点前确认会议时间。"),
        ("short-5","今天的天气很好，我们去公园散步吧。"),
        ("paragraph-1","The research team reviewed the results of the first experiment before planning the next one. They found that a small change in the measurement process reduced errors without adding extra work. The team will repeat the experiment next week to check whether the improvement remains consistent."),
        ("paragraph-2","A useful translation tool should respond quickly while preserving the meaning of the original text. Local dictionary lookups can answer common questions immediately, while longer passages may need an online service. Clear progress and reusable connections can make the waiting time easier to understand."),
        ("paragraph-3","我们计划在下周发布新版应用。测试人员将检查查词、截图识别和句子翻译，记录第一次请求以及后续请求的耗时。如果发现错误，团队会先定位原因，再使用相同的测试样本验证修复效果。所有未完成的验证都应如实写入报告。")
    ]
    static func stats(_ values: [Double]) -> [String: Any] {
        guard !values.isEmpty else { return ["count": 0] }
        let sorted = values.sorted(), n = sorted.count
        return ["count": n,"median_ms": (sorted[(n-1)/2]+sorted[n/2])/2,"p95_ms": sorted[Int(ceil(Double(n)*0.95))-1],"max_ms": sorted[n-1]]
    }
    static func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    @MainActor static func local(_ root: URL) async throws -> [String: Any] {
        let started = Performance.now()
        let dictionary = try LocalDictionary(path: root.appendingPathComponent("Resources/ecdict.sqlite").path)
        let preparedMS = Performance.milliseconds(since: started), firstStart = Performance.now()
        let first = try await dictionary.lookup("duplicates"); _ = try await dictionary.candidates("duplicates")
        let firstMS = Performance.milliseconds(since: firstStart), coldMS = Performance.milliseconds(since: started)
        guard !first.isEmpty else { throw AppFailure("真实词库首次查词未命中") }
        let db = try SQLiteDatabase(path: root.appendingPathComponent("Resources/ecdict.sqlite").path,readOnly: true)
        let sample = try db.prepare("SELECT word FROM entries ORDER BY word COLLATE NOCASE LIMIT 1000 OFFSET 10000")
        var terms: [String] = [], times: [Double] = []; var hits = 0; var misses: [[String: String]] = []
        while try sample.row() { terms.append(sample.text(0)) }
        for term in terms {
            let start = Performance.now()
            if try await !dictionary.lookup(term).isEmpty { hits += 1 }
            else { misses.append(["fixture": term,"normalized": TextRouter.normalize(term)]) }
            _ = try await dictionary.candidates(term); times.append(Performance.milliseconds(since: start))
        }
        let oxford = OxfordDictionary(); var rows: [[String: Any]] = []
        for term in ["duplicate","apple","world","translate","苹果","世界","学习","翻译"] {
            let start = Performance.now(), value = await oxford.definition(term)
            rows.append(["fixture": term,"found": value != nil,"characters": value?.count ?? 0,"ms": Performance.milliseconds(since: start)])
        }
        return ["method": "fresh process; production LocalDictionary init includes existing hello warmup; filesystem cache not purged; lookup + candidates with actor roundtrip; -O; no UI", "open_prepare_warmup_ms": preparedMS,"first_query_ms": firstMS,"process_cold_open_to_first_result_ms": coldMS,"subsequent_1000": stats(times),"lookup_hits": hits,"lookup_misses": misses,"samples_ms": times,"oxford": rows]
    }
    @MainActor static func network(_ root: URL,warm: Bool) async throws -> [String: Any] {
        guard let secret = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"],!secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DeepSeekFailure.missingKey }
        let measurements = Measurements(), transport = CountingTransport(URLSessionTransport(onMetrics: measurements.network))
        let engine = DeepSeekEngine(transport: transport,onTiming: measurements.engine)
        // Isolated disposable cache; never modify the user's cache/history or copy the key.
        let temp = root.appendingPathComponent("build/real-check-\(UUID().uuidString)",isDirectory: true)
        try FileManager.default.createDirectory(at: temp,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let cache = try TranslationCache(path: temp.appendingPathComponent("cache.sqlite").path)
        let model = TextTranslationModel(engine: engine,cache: cache,users: nil,keyProvider: { secret })
        var warmup: [String: Any] = [:]
        if warm {
            let start = Performance.now()
            model.shown(); model.shown() // Same shared transport coalesces repeated panel/view openings.
            for _ in 0..<6000 {
                if !measurements.networks.isEmpty { break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            guard let metric = measurements.networks.first,metric.warmup else { throw AppFailure("预热未完成") }
            warmup = ["elapsed_ms": Performance.milliseconds(since: start),"requests": measurements.networks.count,"network": try object(metric),"method": "production shown hook; wait for unauthenticated HEAD completion before first translation (best-case preparation window); UI itself never waits"]
        }
        var rows: [[String: Any]] = [], cacheRows: [[String: Any]] = []
        for (index,fixture) in fixtures.enumerated() {
            model.input = fixture.1
            var first: UInt64?, completed: UInt64?
            let firstSink = model.$output.dropFirst().sink { if !$0.isEmpty && first == nil { first = Performance.now() } }
            let doneSink = model.$isLoading.dropFirst().sink { if !$0 { completed = Performance.now() } }
            let metricCount = measurements.engines.count, networkCount = measurements.networks.count, requestCount = transport.count
            let start = Performance.now(); model.translate()
            while model.isLoading { try await Task.sleep(nanoseconds: 1_000_000) }
            firstSink.cancel(); doneSink.cancel()
            guard model.notice.isEmpty,!model.output.isEmpty,let first,let completed else { throw AppFailure("真实翻译失败：\(model.notice)") }
            for _ in 0..<1000 {
                if measurements.engines.count > metricCount && measurements.networks.count > networkCount { break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            guard let timing = measurements.engines.dropFirst(metricCount).first,let net = measurements.networks.dropFirst(networkCount).first else { throw AppFailure("未收到真实 URLSession metrics") }
            let totalMS = Double(completed-start)/1e6, firstMS = Double(first-start)/1e6
            let beforeEngineMS = Double(timing.startedUptimeNS-start)/1e6
            let finalMS = max(0,totalMS-beforeEngineMS-timing.totalMS)
            let setupMS = beforeEngineMS+timing.setupMS
            let connectMS = net.reusedConnection ? 0 : net.connectionMS.map { $0+(net.dnsMS ?? 0) }
            rows.append(["fixture": fixture.0,"source": fixture.1,"translation": model.output,"first_request": index == 0,"first_content_ms": firstMS,"total_ms": totalMS,"app_before_transport_ms": setupMS,"app_after_engine_ms": finalMS,"connection_including_dns_ms": connectMS as Any? ?? NSNull(),"wait_to_first_content_estimate_ms": connectMS.map { max(0,firstMS-setupMS-$0) } as Any? ?? NSNull(),"stream_receive_and_finish_ms": totalMS-firstMS,"engine": try object(timing),"network": try object(net),"requests": transport.count-requestCount])
            let translated = model.output, beforeCache = transport.count, beforeMetrics = measurements.networks.count
            let cacheStart = Performance.now(); model.translate()
            while model.isLoading { try await Task.sleep(nanoseconds: 100_000) }
            let cacheMS = Performance.milliseconds(since: cacheStart)
            let matched = model.output == translated && model.notice == "来自缓存"
            cacheRows.append(["fixture": fixture.0,"ms": cacheMS,"requests": transport.count-beforeCache,"new_network_metrics": measurements.networks.count-beforeMetrics,"matches_first_result": matched])
            guard matched,transport.count == beforeCache else { throw AppFailure("缓存验证失败") }
            FileHandle.standardError.write(Data("\(index+1)/8 真实翻译和缓存复查完成\n".utf8))
        }
        return ["mode": warm ? "warm" : "baseline","model": DeepSeekEngine.model,"warmup": warmup,"method": "same 5 short sentences + 3 paragraphs; production TextTranslationModel, DeepSeekEngine, URLSessionTransport and TranslationCache; first output/complete observed through Combine; no history; empty isolated cache per run; DNS+connect includes TLS; wait residual includes scheduling/network/server, not server-only time", "translations": rows,"cache": cacheRows,"first_request": rows[0],"subsequent_first_content": stats(rows.dropFirst().compactMap { $0["first_content_ms"] as? Double }),"subsequent_total": stats(rows.dropFirst().compactMap { $0["total_ms"] as? Double }),"short_first_content": stats(Array(rows.prefix(5)).compactMap { $0["first_content_ms"] as? Double }),"paragraph_total": stats(Array(rows.suffix(3)).compactMap { $0["total_ms"] as? Double })]
    }
    @MainActor static func ocr(_ root: URL) async throws -> [String: Any] {
        let engine = OCREngine(); var rows: [[String: Any]] = []; var times: [Double] = []
        for index in 0..<30 {
            let expected = OCRFixture.texts[index%3], image = try OCRFixture.image(expected)
            if index < 3 { try OCRFixture.write(image,to: root.appendingPathComponent("build/ocr-fixture-\(index).png")) }
            let start = Performance.now()
            do {
                let text = try await engine.recognize(image), ms = Performance.milliseconds(since: start)
                let matched = OCRFixture.matches(text,expected)
                rows.append(["run": index+1,"expected": expected,"recognized_text": text,"matches": matched,"ms": ms])
                if matched { times.append(ms) }
            } catch { rows.append(["run": index+1,"expected": expected,"matches": false,"domain": (error as NSError).domain,"code": (error as NSError).code]) }
        }
        return ["method": "30 actual Vision calls on explicit upright 1200x320 sRGB CoreText render, 48pt; full expected text checked ignoring whitespace/case; rendering excluded; no screenshot", "runs": rows,"matched": times.count,"timing": stats(times)]
    }
    @MainActor static func main() async {
        do {
            guard CommandLine.arguments.count >= 3 else { throw AppFailure("usage: real-environment-check APP_DIR local|ocr|baseline|warm") }
            let root = URL(fileURLWithPath: CommandLine.arguments[1]), mode = CommandLine.arguments[2]
            let value: [String: Any]
            switch mode {
            case "local": value = try await local(root)
            case "ocr": value = try await ocr(root)
            case "baseline","warm": value = try await network(root,warm: mode == "warm")
            default: throw AppFailure("未知测试模式")
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: value,options: [.prettyPrinted,.sortedKeys]),as: UTF8.self))
            if mode == "ocr",value["matched"] as? Int != 30 { exit(1) }
        } catch {
            // Print only known app failures; never dump a URLRequest, response body or key.
            let message: String
            if (error as? DeepSeekFailure) == .missingKey { message = "缺少 DEEPSEEK_API_KEY 环境变量；未发送请求" }
            else { message = error is AppFailure || error is DeepSeekFailure ? error.localizedDescription : "真实环境测试失败（\((error as NSError).domain) \((error as NSError).code)）" }
            FileHandle.standardError.write(Data((message+"\n").utf8)); exit(1)
        }
    }
}
