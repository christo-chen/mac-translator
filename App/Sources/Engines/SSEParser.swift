import Foundation

// Derived from the phase-0 byte parser. Decode only complete UTF-8 lines.
struct SSEParser {
    private var line: [UInt8] = []
    private var dataLines: [String] = []
    private var previousCR = false
    private var eventSize = 0
    mutating func feed(_ byte: UInt8) throws -> String? {
        if previousCR && byte == 10 { previousCR = false; return nil }
        previousCR = byte == 13
        if byte == 10 || byte == 13 {
            guard let value = String(bytes: line, encoding: .utf8) else { throw DeepSeekFailure.invalidStream }
            line.removeAll(keepingCapacity: true)
            if value.isEmpty {
                guard !dataLines.isEmpty else { return nil }
                let event = dataLines.joined(separator: "\n")
                dataLines.removeAll(keepingCapacity: true); eventSize = 0
                return event
            }
            if value.hasPrefix("data:") {
                var payload = String(value.dropFirst(5))
                if payload.hasPrefix(" ") { payload.removeFirst() }
                eventSize += payload.utf8.count
                guard eventSize <= 1_048_576 else { throw DeepSeekFailure.invalidStream }
                dataLines.append(payload)
            }
        } else {
            line.append(byte)
            guard line.count <= 1_048_576 else { throw DeepSeekFailure.invalidStream }
        }
        return nil
    }
}
struct ContentChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable { let content: String?; let reasoning_content: String? }
        let index: Int
        let delta: Delta
        let finish_reason: String?
    }
    let choices: [Choice]
}
enum DeepSeekFailure: Error, LocalizedError, Equatable {
    case missingKey, firstTimeout, totalTimeout, http(Int), invalidStream, interrupted, network, cancelled
    var errorDescription: String? {
        switch self {
        case .missingKey: return "尚未设置 DeepSeek API Key，请打开设置填写"
        case .firstTimeout: return "10 秒内未收到译文，请检查网络后重试"
        case .totalTimeout: return "请求超时，请重试"
        case .http(let code): return "DeepSeek 接口错误（HTTP \(code)），请检查 Key、余额或稍后重试"
        case .invalidStream: return "DeepSeek 返回了无法识别的流式响应，请重试"
        case .interrupted: return "响应中断或内容未完整生成，请重试"
        case .network: return "网络连接失败，请检查网络后重试"
        case .cancelled: return "已停止"
        }
    }
}
