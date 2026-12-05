import SwiftUI

struct ChatTurn: Identifiable, Equatable {
    let id: UUID
    let user: String
    var assistant: String
    var complete: Bool
    init(user: String) { id = UUID(); self.user = user; assistant = ""; complete = false }
}
enum ChatMessages {
    static func assemble(completed: [ChatTurn], user: String) -> [ChatMessage] {
        var messages = [ChatMessage(role: "system", content: "You are a helpful bilingual dictionary and translation assistant. Answer the user's language questions accurately and clearly.")]
        for turn in completed where turn.complete {
            messages.append(ChatMessage(role: "user", content: turn.user)); messages.append(ChatMessage(role: "assistant", content: turn.assistant))
        }
        messages.append(ChatMessage(role: "user", content: user)); return messages
    }
}
@MainActor final class ChatModel: ObservableObject {
    @Published var turns: [ChatTurn] = []
    @Published var draft = ""
    @Published var isLoading = false
    @Published var errorMessage = ""
    var openSettings: (() -> Void)?
    private let engine: DeepSeekEngine
    private let keyProvider: @Sendable () throws -> String
    private var task: Task<Void, Never>?
    private var generation = UUID()
    init(engine: DeepSeekEngine = DeepSeekEngine(), keyProvider: @escaping @Sendable () throws -> String = { try KeyStore.read() ?? "" }) { self.engine = engine; self.keyProvider = keyProvider }
    func send() {
        let input = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !isLoading else { return }
        turns.append(ChatTurn(user: input))
        draft = ""
        sendTurn(at: turns.count - 1)
    }
    #if APP_STORE
    func continueAfterConsent() {
        guard !isLoading, errorMessage == AIConsentRequired.message, let index = turns.indices.last else { return }
        sendTurn(at: index)
    }
    #endif
    private func sendTurn(at index: Int) {
        let messages = ChatMessages.assemble(completed: turns, user: turns[index].user)
        isLoading = true; errorMessage = ""; generation = UUID(); let ticket = generation
        task = Task {
            do {
                let key = try await KeyStore.keyForAI(using: keyProvider)
                for try await text in engine.stream(messages: messages,key: key,purpose: .chat) {
                    guard !Task.isCancelled, ticket == generation else { return }
                    turns[index].assistant += text
                }
                guard !Task.isCancelled, ticket == generation else { return }
                turns[index].complete = true; isLoading = false
            } catch {
                guard !Task.isCancelled, ticket == generation else { return }
                errorMessage = error.localizedDescription; isLoading = false
            }
        }
    }
    func stop() { generation = UUID(); task?.cancel(); task = nil; isLoading = false; errorMessage = "已停止" }
    func about(_ word: String) { draft = "请解释 \(word) 的常见含义、用法，并给出例句。" }
}
