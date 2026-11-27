import Foundation
import Translation

enum CaptionAppleSession {
    static func configuration(source: Locale.Language,target: Locale.Language,compatibility: MacOSCompatibility = .current) -> TranslationSession.Configuration {
        if #available(macOS 26.4,*),compatibility.usesTranslationStrategy { return .init(source: source,target: target,preferredStrategy: .lowLatency) }
        return .init(source: source,target: target)
    }
    static func availability(compatibility: MacOSCompatibility = .current) -> LanguageAvailability {
        if #available(macOS 26.4,*),compatibility.usesTranslationStrategy { return LanguageAvailability(preferredStrategy: .lowLatency) }
        return LanguageAvailability()
    }
    static func installed(source: Locale.Language,target: Locale.Language,compatibility: MacOSCompatibility = .current) -> TranslationSession {
        if #available(macOS 26.4,*),compatibility.usesTranslationStrategy { return TranslationSession(installedSource: source,target: target,preferredStrategy: .lowLatency) }
        return TranslationSession(installedSource: source,target: target)
    }
}

actor CaptionTranslation {
    let cache: TranslationCache?
    private struct PreparedSession { let id = UUID(); let task: Task<TranslationSession,Error> }
    private var sessions: [CaptionLanguage:PreparedSession] = [:]
    let request: DocumentRequest
    private let meteredRequest: AICaptionRequest?
    init(cache: TranslationCache?,request: @escaping DocumentRequest,meteredRequest: AICaptionRequest? = nil) { self.cache = cache;self.request = request;self.meteredRequest = meteredRequest }
    func reset(_ language: CaptionLanguage) {
        guard let previous = sessions.removeValue(forKey: language) else { return }
        previous.task.cancel()
        Task { if let session = try? await previous.task.value { session.cancel() } }
    }
    func prepare(_ language: CaptionLanguage) async throws {
        if sessions[language] == nil {
            sessions[language] = PreparedSession(task: Task {
                let source = Locale.Language(identifier: language.sourceCode),target = Locale.Language(identifier: language.targetCode)
                guard await CaptionAppleSession.availability().status(from: source,to: target) == .installed else { throw CaptionServiceError.translationDownload }
                let session = CaptionAppleSession.installed(source: source,target: target)
                try await withTaskCancellationHandler { try await session.prepareTranslation() } onCancel: { session.cancel() }
                return session
            })
        }
        let current = sessions[language]!
        do { _ = try await withTaskCancellationHandler { try await current.task.value } onCancel: { current.task.cancel() } }
        catch { if sessions[language]?.id == current.id { sessions[language] = nil }; throw error }
    }
    func translate(_ texts: [String],engine: CaptionEngine,language: CaptionLanguage) async throws -> [String] {
        if engine == .apple {
            try await prepare(language)
            guard let pending = sessions[language] else { throw AppFailure("苹果翻译会话未就绪") }
            let session = try await pending.task.value
            do {
                return try await withTaskCancellationHandler {
                    var results: [String] = []
                    for text in texts { try Task.checkCancellation(); results.append(try await session.translate(text).targetText) }
                    return results
                } onCancel: { session.cancel() }
            } catch { if sessions[language]?.id == pending.id { sessions[language] = nil }; throw error }
        }
        return try await refine(texts,contexts: Array(repeating: [],count: texts.count),language: language)
    }
    /// Provisional cancellation must never cancel the prepared formal-sentence session.
    func temporary(_ texts: [String],language: CaptionLanguage) async throws -> [String] {
        let source = Locale.Language(identifier: language.sourceCode),target = Locale.Language(identifier: language.targetCode)
        guard await CaptionAppleSession.availability().status(from: source,to: target) == .installed else { throw CaptionServiceError.translationDownload }
        let session = CaptionAppleSession.installed(source: source,target: target)
        return try await withTaskCancellationHandler {
            try await session.prepareTranslation()
            var result: [String] = []
            for text in texts { try Task.checkCancellation(); result.append(try await session.translate(text).targetText) }
            return result
        } onCancel: { session.cancel() }
    }
    func refine(_ texts: [String],contexts: [[String]],language: CaptionLanguage,names: [String] = [],segments: [AICaptionSegment] = []) async throws -> [String] {
        let contexts = texts.indices.map { $0 < contexts.count ? Array(contexts[$0].suffix(2)) : [] }
        var values = Array<String?>(repeating: nil,count: texts.count), pending: [Int] = []
        for i in texts.indices {
            values[i] = try await cache?.get(CaptionPrompt.cacheKey(texts[i],context: contexts[i],language: language,names: names))
            if values[i] == nil { pending.append(i) }
        }
        if !pending.isEmpty {
            let billable = pending.compactMap { $0 < segments.count ? segments[$0] : nil }
            func send(_ messages: [ChatMessage]) async throws -> String {
                if let meteredRequest { return try await meteredRequest(messages,billable) }
                return try await request(messages)
            }
            let translated: [String]
            if pending.count == 1 {
                translated = [try await send(CaptionPrompt.messages(targets: [texts[pending[0]]],contexts: [contexts[pending[0]]],language: language,names: names))]
            } else {
                let envelope = DocumentEnvelope(pending.map { texts[$0] })
                let response = try await send(CaptionPrompt.messages(targets: pending.map { texts[$0] },contexts: pending.map { contexts[$0] },language: language,envelope: envelope,names: names))
                guard let parsed = envelope.parse(response) else { throw AppFailure("字幕译文分隔标记不匹配") }; translated = parsed
            }
            try Task.checkCancellation()
            guard translated.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw AppFailure("精修译文为空") }
            for (i,value) in zip(pending,translated) { try await cache?.put(CaptionPrompt.cacheKey(texts[i],context: contexts[i],language: language,names: names),value: value); values[i] = value }
        }
        return values.map { $0 ?? "" }
    }
}
