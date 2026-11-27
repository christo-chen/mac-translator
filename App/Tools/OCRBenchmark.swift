import Foundation
import AppKit

@main struct OCRBenchmark {
    @MainActor static func image(_ text: String) throws -> CGImage {
        try OCRFixture.image(text)
    }
    @MainActor static func main() async throws {
        let engine = OCREngine(), texts = ["Hello world", "你好世界", "Hello 世界 Swift 翻译"]
        let images = try texts.map { try image($0) }
        var rows: [[String: Any]] = [], times: [Double] = []
        for i in 0..<30 {
            let start = Performance.now()
            do {
                let result = try await engine.recognize(images[i % 3])
                let time = Performance.milliseconds(since: start)
                let matched = OCRFixture.matches(result,texts[i%3])
                rows.append(["run": i+1,"fixture": i%3,"ms": time,"success": matched,"recognized_text": result,"expected": texts[i%3]])
                if matched { times.append(time) }
            } catch { rows.append(["run": i+1,"success": false,"error_code": (error as NSError).code,"error_domain": (error as NSError).domain]) }
        }
        var output: [String: Any] = ["method": "30 in-memory rendered 1200x320 images, system font 48pt, English/Chinese/mixed round robin; Vision accurate en-US+zh-Hans; image rendering excluded, OCR actor roundtrip included; includes first Vision invocation; no screen capture", "runs": rows,"successful_runs": times.count]
        if !times.isEmpty {
            let s = times.sorted(), n = s.count
            output["median_ms"] = (s[(n-1)/2]+s[n/2])/2; output["p95_ms"] = s[Int(ceil(Double(n)*0.95))-1]; output["max_ms"] = s[n-1]; output["first_ms"] = times[0]
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted,.sortedKeys]), as: UTF8.self))
        if times.count != 30 { exit(1) }
    }
}
