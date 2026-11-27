import SwiftUI

typealias DocumentRequest = @Sendable ([ChatMessage]) async throws -> String
typealias DocumentAdmission = @Sendable (UUID) async throws -> Void
typealias DocumentRoutedRequest = @Sendable ([ChatMessage],UUID) async throws -> String

@MainActor final class DocumentTranslationModel: ObservableObject {
    @Published var document: DocumentContent?
    @Published var notice = ""
    @Published private(set) var reading = false
    @Published private(set) var running = false
    @Published private(set) var paused = false
    @Published private(set) var preparing = false
    @Published private(set) var readProgress = ""
    @Published private(set) var estimatedRequests = 0
    private let reader: DocumentReader
    private let cache: TranslationCache?
    private let request: DocumentRoutedRequest
    private let admission: DocumentAdmission?
    private var admissionTask: Task<Void,Never>?
    private var documentSessionID = UUID()
    private var readingTask: Task<Void,Never>?
    private var workers: [UUID: Task<Void,Never>] = [:]
    private var generation = UUID()
    private var direction = TranslationDirection.toChinese
    init(reader: DocumentReader = DocumentReader(),cache: TranslationCache?,request: @escaping DocumentRequest,admission: DocumentAdmission? = nil,routedRequest: DocumentRoutedRequest? = nil) {
        self.reader = reader;self.cache = cache;self.request = routedRequest ?? { messages,_ in try await request(messages) };self.admission = admission
    }
    var completed: Int { document?.paragraphs.filter { $0.verbatim || $0.translation != nil }.count ?? 0 }
    var total: Int { document?.paragraphs.count ?? 0 }
    var incomplete: Bool { completed < total }
    func read(_ url: URL) {
        cancel(); document = nil; reading = true; notice = ""; readProgress = "正在读取…"
        let ticket = generation, reader = self.reader
        readingTask = Task {
            do {
                let result = try await Task.detached {
                    try await reader.read(url) { page,total in
                        await self.progress(page,total,ticket: ticket)
                    }
                }.cancellableValue()
                guard ticket == generation,!Task.isCancelled else { return }
                install(result); reading = false
            } catch {
                guard ticket == generation,!Task.isCancelled else { return }
                reading = false; notice = "读取失败：\(error.localizedDescription)"
            }
        }
    }
    private func progress(_ page: Int,_ total: Int,ticket: UUID) { if ticket == generation { readProgress = "正在读取第 \(page) / \(total) 页" } }
    func install(_ value: DocumentContent) {
        documentSessionID = UUID()
        document = value
        estimatedRequests = DocumentText.packs(value.paragraphs).count
        direction = TranslationPrompt.direction(value.paragraphs.filter { !$0.verbatim }.map(\.source).joined(separator: "\n"))
    }
    func start() { begin(clearErrors: true) }
    private func begin(clearErrors: Bool) {
        guard document != nil,!reading,!preparing else { return }
        func launch() {
            if clearErrors { for i in document!.paragraphs.indices { document!.paragraphs[i].error = nil } }
            running = true;paused = false;notice = "";schedule()
        }
        guard let admission else { launch();return }
        let ticket = generation,id = documentSessionID
        preparing = true;notice = ""
        admissionTask = Task {
            do {
                try await admission(id);try Task.checkCancellation()
                guard ticket == generation else { return };preparing = false;launch()
            } catch {
                guard ticket == generation,!Task.isCancelled else { return }
                preparing = false;running = false;notice = error.localizedDescription
            }
        }
    }
    func pause() { paused = true }
    func resume() { guard running else { start(); return }; paused = false; schedule() }
    func cancel() {
        admissionTask?.cancel();admissionTask = nil;preparing = false
        generation = UUID(); readingTask?.cancel(); readingTask = nil
        workers.values.forEach { $0.cancel() }; workers = [:]
        reading = false; running = false; paused = false
        if document != nil { for i in document!.paragraphs.indices { document!.paragraphs[i].working = false } }
    }
    func retry(_ id: UUID) {
        guard let i = document?.paragraphs.firstIndex(where: { $0.id == id }) else { return }
        document!.paragraphs[i].error = nil
        if running { paused = false;schedule() } else { begin(clearErrors: false) }
    }
    private func schedule() {
        guard running,!paused,let document else { return }
        let available = document.paragraphs.filter { $0.error == nil }
        for ids in DocumentText.packs(available,maximum: 2-workers.count) {
            guard workers.count < 2 else { break }
            let worker = UUID(), ticket = generation
            for id in ids { update(id) { $0.working = true } }
            workers[worker] = Task {
                await translate(ids,ticket: ticket)
                guard ticket == generation else { return }
                workers[worker] = nil
                schedule()
            }
        }
        if workers.isEmpty { running = false; paused = false; notice = incomplete ? "部分段落未完成，可重试" : "翻译完成" }
    }
    private func translate(_ ids: [UUID],ticket: UUID) async {
        let sessionID = documentSessionID
        var pending: [DocumentParagraph] = []
        for id in ids {
            guard ticket == generation,!Task.isCancelled,let p = document?.paragraphs.first(where: { $0.id == id }) else { return }
            do {
                if let saved = try await cache?.get(DocumentText.cacheKey(p,direction: direction)) {
                    guard ticket == generation,!Task.isCancelled else { return }
                    update(id) { $0.translation = saved; $0.working = false }; continue
                }
                pending.append(p)
            } catch { fail(id,error: error,ticket: ticket) }
        }
        guard !pending.isEmpty,ticket == generation,!Task.isCancelled else { return }
        guard !paused else { for p in pending { update(p.id) { $0.working = false } }; return }
        if !pending.allSatisfy(\.individual) {
            let envelope = DocumentEnvelope(pending.map(\.source))
            do {
                let response = try await request(envelope.messages(direction: direction),sessionID)
                try Task.checkCancellation()
                if let results = envelope.parse(response) {
                    for (p,value) in zip(pending,results) { try await save(p,value: value,ticket: ticket) }
                    return
                }
                guard ticket == generation else { return }
                for p in pending { update(p.id) { $0.individual = true } }
            } catch is CancellationError { return }
            catch {
                // A package transport failure is attributed to each paragraph. Other workers continue.
                for p in pending { fail(p.id,error: error,ticket: ticket) }; return
            }
        }
        // Malformed/missing/extra delimiters: one request per paragraph, within this worker slot.
        for p in pending {
            guard ticket == generation,!Task.isCancelled else { return }
            guard !paused else { update(p.id) { $0.working = false }; continue }
            do {
                let single = DocumentEnvelope([p.source])
                let response = try await request(single.singleMessages(direction: direction),sessionID)
                guard let value = single.parseSingle(response) else { throw AppFailure("译文代码标记不匹配，请重试此段") }
                try await save(p,value: value,ticket: ticket)
            } catch is CancellationError { return }
            catch { fail(p.id,error: error,ticket: ticket) }
        }
    }
    private func save(_ p: DocumentParagraph,value: String,ticket: UUID) async throws {
        guard ticket == generation,!Task.isCancelled else { throw CancellationError() }
        try await cache?.put(DocumentText.cacheKey(p,direction: direction),value: value)
        guard ticket == generation,!Task.isCancelled else { throw CancellationError() }
        update(p.id) { $0.translation = value; $0.error = nil; $0.working = false }
    }
    private func fail(_ id: UUID,error: Error,ticket: UUID) { if ticket == generation && !Task.isCancelled { update(id) { $0.error = error.localizedDescription; $0.working = false } } }
    private func update(_ id: UUID,_ change: (inout DocumentParagraph) -> Void) {
        guard let i = document?.paragraphs.firstIndex(where: { $0.id == id }) else { return }; change(&document!.paragraphs[i])
    }
}
extension Task where Failure == Error {
    func cancellableValue() async throws -> Success {
        try await withTaskCancellationHandler(operation: { try await value },onCancel: { cancel() })
    }
}
