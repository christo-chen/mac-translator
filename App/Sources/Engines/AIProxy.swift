import Foundation
import Security

enum AIPurpose: String, Codable, Sendable { case lookup, chat, translate, caption, document }
struct AICaptionSegment: Codable, Sendable, Equatable { let id: String; let seconds: Double }
struct AIRequestContext: Sendable {
    var captionSegments: [AICaptionSegment] = []
    var documentToken: String? = nil
}
typealias AICaptionRequest = @Sendable ([ChatMessage],[AICaptionSegment]) async throws -> String
enum AIProxyFailure: String, Error, LocalizedError, Codable, Sendable {
    case rateLimited = "rate_limited", captionQuota = "caption_quota", documentQuota = "document_quota", globalPaused = "global_paused", badRequest = "bad_request", upstreamError = "upstream_error"
    var errorDescription: String? {
        switch self {
        case .rateLimited: return "请求过于频繁，请稍后再试\nToo many requests. Please try again later."
        case .captionQuota: return "今日免费同传精修额度已用完，可在设置中填入您自己的 API Key\nToday's free caption refinement quota is used up. You can add your own API key in Settings."
        case .documentQuota: return "今日免费文档翻译额度已用完，可在设置中填入您自己的 API Key\nToday's free document quota is used up. You can add your own API key in Settings."
        case .globalPaused: return "今日免费额度已用完，明天自动恢复；也可在设置中填入您自己的 API Key\nToday's free allowance is used up and resets tomorrow. You can also add your own API key in Settings."
        case .badRequest: return "请求不符合免费服务限制，请缩短内容后重试\nThis request exceeds the free service limits. Please shorten it and try again."
        case .upstreamError: return "免费 AI 服务暂时不可用，请稍后重试\nThe free AI service is temporarily unavailable. Please try again later."
        }
    }
    static func decode(_ data: Data) -> Self {
        struct Envelope: Decodable { struct Body: Decodable { let code: AIProxyFailure }; let error: Body }
        return (try? JSONDecoder().decode(Envelope.self,from: data).error.code) ?? .upstreamError
    }
}
enum AIFundingText {
    static let chinese = "AI 功能目前由开发者自费提供。如经常使用，建议在设置中填入您自己的 API Key。"
    static let english = "AI features are currently funded by the developer. If you use them often, please consider adding your own API key in Settings."
}
enum AIFundingPolicy {
    static func shouldShow(configured: Bool,ownKey: String?,handled: Bool,allowed: Bool = true) -> Bool {
        configured && allowed && !handled && ownKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
    }
}
struct AIProxyQuota: Decodable, Sendable {
    let caption_seconds: Double
    let document_count: Int
    let global_paused: Bool
}
struct AIDocumentGrant: Decodable, Sendable { let document_token: String; let expires_at: TimeInterval }
enum AIProxyDeviceID {
    static func loadOrCreate() throws -> String {
        #if DEBUG
        if KeyStore.isRunningUnitTests { throw AppFailure("单元测试必须注入设备标识存储") }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainService.proxyDeviceID.rawValue,
            kSecAttrAccount as String: "device-id"
        ]
        func read() throws -> String? {
            var request = query;request[kSecReturnData as String] = true;request[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary,&result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess,let data = result as? Data,let value = String(data: data,encoding: .utf8),UUID(uuidString: value) != nil else { throw AppFailure("无法读取免费额度设备标识（\(status)）") }
            return value
        }
        if let existing = try read() { return existing }
        let value = UUID().uuidString;var add = query;add[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(add as CFDictionary,nil)
        if status == errSecDuplicateItem,let existing = try read() { return existing }
        guard status == errSecSuccess else { throw AppFailure("无法保存免费额度设备标识（\(status)）") }
        return value
    }
}
final class AIProxyClient: @unchecked Sendable {
    let baseURL: URL
    private let transport: NetworkTransport
    private let deviceID: @Sendable () throws -> String
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var captionBlockedUntil: Date?
    init(baseURL: URL,transport: NetworkTransport,deviceID: @escaping @Sendable () throws -> String,clock: @escaping @Sendable () -> Date = { Date() }) {
        self.baseURL = baseURL;self.transport = transport;self.deviceID = deviceID;self.clock = clock
    }
    static func configuredURL(_ value: String? = Bundle.main.object(forInfoDictionaryKey: "AIProxyBaseURL") as? String) -> URL? {
        guard let value,!value.isEmpty,let url = URL(string: value),url.scheme == "https",url.host?.isEmpty == false,url.user == nil,url.password == nil,url.query == nil,url.fragment == nil else { return nil }
        return url
    }
    func prepareIdentity() throws {
        guard UUID(uuidString: try deviceID()) != nil else { throw AIProxyFailure.badRequest }
    }
    var captionAvailable: Bool { lock.lock();defer { lock.unlock() };return captionBlockedUntil.map { clock() >= $0 } ?? true }
    func record(_ error: AIProxyFailure) {
        guard error == .captionQuota else { return }
        var calendar = Calendar(identifier: .gregorian);calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        lock.lock();captionBlockedUntil = calendar.date(byAdding: .day,value: 1,to: calendar.startOfDay(for: clock()));lock.unlock()
    }
    private func request(_ path: String,body: [String:Any]? = nil) async throws -> URLRequest {
        #if APP_STORE
        let id = try await AIConsent.shared.withKeychainAccess(deviceID)
        #else
        let id = try deviceID()
        #endif
        guard UUID(uuidString: id) != nil else { throw AIProxyFailure.badRequest }
        var request = URLRequest(url: baseURL.appendingPathComponent(path));request.httpMethod = body == nil ? "GET" : "POST";request.timeoutInterval = 10
        request.setValue(id,forHTTPHeaderField: "X-Device-ID");request.setValue("application/json",forHTTPHeaderField: "Content-Type")
        #if APP_STORE
        request.setValue(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, forHTTPHeaderField: "X-App-Version")
        #endif
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        return request
    }
    func chat(messages: [ChatMessage],purpose: AIPurpose,context: AIRequestContext) async throws -> URLRequest {
        if purpose == .caption && !captionAvailable { throw AIProxyFailure.captionQuota }
        var body: [String:Any] = ["purpose":purpose.rawValue,"messages":messages.map { ["role":$0.role,"content":$0.content] }]
        if purpose == .caption { body["caption_segments"] = context.captionSegments.map { ["id":$0.id,"seconds":$0.seconds] as [String:Any] } }
        if let token = context.documentToken { body["document_token"] = token }
        var result = try await request("v1/chat",body: body);result.setValue("text/event-stream",forHTTPHeaderField: "Accept");result.timeoutInterval = 120
        return result
    }
    private struct HTTPResult: Sendable { let status: Int;let data: Data }
    private func json<T: Decodable & Sendable>(_ request: URLRequest,as type: T.Type) async throws -> T {
        let result = try await withThrowingTaskGroup(of: HTTPResult.self) { group in
            group.addTask { [transport] in
                var status = 0,data = Data()
                for try await event in transport.events(for: request) {
                    try Task.checkCancellation()
                    switch event { case .response(let value,_): status = value;case .data(let chunk): data.append(chunk);if data.count > 65536 { throw AIProxyFailure.upstreamError } }
                }
                return HTTPResult(status: status,data: data)
            }
            group.addTask { try await Task.sleep(nanoseconds: 10_000_000_000);throw DeepSeekFailure.totalTimeout }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw AIProxyFailure.upstreamError };return first
        }
        guard result.status == 200 else { let error = AIProxyFailure.decode(result.data);record(error);throw error }
        do { return try JSONDecoder().decode(type,from: result.data) } catch { throw AIProxyFailure.upstreamError }
    }
    func quota() async throws -> AIProxyQuota {
        let value = try await json(request("v1/quota"),as: AIProxyQuota.self)
        guard value.caption_seconds.isFinite,value.caption_seconds >= 0,value.document_count >= 0 else { throw AIProxyFailure.upstreamError };return value
    }
    func startDocument(_ id: UUID) async throws -> AIDocumentGrant {
        let value = try await json(request("v1/document/start",body: ["document_id":id.uuidString]),as: AIDocumentGrant.self)
        guard UUID(uuidString: value.document_token) != nil,value.expires_at.isFinite,value.expires_at > 0 else { throw AIProxyFailure.upstreamError };return value
    }
}
actor AIDocumentSessions {
    private let engine: DeepSeekEngine
    private let clock: @Sendable () -> Date
    private var grants: [UUID:AIDocumentGrant] = [:]
    private var pending: [UUID:Task<AIDocumentGrant,Error>] = [:]
    init(engine: DeepSeekEngine,clock: @escaping @Sendable () -> Date = { Date() }) { self.engine = engine;self.clock = clock }
    func context(_ id: UUID,key: String) async throws -> AIRequestContext {
        try engine.requireService(key: key)
        guard key.isEmpty,let proxy = engine.proxy else { return AIRequestContext() }
        if let grant = grants[id],grant.expires_at > clock().timeIntervalSince1970+2 { return AIRequestContext(documentToken: grant.document_token) }
        if pending[id] == nil { pending[id] = Task { try await proxy.startDocument(id) } }
        do {
            let grant = try await pending[id]!.value;pending[id] = nil;grants[id] = grant
            return AIRequestContext(documentToken: grant.document_token)
        } catch { pending[id] = nil;throw error }
    }
    func invalidate(_ id: UUID) { grants[id] = nil }
}
