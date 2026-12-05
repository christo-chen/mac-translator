import Foundation
import Combine

@MainActor final class WordDetailModel: ObservableObject, Identifiable {
    let id = UUID()
    let term: String
    let isPhrase: Bool
    let isChinese: Bool
    @Published var chineseWords: [DictionaryEntry] = []
    @Published var cedictEntries: [CEDICTEntry] = []
    @Published var cedictWords: Set<String> = []
    @Published var englishUsesWordNet = false
    @Published var synonymsUseWordNet = false
    #if !APP_STORE
    @Published var dictionaryStates: [SystemDictionaryKind:SystemDictionaryReadiness] = [:]
    var usesCEDICT: Bool { oxford == nil && !cedictEntries.isEmpty }
    #else
    var usesCEDICT: Bool { !cedictEntries.isEmpty }
    #endif
    var hasOpenContent: Bool { usesCEDICT || englishUsesWordNet || synonymsUseWordNet }
    #if !APP_STORE
    var allDictionariesAvailable: Bool { dictionaryStates.count == 3 && dictionaryStates.values.allSatisfy { $0 == .available } }
    #endif
    let coreWords: [String]
    #if !APP_STORE
    @Published var missingDictionaries: [SystemDictionaryKind] = []
    @Published private(set) var oxfordPresentation: [OxfordRecordPresentation.Entry] = []
    @Published var oxfordLookup: OxfordLookup? {
        didSet { oxfordPresentation = oxfordLookup.map { OxfordRecordPresentation.entries($0,chinese: isChinese) } ?? [] }
    }
    // Preserve the established single-text interface for history, copy and fixtures.
    var oxford: String? {
        get { oxfordLookup?.firstDefinition }
        set { oxfordLookup = newValue.map(OxfordLookup.legacy) }
    }
    #endif
    @Published var phrases: [DictionaryEntry] = []
    @Published var synonyms: [ThesaurusFormatter.Group] = []
    @Published var english: [EnglishDictionaryFormatter.Part] = []
    @Published var examples: [String] = []
    @Published var notice = ""
    @Published var aiText = ""
    @Published var aiStatus = ""
    @Published var aiLoading = false
    @Published var aiRetry = false
    @Published var needsKey = false
    @Published private(set) var presentationRevision = 0
    @Published private(set) var offlineRevision = 0
    @Published private(set) var aiRevision = 0
    private let dictionary: LocalDictionary
    #if !APP_STORE
    private let bilingual: OxfordDictionary
    private let englishDictionary: OxfordDictionary
    private let thesaurus: OxfordDictionary
    #endif
    private let wordnet: WordNetDictionary
    private let cedict: CEDICTDictionary
    private let engine: DeepSeekEngine
    private let cache: TranslationCache?
    private let keyProvider: @Sendable () throws -> String
    private var tasks: [Task<Void, Never>] = []
    private var dictionaryTasks: [Task<Void,Never>] = []
    private var dictionaryTicket = UUID()
    private var pendingDictionaryParts: Set<String> = []
    private var aiTask: Task<Void, Never>?
    private var ticket = UUID()
    private var remaining = 0
    private var offlineStart = Performance.now()
    private var offlinePending: UInt64?
    private var aiPending: (Metric, UInt64)?
    private var cacheChecked = false
    private var requestAllowed = false
    private var requestExamples: [String] = []
    private var aiRequestStarted = false
    private var aiComplete = false
    private var active = false
    // Injectable delay is used only to verify the real 200ms race without slow system dictionaries.
    private let exampleDelay: UInt64
    #if !APP_STORE
    init(term: String,dictionary: LocalDictionary,bilingual: OxfordDictionary,english: OxfordDictionary,thesaurus: OxfordDictionary,wordnet: WordNetDictionary = .unavailable,cedict: CEDICTDictionary = .unavailable,engine: DeepSeekEngine,cache: TranslationCache?,keyProvider: @escaping @Sendable () throws -> String,exampleDelay: UInt64 = 0) {
        self.term = term; isChinese = TextRouter.route(term) == .oxford; isPhrase = TextRouter.route(term) != .oxford && term.split(separator: " ").count > 1; coreWords = PhraseExamples.coreWords(term)
        self.dictionary = dictionary; self.bilingual = bilingual; self.englishDictionary = english; self.thesaurus = thesaurus; self.wordnet = wordnet; self.cedict = cedict; self.engine = engine; self.cache = cache; self.keyProvider = keyProvider; self.exampleDelay = exampleDelay
    }
    #else
    init(term: String, dictionary: LocalDictionary, wordnet: WordNetDictionary = .unavailable, cedict: CEDICTDictionary = .unavailable, engine: DeepSeekEngine, cache: TranslationCache?, keyProvider: @escaping @Sendable () throws -> String, exampleDelay: UInt64 = 0) {
        self.term = term
        isChinese = TextRouter.route(term) == .oxford
        isPhrase = !isChinese && term.split(separator: " ").count > 1
        coreWords = PhraseExamples.coreWords(term)
        self.dictionary = dictionary
        self.wordnet = wordnet
        self.cedict = cedict
        self.engine = engine
        self.cache = cache
        self.keyProvider = keyProvider
        self.exampleDelay = exampleDelay
    }
    #endif
    func start(entered: UInt64? = nil,initialBilingual: ConfirmedDictionaryEntry? = nil) {
        cancel(); active = true; ticket = UUID(); presentationRevision &+= 1; let current = ticket
        offlineStart = entered ?? Performance.now(); remaining = isChinese ? 2 : isPhrase ? 1 : 4
        cacheChecked = false; requestAllowed = false; requestExamples = []; aiRequestStarted = aiComplete
        pendingDictionaryParts = isChinese ? ["bilingual"] : isPhrase ? ["examples"] : ["bilingual","english","thesaurus"]
        refreshDictionaries(initialBilingual: initialBilingual)
        if isChinese {
            aiLoading = aiText.isEmpty
            tasks.append(Task {
                let values = (try? await dictionary.reverseLookup(term,limit: ChineseReverseIndex.detailLimit)) ?? []
                guard valid(current) else { return }
                chineseWords = values; finishedPart(); requestAllowed = true; maybeRequest(current)
            })
        } else if isPhrase {
            aiLoading = aiText.isEmpty
            tasks.append(Task {
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
                guard valid(current) else { return }
                if !requestAllowed { requestExamples = []; requestAllowed = true }
                maybeRequest(current)
            })
        } else {
            tasks.append(Task { let value = try? await dictionary.commonPhrases(term); guard valid(current) else { return }; phrases = value ?? []; finishedPart() })
        }
        // Check cache immediately, independently of the offline example deadline and the Key.
        tasks.append(Task {
            let start = offlineStart
            do {
                let cached = try await cache?.get(aiCacheKey)
                guard valid(current) else { return }
                cacheChecked = true
                if let cached {
                    aiText = cached; aiStatus = "来自缓存"; aiLoading = false; aiRetry = false; aiRequestStarted = true; aiComplete = true
                    if isPhrase || isChinese { aiPending = (isChinese ? .zhAICacheDisplay : .phraseAICacheDisplay,start); aiRevision += 1 }
                } else { maybeRequest(current) }
            } catch { guard valid(current) else { return }; cacheChecked = true; fail(error) }
        })
    }
    /// Reload only system-backed sections. Keep the AI stream, cache and local results intact.
    #if !APP_STORE
    func refreshDictionaries(initialBilingual: OxfordLookup? = nil) {
        guard active else { return }
        dictionaryTasks.forEach { $0.cancel() }; dictionaryTasks.removeAll()
        dictionaryTicket = UUID(); let lookup = dictionaryTicket,current = ticket
        dictionaryTasks.append(Task {
            let missing = await SystemDictionaryKind.allCases.asyncMissing(bilingual: bilingual,english: englishDictionary,thesaurus: thesaurus)
            guard validDictionary(current,lookup) else { return }; missingDictionaries = dictionaryStates.isEmpty ? missing : SystemDictionaryKind.allCases.filter { dictionaryStates[$0] != .available }
        })
        if isPhrase {
            let exampleStarted = offlineStart
            dictionaryTasks.append(Task {
                if exampleDelay > 0 { try? await Task.sleep(nanoseconds: exampleDelay) }
                guard validDictionary(current,lookup) else { return }
                let raw = await withTaskGroup(of: (Int,String?).self,returning: [String].self) { group in
                    for (index,word) in coreWords.enumerated() {
                        group.addTask { [bilingual,dictionary] in
                            let roots = (try? await dictionary.wordForms([word.lowercased()]))?[word.lowercased()] ?? []
                            return (index,await bilingual.definition(word,lemmas: roots))
                        }
                    }
                    var values: [(Int,String)] = []
                    for await (index,text) in group { if let text { values.append((index,text)) } }
                    return values.sorted { $0.0 < $1.0 }.flatMap { PhraseExamples.allExamples($0.1) }
                }
                let tokens = Set((raw + [term]).flatMap { PhraseExamples.tokens($0).flatMap { $0.split(separator: "/").map(String.init) } })
                let forms = (try? await dictionary.wordForms(tokens)) ?? [:]
                guard validDictionary(current,lookup) else { return }
                examples = PhraseExamples.matching(raw,phrase: term,forms: forms)
                finishedDictionaryPart("examples")
                if !requestAllowed {
                    requestExamples = Performance.milliseconds(since: exampleStarted) <= 200 ? examples : []
                    requestAllowed = true
                }
                maybeRequest(current)
            })
        } else if isChinese {
            let choice = DictionaryFallback<OxfordLookup,([CEDICTEntry],Set<String>)>(update: { [self] native,open in
                oxfordLookup = native
                if let open { cedictEntries = open.0; cedictWords = open.1 }
            },complete: { [self] in finishedDictionaryPart("bilingual") })
            dictionaryTasks.append(Task {
                let value = if let initialBilingual,await bilingual.isEnabled() { initialBilingual } else { await bilingual.lookup(term) }
                guard validDictionary(current,lookup) else { return }; choice.nativeCompleted(value)
            })
            dictionaryTasks.append(Task {
                let entries = await cedict.lookup(term)
                let words = (try? await dictionary.collectedWords(CEDICTPresentation.englishWords(entries))) ?? []
                guard validDictionary(current,lookup) else { return }; choice.openCompleted(entries.isEmpty ? nil : (entries,words))
            })
        } else {
            dictionaryTasks.append(Task {
                let roots = (try? await dictionary.wordForms([term.lowercased()]))?[term.lowercased()] ?? []
                let value = await bilingual.lookup(term,lemmas: roots)
                guard validDictionary(current,lookup) else { return }; oxfordLookup = value; finishedDictionaryPart("bilingual")
            })
            let definition = DictionaryFallback<[EnglishDictionaryFormatter.Part],[EnglishDictionaryFormatter.Part]>(update: { [self] native,open in
                english = native ?? open ?? []; englishUsesWordNet = native == nil && open != nil
            },complete: { [self] in finishedDictionaryPart("english") })
            dictionaryTasks.append(Task {
                let value = await englishDictionary.definition(term).map(EnglishDictionaryFormatter.parts) ?? []
                guard validDictionary(current,lookup) else { return }; definition.nativeCompleted(value.isEmpty ? nil : value)
            })
            dictionaryTasks.append(Task {
                let roots = (try? await dictionary.wordForms([term.lowercased()]))?[term.lowercased()] ?? []
                let value = await wordnet.definitions(term,lemmas: roots)
                guard validDictionary(current,lookup) else { return }; definition.openCompleted(value.isEmpty ? nil : value)
            })
            let synonym = DictionaryFallback<[ThesaurusFormatter.Group],[ThesaurusFormatter.Group]>(update: { [self] native,open in
                synonyms = native ?? open ?? []; synonymsUseWordNet = native == nil && open != nil
            },complete: { [self] in finishedDictionaryPart("thesaurus") })
            dictionaryTasks.append(Task {
                let value = await thesaurus.definition(term).map(ThesaurusFormatter.groups) ?? []
                guard validDictionary(current,lookup) else { return }; synonym.nativeCompleted(value.isEmpty ? nil : value)
            })
            dictionaryTasks.append(Task {
                let roots = (try? await dictionary.wordForms([term.lowercased()]))?[term.lowercased()] ?? []
                let value = await wordnet.synonyms(term,lemmas: roots)
                guard validDictionary(current,lookup) else { return }; synonym.openCompleted(value.isEmpty ? nil : value)
            })
        }
    }

    #else
    private func refreshDictionaries(initialBilingual: ConfirmedDictionaryEntry?) {
        let current = ticket
        if isPhrase {
            finishedDictionaryPart("examples")
            requestAllowed = true
            return
        }
        dictionaryTasks.append(Task {
            if isChinese {
                let entries = await cedict.lookup(term)
                let words = (try? await dictionary.collectedWords(CEDICTPresentation.englishWords(entries))) ?? []
                guard valid(current) else { return }
                cedictEntries = entries
                cedictWords = words
            } else {
                let roots = (try? await dictionary.wordForms([term.lowercased()]))?[term.lowercased()] ?? []
                async let definitions = wordnet.definitions(term, lemmas: roots)
                async let groups = wordnet.synonyms(term, lemmas: roots)
                let results = await (definitions, groups)
                guard valid(current) else { return }
                english = results.0
                englishUsesWordNet = !english.isEmpty
                synonyms = results.1
                synonymsUseWordNet = !synonyms.isEmpty
                finishedDictionaryPart("english")
                finishedDictionaryPart("thesaurus")
            }
            finishedDictionaryPart("bilingual")
        })
    }
    #endif
    private func validDictionary(_ current: UUID,_ lookup: UUID) -> Bool { valid(current) && lookup == dictionaryTicket }
    private func finishedDictionaryPart(_ part: String) {
        if pendingDictionaryParts.remove(part) != nil { finishedPart() }
    }
    private var aiCacheKey: CacheKey { isChinese ? ChineseDetailPrompt.key(term) : DetailPrompt.key(term,phrase: isPhrase) }
    private func valid(_ current: UUID) -> Bool { active && current == ticket && !Task.isCancelled }
    private func finishedPart() {
        remaining -= 1
        if remaining == 0 { offlinePending = offlineStart; offlineRevision += 1 }
    }
    func offlineDidRender(revision: Int,flush: (() -> Void)?) {
        guard active,revision == offlineRevision,let start = offlinePending else { return }
        offlinePending = nil; flush?(); Performance.shared.record(.detailOfflineDisplay,since: start)
    }
    func aiDidRender(revision: Int,flush: (() -> Void)?) {
        guard active,revision == aiRevision,let (metric,start) = aiPending else { return }
        aiPending = nil; flush?(); Performance.shared.record(metric,since: start)
    }
    func explain() {
        guard active,!aiLoading else { return }
        requestExamples = examples; requestAllowed = true; aiRequestStarted = false; maybeRequest(ticket)
    }
    private func maybeRequest(_ current: UUID) {
        guard valid(current),cacheChecked,requestAllowed,!aiRequestStarted else { return }
        aiRequestStarted = true; aiComplete = false; aiLoading = true; aiRetry = false; needsKey = false; aiStatus = ""; aiText = ""
        // Snapshot examples once. A late offline result cannot change this request or cache identity.
        let messages = isChinese ? ChineseDetailPrompt.messages(term,words: chineseWords.map(\.word)) : DetailPrompt.messages(term,phrase: isPhrase,examples: requestExamples)
        aiTask = Task {
            do {
                let secret = try await KeyStore.keyForAI(using: keyProvider);try engine.requireService(key: secret)
                guard valid(current) else { return }
                aiStatus = "正在生成…"
                let start = offlineStart; var first = true, full = ""
                for try await chunk in engine.stream(messages: messages,key: secret,purpose: .lookup) {
                    guard valid(current) else { return }
                    full += chunk; aiText = full; aiStatus = ""
                    if first && !chunk.isEmpty {
                        first = false
                        if isPhrase || isChinese { aiPending = (isChinese ? .zhAIFirst : .phraseAIFirst,start); aiRevision += 1 }
                    }
                }
                guard valid(current) else { return }
                try await cache?.put(aiCacheKey,value: full)
                guard valid(current) else { return }; aiLoading = false; aiComplete = true
            } catch { guard valid(current) else { return }; fail(error) }
        }
    }
    private func fail(_ error: Error) {
        aiLoading = false; aiStatus = error.localizedDescription; aiRetry = true
        needsKey = (error as? DeepSeekFailure) == .missingKey
    }
    func cancel() {
        if aiLoading && !aiComplete { aiText = ""; aiStatus = ""; aiRetry = false; needsKey = false }
        dictionaryTicket = UUID(); dictionaryTasks.forEach { $0.cancel() }; dictionaryTasks.removeAll(); pendingDictionaryParts.removeAll()
        active = false; ticket = UUID(); tasks.forEach { $0.cancel() }; tasks.removeAll(); aiTask?.cancel(); aiTask = nil
        offlinePending = nil; aiPending = nil; aiLoading = false
    }
}
