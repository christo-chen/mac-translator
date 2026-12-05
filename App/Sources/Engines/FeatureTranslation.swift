import Foundation

enum FeatureTranslation {
    static func collect(engine: DeepSeekEngine,messages: [ChatMessage],key: String,purpose: AIPurpose,context: AIRequestContext = AIRequestContext()) async throws -> String {
        var output = ""
        for try await chunk in engine.stream(messages: messages,key: key,purpose: purpose,context: context) { try Task.checkCancellation();output += chunk }
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppFailure("翻译服务未返回文字") }
        return output
    }
    static func request(engine: DeepSeekEngine,purpose: AIPurpose = .document,keyProvider: @escaping @Sendable () throws -> String = { try KeyStore.read() ?? "" }) -> DocumentRequest {
        { messages in
            try await collect(engine: engine,messages: messages,key: KeyStore.keyForAI(using: keyProvider),purpose: purpose)
        }
    }
    static func document(engine: DeepSeekEngine,keyProvider: @escaping @Sendable () throws -> String) -> (DocumentAdmission,DocumentRoutedRequest) {
        let sessions = AIDocumentSessions(engine: engine)
        return ({ id in _ = try await sessions.context(id,key: KeyStore.keyForAI(using: keyProvider)) },{ messages,id in
            let key = try await KeyStore.keyForAI(using: keyProvider),context = try await sessions.context(id,key: key)
            do { return try await collect(engine: engine,messages: messages,key: key,purpose: .document,context: context) }
            catch AIProxyFailure.badRequest where key.isEmpty {
                await sessions.invalidate(id)
                let renewed = try await sessions.context(id,key: key)
                return try await collect(engine: engine,messages: messages,key: key,purpose: .document,context: renewed)
            }
        })
    }
    #if DEBUG
    static func fakeDocument(_ messages: [ChatMessage]) async throws -> String {
        try await Task.sleep(nanoseconds: 80_000_000)
        return (messages.last?.content ?? "").components(separatedBy: "\n").map { line in
            line.hasPrefix("⟪P_") || line.isEmpty ? line : "测试文档译文："+line
        }.joined(separator: "\n")
    }
    #endif
}
