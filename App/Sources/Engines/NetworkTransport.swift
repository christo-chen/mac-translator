import Foundation

enum NetworkEvent { case response(Int, String), data(Data) }
protocol NetworkTransport {
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent, Error>
    func prewarm()
}
extension NetworkTransport { func prewarm() {} }
enum NetworkDefaults {
    static func make() -> NetworkTransport {
        #if DEBUG
        if KeyStore.isRunningUnitTests { return ClosedUnitTestTransport() }
        #endif
        return URLSessionTransport()
    }
}
#if DEBUG
private struct ClosedUnitTestTransport: NetworkTransport {
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent,Error> {
        AsyncThrowingStream { $0.finish(throwing: AppFailure("单元测试必须注入假传输层")) }
    }
}
#endif
// Export timings only: never retain URLRequest, headers, body or raw response.
struct NetworkTiming: Codable {
    let warmup: Bool
    let reusedConnection: Bool
    let proxyConnection: Bool
    let networkProtocol: String
    let httpStatus: Int?
    let requestBodyBytes: Int64
    let dnsMS: Double?
    let connectionMS: Double? // Includes TLS; do not add tlsMS again.
    let tlsMS: Double?
    let requestMS: Double?
    let responseWaitMS: Double?
    let fetchMS: Double?
    init(_ value: URLSessionTaskTransactionMetrics) {
        func ms(_ start: Date?,_ end: Date?) -> Double? {
            guard let start,let end else { return nil }; return max(0,end.timeIntervalSince(start)*1000)
        }
        warmup = value.request.httpMethod == "HEAD"
        reusedConnection = value.isReusedConnection; proxyConnection = value.isProxyConnection
        networkProtocol = value.networkProtocolName ?? "unknown"
        httpStatus = (value.response as? HTTPURLResponse)?.statusCode
        requestBodyBytes = value.countOfRequestBodyBytesBeforeEncoding
        dnsMS = ms(value.domainLookupStartDate,value.domainLookupEndDate)
        connectionMS = ms(value.connectStartDate,value.connectEndDate)
        tlsMS = ms(value.secureConnectionStartDate,value.secureConnectionEndDate)
        requestMS = ms(value.requestStartDate,value.requestEndDate)
        responseWaitMS = ms(value.requestEndDate,value.responseStartDate)
        fetchMS = ms(value.fetchStartDate,value.responseEndDate)
    }
}
// One reusable session; each stream cancels only its own URLSessionDataTask.
final class URLSessionTransport: NSObject, NetworkTransport, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var streams: [Int: AsyncThrowingStream<NetworkEvent, Error>.Continuation] = [:]
    private var session: URLSession!
    private let onMetrics: ((NetworkTiming) -> Void)?
    private var warmupTask: URLSessionDataTask?
    private var lastWarmup: UInt64?
    init(onMetrics: ((NetworkTiming) -> Void)? = nil) {
        self.onMetrics = onMetrics
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 120
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }
    static func warmupRequest() -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.deepseek.com/")!)
        request.httpMethod = "HEAD"; request.timeoutInterval = 5
        request.httpShouldHandleCookies = false
        return request // No Authorization, source text, body, model call or tokens.
    }
    func prewarm() {
        lock.lock(); defer { lock.unlock() }
        let now = Performance.now()
        guard warmupTask == nil, lastWarmup.map({ Double(now-$0)/1e9 >= 30 }) ?? true else { return }
        let task = session.dataTask(with: Self.warmupRequest())
        warmupTask = task; lastWarmup = now
        task.resume()
    }
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = session.dataTask(with: request)
            lock.lock(); streams[task.taskIdentifier] = continuation; lock.unlock()
            continuation.onTermination = { [weak self, weak task] _ in
                task?.cancel()
                guard let self, let task else { return }
                self.lock.lock(); self.streams.removeValue(forKey: task.taskIdentifier); self.lock.unlock()
            }
            task.resume()
        }
    }
    private func continuation(_ task: URLSessionTask) -> AsyncThrowingStream<NetworkEvent, Error>.Continuation? {
        lock.lock(); defer { lock.unlock() }; return streams[task.taskIdentifier]
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            continuation(dataTask)?.yield(.response(http.statusCode, http.value(forHTTPHeaderField: "Content-Type") ?? ""))
            completionHandler(.allow)
        } else { completionHandler(.cancel) }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { continuation(dataTask)?.yield(.data(data)) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if warmupTask?.taskIdentifier == task.taskIdentifier {
            warmupTask = nil
            if error != nil { lastWarmup = nil }
        }
        let stream = streams.removeValue(forKey: task.taskIdentifier); lock.unlock()
        if let error { stream?.finish(throwing: error) } else { stream?.finish() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        for transaction in metrics.transactionMetrics { onMetrics?(NetworkTiming(transaction)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward credentials to another endpoint.
    }
}
