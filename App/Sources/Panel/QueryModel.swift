import SwiftUI

@MainActor final class QueryModel: ObservableObject {
    @Published private(set) var externalTextRevision = 0
    @Published private(set) var isComposing = false
    private var acceptingUserText = false
    private(set) var queryRevision = 0
    @Published var text = "" { didSet { if !acceptingUserText { externalTextRevision &+= 1 } } }
    @Published var result = DictionaryResult.empty
    @Published var candidates: [String] = []
    @Published var wordnetParts: [EnglishDictionaryFormatter.Part] = []
    @Published var spellingSuggestions: [String] = []
    @Published var chineseCandidates: [DictionaryEntry] = []
    @Published var cedictEntries: [CEDICTEntry] = []
    @Published var cedictWords: Set<String> = []
    #if !APP_STORE
    @Published var dictionaryStates: [SystemDictionaryKind:SystemDictionaryReadiness] = [:]
    let showDictionaryRecommendation: Bool
    #endif
    private var cedictReady = false
    private var cedictTask: Task<Void,Never>?
    private var reverseReady = false
    @Published var selectedCandidate = -1
    @Published var status = "输入英文单词或短语"
    @Published var pinned = false
    @Published var focusRequest = 0
    @Published var translation = ""
    @Published var isLoading = false
    @Published var canRetry = false
    @Published var needsKey = false
    @Published var showFundingNotice = false
    @Published var sourceLabel = ""
    @Published var ocrOriginal: String? { didSet { if !acceptingUserText { externalTextRevision &+= 1 } } }
    // OCR has its own editable source box. Keep routed text for lookup/history/speech.
    var searchFieldText: String { ocrOriginal == nil ? text : "" }
    @Published var savedSnapshot: String?
    @Published var favoriteWords: Set<String> = []
    @Published var localRevision = 0
    @Published var cacheRevision = 0
    @Published private(set) var detail: WordDetailModel?
    private struct Snapshot {
        let text: String, result: DictionaryResult, candidates: [String], selected: Int
        let status: String, translation: String, source: String, ocr: String?, saved: String?
        let ready: Bool, retry: Bool, needsKey: Bool, automatic: Bool, submitted: Bool
        let started: UInt64
        let detail: WordDetailModel?
        let chineseCandidates: [DictionaryEntry]
        let reverseReady: Bool
        let wordnetParts: [EnglishDictionaryFormatter.Part],spellingSuggestions: [String]
        let dictionaryRevision: Int,readinessRevision: Int
        let cedictEntries: [CEDICTEntry],cedictWords: Set<String>,cedictReady: Bool
    }
    private var detailStack: [Snapshot] = []
    private var navigationTicket = UUID()
    private var openingDetail = false
    #if !APP_STORE
    private let englishDictionary: OxfordDictionary
    private let thesaurus: OxfordDictionary
    private let dictionaryStatus: SystemDictionaryStatus
    #endif
    private var dictionaryRevision = -1
    private var readinessRevision = -1
    private var presented = false
    #if !APP_STORE
    private let availability: DictionaryAvailability?
    #endif
    private let spelling: @MainActor (String) -> [String]
    private let wordnet: WordNetDictionary
    private let cedict: CEDICTDictionary
    private var dictionaryRefreshTask: Task<Void,Never>?
    private var pendingLocalMetric: (UUID, UInt64)?
    private var pendingCacheMetric: (UUID, UInt64)?
    var askAI: ((String) -> Void)?
    var libraryChanged: (() -> Void)?
    private let userStore: UserStore?
    private let keyProvider: @Sendable () throws -> String
    private var historyTask: Task<Void, Never>?
    private var historyStarted = Performance.now()
    private var historySubmitted = false
    #if !APP_STORE
    @Published var missingDictionaries: [SystemDictionaryKind] = []
    var openDictionarySettings: (() -> Void)?
    #endif
    var openSettings: (() -> Void)?
    private let deepSeek: DeepSeekEngine
    private let cache: TranslationCache?
    private var translationTask: Task<Void, Never>?
    private var autoRequest = false
    private var pendingSubmit = false
    private var localReady = false
    private var wasHidden = false
    var rendered: (() -> Void)?
    #if DEBUG
    var expandedDiagnosticSections: Set<String> = []
    var layoutMeasured: (([String:CGRect]) -> Void)?
    #endif
    let dictionary: LocalDictionary
    #if !APP_STORE
    let oxfordEngine: OxfordDictionary
    #endif
    let speech = SpeechEngine()
    private var queryTask: Task<Void, Never>?
    private var oxfordTask: Task<Void, Never>?
    private var generation = UUID()
    private var hasQueried = false
    #if !APP_STORE
    init(dictionary: LocalDictionary, oxford: OxfordDictionary = OxfordDictionary(), deepSeek: DeepSeekEngine = DeepSeekEngine(), cache: TranslationCache? = nil, userStore: UserStore? = nil, english: OxfordDictionary = OxfordDictionary(identifier: OxfordDictionary.englishIdentifier), thesaurus: OxfordDictionary = OxfordDictionary(identifier: OxfordDictionary.thesaurusIdentifier), dictionaryStatus: SystemDictionaryStatus = .shared, availability: DictionaryAvailability? = nil, wordnet: WordNetDictionary = .unavailable, cedict: CEDICTDictionary = .unavailable, showDictionaryRecommendation: Bool = true, spelling: @escaping @MainActor (String) -> [String] = EnglishSpelling.suggestions, keyProvider: @escaping @Sendable () throws -> String = { try KeyStore.read() ?? "" }) {
        self.dictionary = dictionary; self.oxfordEngine = oxford; self.deepSeek = deepSeek; self.cache = cache; self.userStore = userStore; self.keyProvider = keyProvider
        self.englishDictionary = english; self.thesaurus = thesaurus
        self.dictionaryStatus = dictionaryStatus; self.availability = availability; self.wordnet = wordnet; self.cedict = cedict; self.showDictionaryRecommendation = showDictionaryRecommendation; self.spelling = spelling
    }
    #else
    init(dictionary: LocalDictionary, deepSeek: DeepSeekEngine = DeepSeekEngine(), cache: TranslationCache? = nil, userStore: UserStore? = nil, wordnet: WordNetDictionary = .unavailable, cedict: CEDICTDictionary = .unavailable, spelling: @escaping @MainActor (String) -> [String] = EnglishSpelling.suggestions, keyProvider: @escaping @Sendable () throws -> String = { try KeyStore.read() ?? "" }) {
        self.dictionary = dictionary
        self.deepSeek = deepSeek
        self.cache = cache
        self.userStore = userStore
        self.wordnet = wordnet
        self.cedict = cedict
        self.spelling = spelling
        self.keyProvider = keyProvider
    }
    #endif
    func beginComposition() {
        guard !isComposing else { return }; isComposing = true
        generation = UUID(); queryTask?.cancel(); oxfordTask?.cancel(); cedictTask?.cancel(); historyTask?.cancel()
        candidates = []; chineseCandidates = []; selectedCandidate = -1; localReady = false
    }
    func acceptUserText(_ value: String) {
        guard isComposing || value != text || ocrOriginal != nil else { return }
        isComposing = false; acceptingUserText = true
        ocrOriginal = nil; text = value
        acceptingUserText = false; changed()
    }
    func finishExternalInput() { isComposing = false }
    func receive(_ value: String) { wasHidden = false; ocrOriginal = nil; text = value; changed(automatic: true) }
    func receiveOCR(_ value: String) {
        receive(value); ocrOriginal = value
        if TextRouter.normalize(value).isEmpty { status = "未识别到文字" }
    }
    func editOCR(_ value: String) { ocrOriginal = value; text = value; changed() }
    func retranslateOCR() { guard let ocrOriginal else { return }; text = ocrOriginal; changed(automatic: true) }
    #if !APP_STORE
    var allDictionariesAvailable: Bool { dictionaryStates.count == 3 && dictionaryStates.values.allSatisfy { $0 == .available } }
    #endif
    func shown() {
        deepSeek.prewarm()
        if wasHidden && (!localReady || TextRouter.route(text) == .oxford) { changed() }
        wasHidden = false; presented = true
        #if !APP_STORE
        refreshDictionaryAvailability(refreshPreferences: true)
        #endif
    }
    #if !APP_STORE
    func dictionaryAvailabilityChanged() {
        guard presented else { return }
        refreshDictionaryAvailability(refreshPreferences: false)
    }
    private func currentMissing() async -> [SystemDictionaryKind] {
        if let availability,!availability.states.isEmpty {
            return SystemDictionaryKind.allCases.filter { availability.states[$0] != .available }
        }
        return await SystemDictionaryKind.allCases.asyncMissing(bilingual: oxfordEngine,english: englishDictionary,thesaurus: thesaurus)
    }
    private func refreshDictionaryAvailability(refreshPreferences: Bool) {
        dictionaryRefreshTask?.cancel()
        dictionaryRefreshTask = Task {
            if let availability {
                if refreshPreferences { await availability.refresh() }
            } else if refreshPreferences {
                _ = await Task.detached(priority: .utility) { [dictionaryStatus] in dictionaryStatus.refresh() }.value
            }
            guard !Task.isCancelled,!wasHidden else { return }
            let missing = await currentMissing()
            guard !Task.isCancelled,!wasHidden else { return }
            let revision = dictionaryStatus.revision,readyRevision = availability?.revision ?? -1
            dictionaryStates = availability?.states ?? [:]
            if revision != dictionaryRevision || readyRevision != readinessRevision || missing != missingDictionaries {
                dictionaryRevision = revision; readinessRevision = readyRevision; missingDictionaries = missing
                if let detail { detail.dictionaryStates = dictionaryStates; detail.refreshDictionaries() }
            }
        }
    }
    #endif
    func changed(automatic: Bool = false) {
        queryRevision &+= 1
        clearDetails()
        historyTask?.cancel(); historyStarted = Performance.now(); historySubmitted = false; savedSnapshot = nil
        pendingLocalMetric = nil; pendingCacheMetric = nil
        translationTask?.cancel(); isLoading = false; canRetry = false; needsKey = false; sourceLabel = ""
        autoRequest = automatic; pendingSubmit = false; localReady = false
        queryTask?.cancel(); oxfordTask?.cancel(); cedictTask?.cancel()
        generation = UUID(); let ticket = generation
        let start = Performance.now(), term = TextRouter.normalize(text)
        #if !APP_STORE
        Task {
            let missing = await currentMissing()
            guard ticket == generation,!Task.isCancelled else { return }; missingDictionaries = missing; dictionaryStates = availability?.states ?? [:]
        }
        #endif
        result = .empty; translation = ""; candidates = []; wordnetParts = []; spellingSuggestions = []; selectedCandidate = -1
        chineseCandidates = []; reverseReady = false; cedictEntries = []; cedictWords = []; cedictReady = false
        let route = TextRouter.route(term)
        historyTask = Task {
            do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
            guard !Task.isCancelled, ticket == generation else { return }
            await saveHistory()
        }
        switch route {
        case .empty: status = "输入英文单词或短语"
        case .translation: localReady = true; status = "按回车翻译"; if automatic { translate() }
        case .oxford:
            loadCEDICT(term,ticket: ticket)
            status = ""
            queryTask = Task {
                let values = (try? await dictionary.reverseLookup(term)) ?? []
                guard !Task.isCancelled,ticket == generation else { return }
                chineseCandidates = values; reverseReady = true; finishChineseQuery()
                await saveHistory()
            }
        case .local:
            status = ""
            queryTask = Task {
                do {
                    let value = try await dictionary.lookup(term)
                    let words = try await dictionary.candidates(term)
                    guard !Task.isCancelled, ticket == generation else { return }
                    // Candidates help while typing; text that arrived from a selection or a screenshot is already final.
                    result = value; candidates = autoRequest ? [] : words; if !value.isEmpty { savedSnapshot = nil }
                    if value.isEmpty,WordMissPolicy.isSingle(term) {
                        let roots = (try? await dictionary.wordForms([term]))?[term.lowercased()] ?? []
                        let parts = await wordnet.definitions(term,lemmas: roots)
                        guard !Task.isCancelled,ticket == generation else { return }
                        wordnetParts = parts
                        if parts.isEmpty {
                            let guesses = spelling(term)
                            let collected = (try? await dictionary.collectedWords(Set(guesses.map { $0.lowercased() }))) ?? []
                            guard !Task.isCancelled,ticket == generation else { return }
                            spellingSuggestions = WordMissPolicy.filtered(guesses,collected: collected,term: term)
                        }
                    }
                    status = value.isEmpty && wordnetParts.isEmpty ? (term.split(separator: " ").count > 1 ? "未收录，按回车获取 AI 释义" : "未收录") : ""
                    localReady = true
                    pendingLocalMetric = (ticket, start); localRevision += 1
                    refreshFavorites(); await saveHistory()
                    guard !Task.isCancelled,ticket == generation else { return }
                    if pendingSubmit { pendingSubmit = false; submit() }
                    else if autoRequest && !WordMissPolicy.isSingle(term) && TextRouter.canTranslateMiss(term,result: result,oxford: nil) { translate() }
                } catch { if ticket == generation { status = "本地词库查询失败" } }
            }
        }
    }
    private func loadCEDICT(_ term: String,ticket: UUID) {
        cedictTask?.cancel()
        cedictTask = Task {
            let entries = await cedict.lookup(term)
            let words = (try? await dictionary.collectedWords(CEDICTPresentation.englishWords(entries))) ?? []
            guard !Task.isCancelled,ticket == generation else { return }
            cedictEntries = entries; cedictWords = words; cedictReady = true; finishChineseQuery()
            await saveHistory()
        }
    }
    private func finishChineseQuery() {
        let hasResult = !chineseCandidates.isEmpty || !cedictEntries.isEmpty
        localReady = hasResult || (reverseReady && cedictReady)
        status = hasResult ? "" : localReady ? "未收录" : ""
        if localReady && pendingSubmit { pendingSubmit = false; submit() }
        else if localReady && !hasResult && autoRequest { translate() }
    }
    func submit() {
        guard detail == nil,!openingDetail else { return }
        historySubmitted = true
        Task { await saveHistory() }
        guard localReady else { pendingSubmit = true; return }
        if TextRouter.route(text) == .local && (!result.isEmpty || !wordnetParts.isEmpty) { openResolved(TextRouter.normalize(text),value: result); return }
        if TextRouter.route(text) == .oxford && (!chineseCandidates.isEmpty || !cedictEntries.isEmpty) { openResolved(TextRouter.normalize(text),value: .empty); return }
        #if !APP_STORE
        if TextRouter.route(text) == .oxford && !autoRequest { confirmChineseMiss(); return }
        #endif
        if TextRouter.canTranslateMiss(text, result: result, oxford: nil) { translate() }
    }
    #if !APP_STORE
    /// Only an explicit confirmation may resolve a Chinese word absent from
    /// the brief dictionaries. Typing, refresh and Back never query OCD.
    private func confirmChineseMiss() {
        let term = TextRouter.normalize(text),current = generation,entered = Performance.now()
        let previous = snapshot(),ticket = UUID()
        openingDetail = true; navigationTicket = ticket
        oxfordTask = Task {
            let value = await oxfordEngine.lookup(term)
            guard generation == current,navigationTicket == ticket,!Task.isCancelled else { return }
            openingDetail = false
            if let value { openResolved(term,value: .empty,entered: entered,previous: previous,initialBilingual: value) }
            else { translate() }
        }
    }
    #endif
    func translate() {
        translationTask?.cancel()
        let ticket = generation, term = TextRouter.normalize(text)
        guard !term.isEmpty else { return }
        let direction = TranslationPrompt.direction(term),missingSingle = WordMissPolicy.isSingle(term) && result.isEmpty && wordnetParts.isEmpty
        let key = missingSingle ? MissingWordPrompt.key(term) : CacheKey(text: term,direction: direction)
        let messages = missingSingle ? MissingWordPrompt.messages(term) : TranslationPrompt.messages(term,direction: direction)
        sourceLabel = TextRouter.route(term) == .local ? "AI 释义" : "DeepSeek 翻译"
        savedSnapshot = nil; translation = ""; status = "正在翻译…"; isLoading = true; canRetry = false; needsKey = false
        translationTask = Task {
            do {
                let start = Performance.now()
                if let cached = try await cache?.get(key) {
                    guard !Task.isCancelled, ticket == generation else { return }
                    translation = cached; status = "来自缓存"; isLoading = false
                    pendingCacheMetric = (ticket, start); cacheRevision += 1
                    await saveHistory(); return
                }
                let secret = try await KeyStore.keyForAI(using: keyProvider)
                try deepSeek.requireService(key: secret)
                var full = ""
                for try await chunk in deepSeek.stream(messages: messages,key: secret,purpose: missingSingle ? .lookup : .translate) {
                    guard !Task.isCancelled, ticket == generation else { return }
                    full += chunk; translation = full; status = ""
                }
                guard !Task.isCancelled, ticket == generation else { return }
                try await cache?.put(key, value: full)
                isLoading = false; status = ""; await saveHistory()
            } catch {
                guard !Task.isCancelled, ticket == generation else { return }
                isLoading = false; status = error.localizedDescription; canRetry = true
                needsKey = (error as? DeepSeekFailure) == .missingKey
            }
        }
    }
    func hide() {
        dictionaryRefreshTask?.cancel(); cedictTask?.cancel(); presented = false
        if detail != nil,let root = detailStack.first {
            clearDetails(); apply(root)
        } else { clearDetails() }
        wasHidden = true; historyTask?.cancel(); generation = UUID(); queryTask?.cancel(); oxfordTask?.cancel(); translationTask?.cancel()
        if isLoading { status = "已停止，按回车重新翻译" }
        isLoading = false
    }

    func localDidRender(revision: Int) {
        guard revision == localRevision, let (ticket, start) = pendingLocalMetric, ticket == generation else { return }
        pendingLocalMetric = nil; rendered?()
        Performance.shared.record(.localResult, since: start)
        if !hasQueried { hasQueried = true; Performance.shared.record(.firstQuery, since: start) }
    }
    func cacheDidRender(revision: Int) {
        guard revision == cacheRevision, let (ticket, start) = pendingCacheMetric, ticket == generation else { return }
        pendingCacheMetric = nil; rendered?(); Performance.shared.record(.cacheDisplay, since: start)
    }
    func restore(text value: String, snapshot: String) {
        wasHidden = false; ocrOriginal = nil; text = value; changed(); savedSnapshot = snapshot
    }
    private func historyResult() -> String? {
        if !translation.isEmpty && !isLoading && !canRetry { return translation }
        if !result.isEmpty {
            let entries = result.entries + result.lemmas
            return entries.map { "\($0.word) [\($0.phonetic)]\n\($0.displayDefinition)\n标签：\($0.tags)\n词形：\($0.formsDescription)" }.joined(separator: "\n\n") + (result.relations.isEmpty ? "" : "\n" + result.relations.map(\.description).joined(separator: "、"))
        }
        if !chineseCandidates.isEmpty { return chineseCandidates.map { $0.word+"："+$0.displayDefinition }.joined(separator: "\n") }
        if !wordnetParts.isEmpty { return EntryCopyFormatter.wordnet(TextRouter.normalize(text),parts: wordnetParts) }
        if !cedictEntries.isEmpty { return cedictEntries.map { $0.pinyin+"\n"+$0.definitions.joined(separator: "; ") }.joined(separator: "\n") }
        if localReady && TextRouter.route(text) == .local && text.split(separator: " ").count == 1 { return "未收录" }
        return nil
    }
    private func saveHistory() async {
        guard let userStore, let snapshot = historyResult() else { return }
        let value = text, elapsed = Performance.milliseconds(since: historyStarted) / 1000, submitted = historySubmitted
        do {
            if try await userStore.record(text: value, result: snapshot, kind: translation.isEmpty ? "lookup" : "translation", elapsed: elapsed, submitted: submitted, resultIsPlain: translation.isEmpty && (!result.isEmpty || !wordnetParts.isEmpty || savedSnapshot != nil || !chineseCandidates.isEmpty || !cedictEntries.isEmpty)) { libraryChanged?() }
        } catch { status = "历史记录保存失败：\(error.localizedDescription)" }
    }
    func refreshFavorites() {
        guard let userStore else { return }
        Task {
            do { favoriteWords = Set(try await userStore.favorites().map(\.text)) }
            catch { status = "单词本读取失败" }
        }
    }
    func favorite(_ entry: DictionaryEntry) { toggleFavorite(text: entry.word, snapshot: entry.displayDefinition) }
    func favoriteCurrent() { if let snapshot = historyResult() { toggleFavorite(text: TextRouter.normalize(text), snapshot: snapshot) } }
    private func toggleFavorite(text: String, snapshot: String) {
        guard let userStore else { return }
        Task {
            do {
                _ = try await userStore.toggleFavorite(text: text, result: snapshot)
                refreshFavorites(); libraryChanged?()
            } catch { status = error.localizedDescription }
        }
    }
    func moveCandidate(_ delta: Int) {
        guard !candidates.isEmpty else { return }
        selectedCandidate = min(max(selectedCandidate + delta, 0), candidates.count - 1)
    }
    func chooseCandidate() -> Bool {
        guard detail == nil,candidates.indices.contains(selectedCandidate) else { return false }
        openDetail(candidates[selectedCandidate]); return true
    }
    func confirm() { if !chooseCandidate() { submit() } }
    /// Returns true if Esc was consumed by detail navigation. Ordinary Esc is handled by the panel.
    @discardableResult func back() -> Bool {
        guard detail != nil,let previous = detailStack.popLast() else { return false }
        detail?.cancel(); navigationTicket = UUID(); openingDetail = false
        generation = UUID(); apply(previous); detail?.start()
        if detail == nil,TextRouter.route(text) == .oxford {
            let current = generation,term = TextRouter.normalize(text)
            if !cedictReady { loadCEDICT(term,ticket: current) }
            if !reverseReady { queryTask = Task {
                let values = (try? await dictionary.reverseLookup(term)) ?? []
                guard generation == current,!Task.isCancelled else { return }; chineseCandidates = values; reverseReady = true; finishChineseQuery()
            } }
        }
        return true
    }
    func openDetail(_ term: String) {
        guard !openingDetail,TextRouter.route(term) == .local else { return }
        let entered = Performance.now()
        let previous = snapshot()
        openingDetail = true; let ticket = UUID(); navigationTicket = ticket
        Task {
            let value = try? await dictionary.lookup(term)
            guard navigationTicket == ticket else { return }
            openingDetail = false
            guard let value,!value.isEmpty else { detail?.notice = "未收录"; return }
            openResolved(term,value: value,entered: entered,previous: previous)
        }
    }
    private func snapshot() -> Snapshot {
        Snapshot(text: text,result: result,candidates: candidates,selected: selectedCandidate,status: status,translation: translation,source: sourceLabel,ocr: ocrOriginal,saved: savedSnapshot,ready: localReady,retry: canRetry,needsKey: needsKey,automatic: autoRequest,submitted: historySubmitted,started: historyStarted,detail: detail,chineseCandidates: chineseCandidates,reverseReady: reverseReady,wordnetParts: wordnetParts,spellingSuggestions: spellingSuggestions,dictionaryRevision: dictionaryRevision,readinessRevision: readinessRevision,cedictEntries: cedictEntries,cedictWords: cedictWords,cedictReady: cedictReady)
    }
    private func apply(_ state: Snapshot) {
        text = state.text; result = state.result; candidates = state.candidates; selectedCandidate = state.selected
        status = state.status; translation = state.translation; sourceLabel = state.source; ocrOriginal = state.ocr; savedSnapshot = state.saved
        localReady = state.ready; canRetry = state.retry; needsKey = state.needsKey; autoRequest = state.automatic
        historySubmitted = state.submitted; historyStarted = state.started; detail = state.detail; isLoading = false
        chineseCandidates = state.chineseCandidates; reverseReady = state.reverseReady
        // A restored page can predate a refresh performed while its detail was visible.
        dictionaryRevision = state.dictionaryRevision
        wordnetParts = state.wordnetParts; spellingSuggestions = state.spellingSuggestions
        readinessRevision = state.readinessRevision
        cedictEntries = state.cedictEntries; cedictWords = state.cedictWords; cedictReady = state.cedictReady
    }
    private func openResolved(_ term: String,value: DictionaryResult,entered: UInt64 = Performance.now(),previous: Snapshot? = nil,initialBilingual: ConfirmedDictionaryEntry? = nil) {
        #if !APP_STORE
        let chineseHistory = TextRouter.route(term) == .oxford ? (historyResult() ?? initialBilingual?.firstDefinition) : nil
        #else
        let chineseHistory = TextRouter.route(term) == .oxford ? historyResult() : nil
        #endif
        detailStack.append(previous ?? snapshot()); detail?.cancel()
        historyTask?.cancel(); queryTask?.cancel(); oxfordTask?.cancel(); translationTask?.cancel()
        generation = UUID(); pendingLocalMetric = nil; pendingCacheMetric = nil
        text = term; result = value; candidates = []; chineseCandidates = []; selectedCandidate = -1; status = ""; translation = ""; sourceLabel = ""; savedSnapshot = nil; ocrOriginal = nil
        localReady = true; pendingSubmit = false; historySubmitted = true; isLoading = false; canRetry = false; needsKey = false
        #if !APP_STORE
        detail = WordDetailModel(term: term,dictionary: dictionary,bilingual: oxfordEngine,english: englishDictionary,thesaurus: thesaurus,wordnet: wordnet,cedict: cedict,engine: deepSeek,cache: cache,keyProvider: keyProvider)
        detail?.dictionaryStates = dictionaryStates
        #else
        detail = WordDetailModel(term: term, dictionary: dictionary, wordnet: wordnet, cedict: cedict, engine: deepSeek, cache: cache, keyProvider: keyProvider)
        #endif
        detail?.start(entered: entered,initialBilingual: initialBilingual)
        // Capture the confirmed term now: a fast Back must not record the restored input instead.
        if let userStore,let saved = chineseHistory ?? historyResult() {
            let elapsed = Performance.milliseconds(since: historyStarted) / 1000
            Task {
                do { if try await userStore.record(text: term,result: saved,kind: "lookup",elapsed: elapsed,submitted: true) { libraryChanged?() } }
                catch { if text == term { status = "历史记录保存失败：\(error.localizedDescription)" } }
            }
        }
    }
    private func clearDetails() {
        detail?.cancel(); detailStack.forEach { $0.detail?.cancel() }; detail = nil; detailStack.removeAll()
        navigationTicket = UUID(); openingDetail = false
    }
    var copyText: String {
        let term = detail?.term ?? TextRouter.normalize(text)
        if TextRouter.route(term) == .oxford {
            #if !APP_STORE
            return EntryCopyFormatter.chinese(term,words: detail?.chineseWords ?? chineseCandidates,oxford: detail?.oxford,cedict: detail?.cedictEntries ?? cedictEntries)
            #else
            return EntryCopyFormatter.chinese(term, words: detail?.chineseWords ?? chineseCandidates, oxford: nil, cedict: detail?.cedictEntries ?? cedictEntries)
            #endif
        }
        if TextRouter.route(term) == .translation { return [ocrOriginal ?? term,translation].filter { !$0.isEmpty }.joined(separator: "\n") }
        let entries = result.lemmas+result.entries
        if term.split(separator: " ").count > 1 { return EntryCopyFormatter.phrase(term,entries: entries,examples: detail?.examples ?? []) }
        if !entries.isEmpty { return entries.map(EntryCopyFormatter.english).joined(separator: "\n\n") }
        if let detail,!detail.english.isEmpty { return EntryCopyFormatter.wordnet(term,parts: detail.english) }
        if !wordnetParts.isEmpty { return EntryCopyFormatter.wordnet(term,parts: wordnetParts) }
        return term
    }
    func speak() { speech.speak(result.entries.first?.word ?? result.lemmas.first?.word ?? TextRouter.normalize(text)) }
}
