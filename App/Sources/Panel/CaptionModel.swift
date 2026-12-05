import SwiftUI

enum CaptionSource: String, CaseIterable, Sendable { case computer = "电脑", microphone = "麦克风" }
enum CaptionEngine: String, CaseIterable, Sendable { case apple = "苹果", deepSeek = "DeepSeek" }
enum CaptionLanguage: String, CaseIterable, Sendable {
    case english = "英文", chinese = "中文"
    var locale: Locale { Locale(identifier: self == .english ? "en-US" : "zh-CN") }
    var direction: TranslationDirection { self == .english ? .toChinese : .toEnglish }
    var sourceCode: String { self == .english ? "en" : "zh-Hans" }
    var targetCode: String { self == .english ? "zh-Hans" : "en" }
}
struct CaptionUpdate: Sendable {
    let key: String
    let text: String
    let final: Bool
    var audioDuration: TimeInterval = 0
}
@MainActor protocol CaptionRecognizer: AnyObject {
    func start(source: CaptionSource,language: CaptionLanguage,update: @escaping (CaptionUpdate) -> Void,failure: @escaping (Error) -> Void) async throws
    func stop() async
    func download(language: CaptionLanguage) async throws
}
typealias CaptionPrepare = @Sendable (CaptionLanguage) async throws -> Void
typealias CaptionTranslate = @Sendable ([String],CaptionEngine,CaptionLanguage) async throws -> [String]
typealias CaptionNamedRefine = @Sendable ([String],[[String]],[String],CaptionLanguage) async throws -> [String]
typealias CaptionMeteredRefine = @Sendable ([String],[[String]],[String],CaptionLanguage,[AICaptionSegment]) async throws -> [String]
typealias CaptionRefine = @Sendable ([String],[[String]],CaptionLanguage) async throws -> [String]
enum CaptionTranslationState: String { case translating = "翻译中", waitingRefinement = "等待精修", settled = "已定" }
struct CaptionLine: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let source: CaptionSource
    let engine: CaptionEngine
    let language: CaptionLanguage
    var translation: String?
    var error: String?
    var context: [String] = []
    var quality: CaptionEngine?
    var appleFinished = false
    var refinementFinished = false
    var firstWordAt: TimeInterval = 0
    var finalizedAt: TimeInterval = 0
    var utteranceID = UUID()
    var refinementRequestedAt: TimeInterval?
    var stopped = false
    var audioDuration: TimeInterval = 0
    var translationState: CaptionTranslationState {
        if stopped { return .settled }
        if engine == .deepSeek && !refinementFinished { return .waitingRefinement }
        return translation == nil && error == nil ? .translating : .settled
    }
    var displayText: String { translation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? (error != nil ? "翻译失败" : stopped ? CaptionApplePolicy.endedText : "翻译中…") }
}
enum CaptionServiceError: LocalizedError, Equatable {
    case speechDownload, translationDownload, microphonePermission, speechPermission, capturePermission, unsupported
    var errorDescription: String? {
        switch self {
        case .speechDownload: return "需要下载设备端语音识别模型，请点击下载语音模型"
        case .translationDownload: return "需要安装翻译语言包，请点击下载翻译语言包"
        case .microphonePermission: return "未获得麦克风权限，请在系统设置中允许麦克风访问"
        case .speechPermission: return "未获得语音识别权限，请在系统设置中允许语音识别"
        case .capturePermission: return BuildCapabilities.appStore ? "电脑声音不可用。请在系统设置中允许屏幕与系统音频录制，或选择麦克风。" : "未获得屏幕与系统音频录制权限，请在系统设置中允许"
        case .unsupported: return "当前设备或语言不支持设备端语音识别"
        }
    }
    var privacyURL: URL? {
        let pane: String
        switch self {
        case .microphonePermission: pane = "Privacy_Microphone"
        case .speechPermission: pane = "Privacy_SpeechRecognition"
        case .capturePermission: pane = "Privacy_ScreenCapture"
        default: return nil
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?"+pane)
    }
}
@MainActor final class CaptionModel: ObservableObject {
    @Published var source = CaptionSource.computer
    @Published var engine = CaptionEngine.apple
    @Published var language = CaptionLanguage.english
    @Published private(set) var lines: [CaptionLine] = []
    @Published private(set) var interim = ""
    @Published private(set) var temporaryTranslation = ""
    @Published private(set) var temporaryNeedsDownload = false
    @Published private(set) var refinementFailed = false
    @Published private(set) var displayRevision = 0
    var rendered: (() -> Void)?
    @Published private(set) var listening = false
    @Published private(set) var paused = false
    @Published private(set) var active = false
    @Published private(set) var ending = false
    @Published var notice = ""
    @Published var serviceError: CaptionServiceError?
    private(set) var started = Date()
    private var recognitionKey: String?
    private var finalizedKeys: Set<String> = []
    private var firstWordAt: TimeInterval?
    private let recognizer: any CaptionRecognizer
    private let resetApple: @Sendable (CaptionLanguage) async -> Void
    private let prepare: CaptionPrepare
    private var preparations: [CaptionLanguage:Task<Void,Error>] = [:]
    private struct AppleOperation {
        let deadline: TimeInterval
        let continuation: CheckedContinuation<[String],Error>
        let task: Task<Void,Never>
        let timer: Task<Void,Never>?
    }
    private var appleOperations: [UUID:AppleOperation] = [:]
    private var endDeadline: TimeInterval?
    private var endTimer: Task<Void,Never>?
    private var endCompletion: (() -> Void)?
    private let temporaryTranslate: CaptionTranslate
    private let translate: CaptionTranslate
    private let refine: CaptionMeteredRefine
    private let refinementAvailable: () -> Bool
    private var names = CaptionNames()
    private var queue: [UUID] = []
    private var worker: Task<Void,Never>?
    private var refinementQueue: [UUID] = []
    private var refinementWorker: Task<Void,Never>?
    private struct RefinementBatch { let token: UUID; let ids: [UUID] }
    private var refinementBatch: RefinementBatch?
    private var refinementDeadlineTask: Task<Void,Never>?
    private var refinementDeadlineTicket = UUID()
    private var context: [String] = []
    private var captureTask: Task<Void,Never>?
    private var timer: Task<Void,Never>?
    private var generation = UUID()
    private var captureGeneration = UUID()
    private let clock: () -> TimeInterval
    private let automaticallyTicks: Bool
    private var provisionalGate = CaptionProvisionalGate()
    private var temporaryTask: Task<Void,Never>?
    private var temporarySlot = UUID()
    private var textRevision = UUID()
    private var utterance = UUID()
    private var temporaryOwner: UUID?
    private let performance: Performance
    private var temporaryMetric: (owner: UUID,trigger: TimeInterval,first: TimeInterval)?
    private var formalMetrics: [UUID: CaptionEngine] = [:]
    private var firstDisplayed: Set<UUID> = []
    init(recognizer: any CaptionRecognizer,translate: @escaping CaptionTranslate,refine: CaptionRefine? = nil,temporaryTranslate: CaptionTranslate? = nil,namedRefine: CaptionNamedRefine? = nil,meteredRefine: CaptionMeteredRefine? = nil,refinementAvailable: @escaping () -> Bool = { true },prepare: @escaping CaptionPrepare = { _ in },resetApple: @escaping @Sendable (CaptionLanguage) async -> Void = { _ in },clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },automaticallyTicks: Bool = true,performance: Performance = .shared) {
        self.resetApple = resetApple;self.temporaryTranslate = temporaryTranslate ?? translate;self.prepare = prepare;self.recognizer = recognizer;self.translate = translate
        let legacy = refine ?? { texts,_,language in try await translate(texts,.deepSeek,language) }
        let named = namedRefine ?? { texts,refs,_,language in try await legacy(texts,refs,language) }
        self.refine = meteredRefine ?? { texts,refs,names,language,_ in try await named(texts,refs,names,language) }
        self.refinementAvailable = refinementAvailable;self.clock = clock;self.automaticallyTicks = automaticallyTicks;self.performance = performance
    }
    var originalDisplay: String { (lines.suffix(2).map(\.text)+[interim]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n") }
    var translatedDisplay: String { lines.suffix(2).map(\.displayText).joined(separator: "\n") }
    var refinementStatus: String { lines.last?.translationState.rawValue ?? "" }
    var translationSpans: [(range: NSRange,mutable: Bool)] {
        var offset = 0
        return lines.suffix(2).map { line in
            let length = line.displayText.utf16.count
            defer { offset += length+1 }
            return (NSRange(location: offset,length: length),line.translationState != .settled)
        }
    }
    func start() {
        guard !active else { return }
        if ending { finishEnding() }
        preparations = [:]; primeApple(language)
        active = true; paused = false; started = Date(); lines = []; queue = []; notice = ""; serviceError = nil
        temporaryNeedsDownload = false; refinementFailed = false; context = []; names = CaptionNames()
        formalMetrics = [:]; firstDisplayed = []
        restart()
        guard automaticallyTicks else { return }
        timer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                tick()
            }
        }
    }
    func changeSource(_ value: CaptionSource) { guard source != value else { return }; source = value; context = []; names = CaptionNames(); if active && !paused { restart() } }
    func changeLanguage(_ value: CaptionLanguage) { guard language != value else { return }; language = value; context = []; names = CaptionNames(); if active { primeApple(value) }; temporaryNeedsDownload = false; if active && !paused { restart() } }
    func togglePause() {
        guard active else { return }
        paused.toggle()
        if paused { haltCapture() } else { restart() }
    }
    private func haltCapture() {
        captureGeneration = UUID(); listening = false
        let previous = captureTask; previous?.cancel(); recognitionKey = nil; finalizedKeys = []; firstWordAt = nil; interim = ""
        resetTemporary()
        captureTask = Task {
            // Stop promptly, then let an older asynchronous start finish its cleanup before reuse.
            await recognizer.stop(); await previous?.value; await recognizer.stop()
        }
    }
    private func restart() {
        haltCapture(); notice = "正在准备设备端识别…"; serviceError = nil
        let ticket = captureGeneration, source = self.source, language = self.language
        let previous = captureTask
        captureTask = Task { [self] in
            await previous?.value
            guard !Task.isCancelled,ticket == captureGeneration,active,!paused else { return }
            do {
                try await recognizer.start(source: source,language: language,update: { [weak self] update in
                    guard let self,ticket == self.captureGeneration,self.active,!self.paused else { return }
                    self.receive(update)
                },failure: { [weak self] error in
                    guard let self,ticket == self.captureGeneration else { return }
                    self.haltCapture(); self.notice = error.localizedDescription; self.serviceError = error as? CaptionServiceError
                })
                guard !Task.isCancelled,ticket == captureGeneration else { return }
                listening = true; notice = ""
            } catch { if ticket == captureGeneration && !Task.isCancelled { notice = error.localizedDescription; serviceError = error as? CaptionServiceError; listening = false } }
        }
    }
    func receive(_ update: CaptionUpdate,now: TimeInterval? = nil) {
        guard active,!paused else { return }
        let now = now ?? clock()
        guard !finalizedKeys.contains(update.key) else { return }
        if recognitionKey != update.key {
            resetTemporary(); recognitionKey = update.key; firstWordAt = nil; interim = ""
        }
        if firstWordAt == nil,!CaptionWords.ranges(update.text).isEmpty { firstWordAt = now }
        if update.final {
            clearCurrentTemporary(); finalizedKeys.insert(update.key); interim = ""
            if !update.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // The recognizer owns the boundary. Keep its entire final text byte for byte.
                let duration = update.audioDuration.isFinite && update.audioDuration > 0 ? update.audioDuration : max(0.001,now-(firstWordAt ?? now))
                enqueue(update.text,firstWordAt: firstWordAt ?? now,finalizedAt: now,audioDuration: duration)
            }
            firstWordAt = nil; utterance = UUID()
        } else {
            if interim != update.text { textRevision = UUID() }
            interim = update.text
            provisionalGate.observe(interim,now: firstWordAt ?? now); attemptTemporary(now: now)
        }
    }
    func tick(now: TimeInterval? = nil) {
        guard active || ending else { return }; let now = now ?? clock()
        if ending,let due = endDeadline,now >= due { finishEnding(); return }
        expireAppleOperations(now: now)
        if ending { return }
        expireRefinements(now: now)
        guard !paused else { return }
        provisionalGate.observe(interim,now: firstWordAt ?? now); attemptTemporary(now: now)
    }
    private func resetTemporary() {
        clearCurrentTemporary(); utterance = UUID()
    }
    private func clearCurrentTemporary() {
        textRevision = UUID(); provisionalGate = CaptionProvisionalGate()
        temporaryTask?.cancel(); temporaryTask = nil; temporarySlot = UUID()
        temporaryTranslation = ""; temporaryOwner = nil; temporaryMetric = nil; displayRevision &+= 1
    }
    private func attemptTemporary(now: TimeInterval) {
        guard active,!paused,!interim.isEmpty,temporaryTask == nil,provisionalGate.eligible(interim,now: now) else { return }
        let text = interim, revision = textRevision, owner = utterance, language = self.language, slot = UUID(), capture = captureGeneration, first = firstWordAt ?? now
        temporarySlot = slot; provisionalGate.attempted(text,now: now)
        temporaryTask = Task {
            do {
                let values = try await temporaryTranslate([text],.apple,language)
                try Task.checkCancellation()
                guard active,!paused,revision == textRevision,owner == utterance,let value = values.first,!value.isEmpty else { throw CancellationError() }
                temporaryTranslation = value; temporaryOwner = owner; temporaryNeedsDownload = false
                temporaryMetric = (owner,now,first); displayRevision &+= 1
            } catch is CancellationError {} catch {
                if active,!paused,!Task.isCancelled,revision == textRevision,owner == utterance,capture == captureGeneration,!temporaryNeedsDownload { temporaryNeedsDownload = true }
            }
            if temporarySlot == slot { temporaryTask = nil; if active && !paused { attemptTemporary(now: clock()) } }
        }
    }
    private func enqueue(_ text: String,firstWordAt: TimeInterval,finalizedAt: TimeInterval,audioDuration: TimeInterval) {
        guard active else { return }
        names.observe(text)
        let blocked = engine == .deepSeek && !refinementAvailable()
        if blocked { notice = AIProxyFailure.captionQuota.localizedDescription }
        else if notice == AIProxyFailure.captionQuota.localizedDescription { notice = "" }
        var line = CaptionLine(text: text,source: source,engine: blocked ? .apple : engine,language: language)
        line.audioDuration = audioDuration
        line.firstWordAt = firstWordAt; line.finalizedAt = finalizedAt; line.utteranceID = utterance
        line.context = Array(context.suffix(2)); context.append(text); context = Array(context.suffix(2))
        lines.append(line); queue.append(line.id); pump()
        displayRevision &+= 1
        if line.engine == .deepSeek { refinementQueue.append(line.id); pumpRefinement() }
    }
    private func pump() {
        guard worker == nil,(active || ending),!queue.isEmpty else { return }
        let ticket = generation
        worker = Task {
            while !queue.isEmpty && (active || ending) && !Task.isCancelled && ticket == generation {
                guard let first = lines.first(where: { $0.id == queue[0] }) else { queue.removeFirst(); continue }
                let id = queue.removeFirst()
                do {
                    var result: [String]?,lastError: Error = AppFailure("苹果翻译失败"),prepared = false
                    for attempt in 0..<CaptionApplePolicy.attempts {
                        do {
                            if !prepared { try await readyApple(first.language); prepared = true }
                            let values = try await boundedApple(timeout: CaptionApplePolicy.requestTimeout) { [translate] in try await translate([first.text],.apple,first.language) }
                            guard values.count == 1,!values[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppFailure("字幕译文为空或数量不匹配") }
                            result = values; break
                        } catch {
                            lastError = error
                            if !prepared { throw error }
                            if Task.isCancelled || ticket != generation { throw CancellationError() }
                            if attempt+1 < CaptionApplePolicy.attempts { preparations[first.language] = nil; await resetApple(first.language); prepared = false }
                        }
                    }
                    guard let values = result else { throw lastError }
                    if ending,let due = endDeadline,clock() >= due { finishEnding(); return }
                    try Task.checkCancellation(); guard ticket == generation else { return }
                    guard values.count == 1,!values[0].isEmpty else { throw AppFailure("字幕译文为空或数量不匹配") }
                    if let i = lines.firstIndex(where: { $0.id == id }) {
                        lines[i].appleFinished = true
                        if lines[i].quality != .deepSeek { lines[i].translation = values[0]; lines[i].quality = .apple; lines[i].error = nil; formalMetrics[id] = .apple; displayRevision &+= 1 }
                    }
                } catch {
                    guard ticket == generation,!Task.isCancelled else { return }
                    preparations[first.language] = nil
                    if listening { serviceError = error as? CaptionServiceError; notice = "" }
                    if !temporaryNeedsDownload { temporaryNeedsDownload = true }
                    if let i = lines.firstIndex(where: { $0.id == id }) { lines[i].appleFinished = true; finishError(i) }
                }
            }
            if ticket == generation { worker = nil; if ending { checkEnding() } }
        }
    }
    private func primeApple(_ language: CaptionLanguage) {
        guard preparations[language] == nil else { return }
        preparations[language] = Task {
            var last: Error = AppFailure("苹果翻译会话未就绪")
            for _ in 0..<CaptionApplePolicy.attempts {
                do { _ = try await boundedApple(timeout: CaptionApplePolicy.preparationTimeout) { [prepare] in try await prepare(language); return [] }; return }
                catch { if Task.isCancelled { throw CancellationError() }; last = error; await resetApple(language) }
            }
            throw last
        }
    }
    private func readyApple(_ language: CaptionLanguage) async throws {
        primeApple(language); try await preparations[language]!.value
    }
    private func boundedApple(timeout: TimeInterval,operation: @escaping @Sendable () async throws -> [String]) async throws -> [String] {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            let token = UUID(),deadline = clock()+timeout
            let task = Task {
                do { finishAppleOperation(token,result: .success(try await operation())) }
                catch { finishAppleOperation(token,result: .failure(error)) }
            }
            let timer: Task<Void,Never>? = automaticallyTicks ? Task {
                do { try await Task.sleep(nanoseconds: UInt64(timeout*1_000_000_000)) } catch { return }
                expireAppleOperations(now: clock())
            } : nil
            appleOperations[token] = AppleOperation(deadline: deadline,continuation: continuation,task: task,timer: timer)
        }
    }
    private func finishAppleOperation(_ token: UUID,result: Result<[String],Error>) {
        if ending,let due = endDeadline,clock() >= due { finishEnding(); return }
        guard let operation = appleOperations.removeValue(forKey: token) else { return }
        operation.timer?.cancel()
        operation.continuation.resume(with: clock() >= operation.deadline ? .failure(AppFailure("苹果翻译超时")) : result)
    }
    private func expireAppleOperations(now: TimeInterval) {
        for (token,operation) in appleOperations where now >= operation.deadline {
            appleOperations[token] = nil; operation.task.cancel(); operation.timer?.cancel(); operation.continuation.resume(throwing: AppFailure("苹果翻译超时"))
        }
    }
    private func pumpRefinement() {
        guard active else { return }
        expireRefinements(now: clock(),dispatchNext: false)
        guard refinementWorker == nil,!refinementQueue.isEmpty else { return }
        if !refinementAvailable() {
            for id in refinementQueue { if let i = lines.firstIndex(where: { $0.id == id }) { freezeRefinement(i,failed: false) } }
            refinementQueue = [];return
        }
        guard let first = lines.first(where: { $0.id == refinementQueue[0] }) else { refinementQueue.removeFirst(); pumpRefinement(); return }
        var count = 1, size = first.text.count
        if refinementQueue.count > 3 {
            for id in refinementQueue.dropFirst() {
                guard let next = lines.first(where: { $0.id == id }),next.language == first.language,next.source == first.source,size+next.text.count < 6000 else { break }
                size += next.text.count; count += 1
            }
            if count <= 3 { count = 1 }
        }
        let ids = Array(refinementQueue.prefix(count)); refinementQueue.removeFirst(count)
        let token = UUID(),ticket = generation
        refinementBatch = RefinementBatch(token: token,ids: ids)
        refinementWorker = Task {
            guard active,ticket == generation,refinementBatch?.token == token,!Task.isCancelled else { return }
            expireRefinements(now: clock(),dispatchNext: false)
            guard refinementBatch?.token == token else { pumpRefinement(); return }
            let targets = ids.compactMap { id in lines.first(where: { $0.id == id && !$0.refinementFinished }) }
            guard !targets.isEmpty else { completeRefinement(token); return }
            let dispatchedAt = clock()
            for id in targets.map(\.id) { if let i = lines.firstIndex(where: { $0.id == id }) { lines[i].refinementRequestedAt = dispatchedAt } }
            scheduleRefinementDeadline()
            do {
                let segments = targets.map { AICaptionSegment(id: $0.id.uuidString,seconds: $0.audioDuration) }
                let values = try await refine(targets.map(\.text),targets.map(\.context),names.values,first.language,segments)
                guard active,ticket == generation,refinementBatch?.token == token,!Task.isCancelled else { return }
                expireRefinements(now: clock(),dispatchNext: false)
                guard refinementBatch?.token == token else { pumpRefinement(); return }
                guard values.count == targets.count,values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw AppFailure("精修译文为空或数量不匹配") }
                for (target,value) in zip(targets,values) {
                    if let i = lines.firstIndex(where: { $0.id == target.id }),!lines[i].refinementFinished {
                        lines[i].translation = value; lines[i].quality = .deepSeek; lines[i].refinementFinished = true; lines[i].error = nil; formalMetrics[target.id] = .deepSeek; displayRevision &+= 1
                    }
                }
            } catch {
                guard active,ticket == generation,refinementBatch?.token == token,!Task.isCancelled else { return }
                #if APP_STORE
                if error is AIConsentRequired { notice = error.localizedDescription }
                #endif
                let quota = error as? AIProxyFailure
                if let quota { notice = quota.localizedDescription }
                for target in targets { if let i = lines.firstIndex(where: { $0.id == target.id }),!lines[i].refinementFinished { freezeRefinement(i,failed: quota == nil) } }
            }
            completeRefinement(token)
        }
    }
    private func freezeRefinement(_ index: Int,failed: Bool) {
        lines[index].refinementFinished = true
        if failed && !refinementFailed { refinementFailed = true }
        finishError(index); displayRevision &+= 1
    }
    private func expireRefinements(now: TimeInterval,dispatchNext: Bool = true) {
        for i in lines.indices where lines[i].engine == .deepSeek && !lines[i].refinementFinished {
            if CaptionRefinementPolicy.expired(finalizedAt: lines[i].finalizedAt,requestedAt: lines[i].refinementRequestedAt,now: now) { freezeRefinement(i,failed: true) }
        }
        refinementQueue.removeAll { id in !lines.contains(where: { $0.id == id && !$0.refinementFinished }) }
        if let batch = refinementBatch,batch.ids.allSatisfy({ id in !lines.contains(where: { $0.id == id && !$0.refinementFinished }) }) {
            refinementWorker?.cancel(); refinementWorker = nil; refinementBatch = nil
        }
        if dispatchNext { pumpRefinement() }
        scheduleRefinementDeadline()
    }
    private func scheduleRefinementDeadline() {
        refinementDeadlineTask?.cancel(); refinementDeadlineTask = nil; refinementDeadlineTicket = UUID()
        guard active,automaticallyTicks,let due = lines.filter({ $0.engine == .deepSeek && !$0.refinementFinished }).map({ CaptionRefinementPolicy.deadline(finalizedAt: $0.finalizedAt,requestedAt: $0.refinementRequestedAt) }).min() else { return }
        let ticket = refinementDeadlineTicket,delay = max(0,due-clock())
        refinementDeadlineTask = Task {
            do { try await Task.sleep(nanoseconds: UInt64((delay*1_000_000_000).rounded(.up))) } catch { return }
            guard active,ticket == refinementDeadlineTicket,!Task.isCancelled else { return }
            expireRefinements(now: clock())
        }
    }
    private func completeRefinement(_ token: UUID) {
        guard refinementBatch?.token == token else { return }
        refinementBatch = nil; refinementWorker = nil; pumpRefinement()
    }
    private func finishError(_ index: Int) {
        if lines[index].translation == nil && lines[index].appleFinished && (lines[index].engine == .apple || lines[index].refinementFinished) { lines[index].error = "翻译失败" }
    }
    func didRender(revision: Int,formalRange: NSRange?,temporaryVisible: Bool) {
        guard (active || ending),revision == displayRevision else { return }
        rendered?(); let now = clock()
        if temporaryVisible,!temporaryTranslation.isEmpty,let metric = temporaryMetric,metric.owner == temporaryOwner {
            performance.record(.captionTemporaryDisplay,milliseconds: (now-metric.trigger)*1000)
            recordFirst(metric.owner,started: metric.first,now: now); temporaryMetric = nil
        }
        guard let formalRange else { return }
        var offset = 0
        for line in lines.suffix(2) {
            let text = line.displayText
            let range = NSRange(location: offset,length: (text as NSString).length); offset += range.length+1
            guard NSIntersectionRange(range,formalRange).length > 0,let engine = formalMetrics[line.id],line.quality == engine else { continue }
            performance.record(engine == .apple ? .captionAppleDisplay : .captionDeepSeekDisplay,milliseconds: (now-line.finalizedAt)*1000)
            recordFirst(line.utteranceID,started: line.firstWordAt,now: now); formalMetrics[line.id] = nil
        }
    }
    private func recordFirst(_ id: UUID,started: TimeInterval,now: TimeInterval) {
        if firstDisplayed.insert(id).inserted { performance.record(.captionFirstTranslation,milliseconds: (now-started)*1000) }
    }
    func end(completion: (() -> Void)? = nil) {
        guard active else { if !ending { completion?() }; return }
        active = false; ending = true; endCompletion = completion; endDeadline = clock()+CaptionApplePolicy.endGrace
        refinementWorker?.cancel(); refinementWorker = nil; refinementQueue = []; refinementBatch = nil
        refinementDeadlineTicket = UUID(); refinementDeadlineTask?.cancel(); refinementDeadlineTask = nil
        for i in lines.indices where lines[i].engine == .deepSeek { lines[i].refinementFinished = true }
        displayRevision &+= 1; haltCapture(); paused = false; pump()
        if automaticallyTicks { endTimer = Task { try? await Task.sleep(nanoseconds: UInt64(CaptionApplePolicy.endGrace*1_000_000_000)); guard !Task.isCancelled,ending else { return }; finishEnding() } }
        checkEnding()
    }
    private func checkEnding() {
        if ending,lines.allSatisfy({ $0.appleFinished || $0.quality == .deepSeek }) { finishEnding() }
    }
    private func finishEnding() {
        guard ending else { return }; ending = false; endDeadline = nil; endTimer?.cancel(); endTimer = nil
        generation = UUID(); worker?.cancel(); worker = nil; queue = []; timer?.cancel(); timer = nil
        preparations.values.forEach { $0.cancel() }; preparations = [:]
        let pending = appleOperations; appleOperations = [:]
        for operation in pending.values { operation.task.cancel(); operation.timer?.cancel(); operation.continuation.resume(throwing: CancellationError()) }
        for i in lines.indices { lines[i].stopped = true }
        displayRevision &+= 1; let completion = endCompletion; endCompletion = nil; completion?()
    }
    func downloadSpeech() {
        Task { do { try await recognizer.download(language: language); if active && !paused { restart() } } catch { notice = error.localizedDescription } }
    }
    func translationPrepared() { preparations = [:]; if active { primeApple(language) }; serviceError = nil; temporaryNeedsDownload = false; notice = "语言包已安装，之后的句子将使用设备端翻译" }
    func export() -> String {
        let formatter = ISO8601DateFormatter()
        let sources = Array(Set(lines.map { $0.source.rawValue })).sorted().joined(separator: " / ")
        return "# 同传记录\n\n日期时间：\(formatter.string(from: started))\n音源：\(sources.isEmpty ? source.rawValue : sources)\n\n"+lines.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines)+"\n"+$0.displayText }.joined(separator: "\n\n")+"\n"
    }
}
