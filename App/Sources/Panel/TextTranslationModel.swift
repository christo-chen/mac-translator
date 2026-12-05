import SwiftUI

@MainActor final class TextTranslationModel: ObservableObject {
    @Published var input = "" { didSet { if input != oldValue { cancel(); output = ""; notice = "" } } }
    @Published private(set) var output = ""
    @Published private(set) var isLoading = false
    @Published private(set) var notice = ""
    @Published private(set) var needsKey = false
    var libraryChanged: (() -> Void)?
    var openSettings: (() -> Void)?
    private let engine: DeepSeekEngine
    private let cache: TranslationCache?
    private let users: UserStore?
    private let keyProvider: @Sendable () throws -> String
    private var task: Task<Void,Never>?
    private var generation = UUID()
    init(engine: DeepSeekEngine,cache: TranslationCache?,users: UserStore?,keyProvider: @escaping @Sendable () throws -> String = { try KeyStore.read() ?? "" }) {
        self.engine = engine; self.cache = cache; self.users = users; self.keyProvider = keyProvider
    }
    func shown() { engine.prewarm() }
    func translate() {
        cancel()
        let text = TextRouter.normalize(input)
        guard !text.isEmpty else { output = ""; notice = "请输入待翻译文本"; return }
        let direction = TranslationPrompt.direction(text), key = CacheKey(text: text,direction: TranslationPrompt.direction(text))
        let ticket = generation
        output = ""; isLoading = true; notice = ""; needsKey = false
        task = Task {
            do {
                if let saved = try await cache?.get(key) {
                    guard !Task.isCancelled,ticket == generation else { return }
                    output = saved; isLoading = false; notice = "来自缓存"
                    try await record(text,saved); return
                }
                let secret = try await KeyStore.keyForAI(using: keyProvider)
                for try await chunk in engine.stream(messages: TranslationPrompt.messages(text,direction: direction),key: secret) {
                    guard !Task.isCancelled,ticket == generation else { return }; output += chunk
                }
                guard !Task.isCancelled,ticket == generation else { return }
                let complete = output
                try await cache?.put(key,value: complete)
                guard !Task.isCancelled,ticket == generation else { return }
                isLoading = false; try await record(text,complete)
            } catch {
                guard !Task.isCancelled,ticket == generation else { return }
                isLoading = false; notice = error.localizedDescription; needsKey = (error as? DeepSeekFailure) == .missingKey
            }
        }
    }
    func cancel() {
        generation = UUID(); task?.cancel(); task = nil
        if isLoading { notice = "已停止" }; isLoading = false
    }
    private func record(_ text: String,_ result: String) async throws {
        if try await users?.record(text: text,result: result,kind: "translation",elapsed: 0,submitted: true) == true { libraryChanged?() }
    }
}
