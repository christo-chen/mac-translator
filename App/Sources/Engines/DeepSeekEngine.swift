import Foundation

private actor FirstContentGate {
    var received = false
    func mark() -> Bool { let first = !received; received = true; return first }
}
struct DeepSeekTiming: Codable {
    let startedUptimeNS: UInt64
    let setupMS: Double
    let headersMS: Double?
    let firstContentMS: Double?
    let totalMS: Double
    let succeeded: Bool
}
private final class StreamTiming: @unchecked Sendable {
    private let lock = NSLock()
    private var setup: Double = 0, headers: Double?, first: Double?
    private var succeeded = false
    let start = Performance.now()
    func prepared() { lock.lock(); setup = Performance.milliseconds(since: start); lock.unlock() }
    func response() { lock.lock(); headers = Performance.milliseconds(since: start); lock.unlock() }
    func content() { lock.lock(); if first == nil { first = Performance.milliseconds(since: start) }; lock.unlock() }
    func complete() { lock.lock(); succeeded = true; lock.unlock() }
    func snapshot() -> DeepSeekTiming {
        lock.lock(); defer { lock.unlock() }
        return DeepSeekTiming(startedUptimeNS: start,setupMS: setup,headersMS: headers,firstContentMS: first,totalMS: Performance.milliseconds(since: start),succeeded: succeeded)
    }
}
// Immutable configuration; stream state is per request and production transports synchronize access.
final class DeepSeekEngine: TranslationEngine, @unchecked Sendable {
    static let model = "deepseek-flash"
    static let endpoint = URL(string: "https://api.deepseek.com/chat/completions")!
    private let transport: NetworkTransport
    private let firstTimeout: UInt64
    private let totalTimeout: UInt64
    private let onTiming: ((DeepSeekTiming) -> Void)?
    let proxy: AIProxyClient?
    init(transport: NetworkTransport = NetworkDefaults.make(), firstTimeout: TimeInterval = 10, totalTimeout: TimeInterval = 120, onTiming: ((DeepSeekTiming) -> Void)? = nil,proxyURL: URL? = AIProxyClient.configuredURL(),deviceID: @escaping @Sendable () throws -> String = { try AIProxyDeviceID.loadOrCreate() }) {
        self.transport = transport; self.firstTimeout = UInt64(firstTimeout * 1e9); self.totalTimeout = UInt64(totalTimeout * 1e9)
        self.onTiming = onTiming
        self.proxy = proxyURL.map { AIProxyClient(baseURL: $0,transport: transport,deviceID: deviceID) }
    }
    static func request(messages: [ChatMessage], key: String) throws -> URLRequest {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DeepSeekFailure.missingKey }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let messageObjects = messages.map { ["role": $0.role, "content": $0.content] }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "thinking": ["type": "disabled"], "stream": true, "temperature": 0, "max_tokens": 8192, "messages": messageObjects])
        return request
    }
    #if APP_STORE
    @MainActor
    #endif
    func prewarm() {
        #if APP_STORE
        guard AIConsent.shared.accepted else { return }
        #endif
        transport.prewarm()
    }
    func requireService(key: String) throws { if key.isEmpty && proxy == nil { throw DeepSeekFailure.missingKey } }
    func stream(messages: [ChatMessage], key: String,purpose: AIPurpose = .translate,context: AIRequestContext = AIRequestContext()) -> AsyncThrowingStream<String, Error> {
        let timing = StreamTiming()
        return AsyncThrowingStream { continuation in
            let worker = Task {
                let started = Performance.now()
                let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "正在翻译")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                do {
                    let usingProxy = key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    #if APP_STORE
                    try await AIConsent.shared.require()
                    try requireService(key: key)
                    #endif
                    let request: URLRequest
                    if usingProxy {
                        guard let proxy else { throw DeepSeekFailure.missingKey }
                        request = try await proxy.chat(messages: messages,purpose: purpose,context: context)
                    } else { request = try Self.request(messages: messages,key: key) }
                    timing.prepared()
                    let gate = FirstContentGate()
                    try await withThrowingTaskGroup(of: Bool.self) { group in
                        group.addTask { [transport] in
                            var parser = SSEParser(), finish: String?, hasText = false, gotResponse = false,errorData = Data()
                            for try await event in transport.events(for: request) {
                                try Task.checkCancellation()
                                switch event {
                                case let .response(status, type):
                                    timing.response()
                                    if status != 200 && !usingProxy { throw DeepSeekFailure.http(status) }
                                    if status != 200 { continue }
                                    guard type.lowercased().contains("text/event-stream") else { throw DeepSeekFailure.invalidStream }
                                    gotResponse = true
                                case .data(let data):
                                    if !gotResponse && usingProxy { errorData.append(data);if errorData.count > 8192 { throw AIProxyFailure.upstreamError };continue }
                                    guard gotResponse else { throw DeepSeekFailure.invalidStream }
                                    for byte in data {
                                        guard let payload = try parser.feed(byte) else { continue }
                                        if payload == "[DONE]" {
                                            guard hasText, finish == "stop" else { throw DeepSeekFailure.interrupted }
                                            Performance.shared.record(.deepSeekTotal, since: started)
                                            timing.complete()
                                            return true
                                        }
                                        guard let chunk = try? JSONDecoder().decode(ContentChunk.self, from: Data(payload.utf8)) else { throw DeepSeekFailure.invalidStream }
                                        for choice in chunk.choices where choice.index == 0 {
                                            if let reasoning = choice.delta.reasoning_content, !reasoning.isEmpty { throw DeepSeekFailure.invalidStream }
                                            if let text = choice.delta.content, !text.isEmpty {
                                                if await gate.mark() { timing.content(); Performance.shared.record(.deepSeekFirst, since: started) }
                                                hasText = true; continuation.yield(text)
                                            }
                                            finish = choice.finish_reason ?? finish
                                        }
                                    }
                                }
                            }
                            if usingProxy && !gotResponse { throw AIProxyFailure.decode(errorData) }
                            throw DeepSeekFailure.interrupted
                        }
                        group.addTask { [firstTimeout] in
                            try await Task.sleep(nanoseconds: firstTimeout)
                            if !(await gate.received) { throw DeepSeekFailure.firstTimeout }
                            return false
                        }
                        group.addTask { [totalTimeout] in
                            try await Task.sleep(nanoseconds: totalTimeout); throw DeepSeekFailure.totalTimeout
                        }
                        while let complete = try await group.next() {
                            if complete { group.cancelAll(); return }
                        }
                    }
                    onTiming?(timing.snapshot()); continuation.finish()
                } catch {
                    onTiming?(timing.snapshot())
                    #if APP_STORE
                    if error is AIConsentRequired { continuation.finish(throwing: error); return }
                    #endif
                    if Task.isCancelled || error is CancellationError { continuation.finish(throwing: DeepSeekFailure.cancelled) }
                    else if let proxyError = error as? AIProxyFailure { proxy?.record(proxyError);continuation.finish(throwing: proxyError) }
                    else if let known = error as? DeepSeekFailure { continuation.finish(throwing: known) }
                    else if (error as? URLError)?.code == .timedOut { continuation.finish(throwing: DeepSeekFailure.totalTimeout) }
                    else { continuation.finish(throwing: DeepSeekFailure.network) }
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }
    func events(for request: EngineRequest) async -> AsyncThrowingStream<EngineEvent, Error> {
        let messages = TranslationPrompt.messages(request.text, direction: TranslationPrompt.direction(request.text))
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let key = try await KeyStore.keyForAI { try KeyStore.read() ?? "" }
                    for try await text in stream(messages: messages, key: key) { continuation.yield(.text(text)) }
                    continuation.yield(.finished); continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
