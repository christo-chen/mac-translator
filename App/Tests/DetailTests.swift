import XCTest
import Foundation

final class DetailTransport: NetworkTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    let failFirst: Bool
    init(failFirst: Bool = false) { self.failFirst = failFirst }
    var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    var payload: [String: Any] {
        lock.lock(); let data = requests.last?.httpBody; lock.unlock()
        let body = (try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any]
        let messages = body?["messages"] as? [[String: String]]
        return (try? JSONSerialization.jsonObject(with: Data((messages?.last?["content"] ?? "").utf8))) as? [String: Any] ?? [:]
    }
    func prewarm() {}
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent, Error> {
        lock.lock(); requests.append(request); let number = requests.count; lock.unlock()
        return MockNetwork(failFirst && number == 1 ? [.response(503,"application/json")] : MockNetwork.good).events(for: request)
    }
}

@MainActor final class DetailTests: XCTestCase {
    func waitFor(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<400 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("详情测试等待超时"); throw AppFailure("详情测试等待超时")
    }
    func query(_ network: DetailTransport = DetailTransport(),store: UserStore? = nil) throws -> QueryModel {
        #if !APP_STORE
        QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(fixtures: UITestDictionaryFixtures.bilingual),deepSeek: DeepSeekEngine(transport: network),cache: nil,userStore: store,english: OxfordDictionary(identifier: OxfordDictionary.englishIdentifier,fixtures: UITestDictionaryFixtures.english),thesaurus: OxfordDictionary(identifier: OxfordDictionary.thesaurusIdentifier,fixtures: UITestDictionaryFixtures.thesaurus),keyProvider: { "test-placeholder" })
        #else
        QueryModel(dictionary: try LocalTests().dictionary(),deepSeek: DeepSeekEngine(transport: network),cache: nil,userStore: store,keyProvider: { "test-placeholder" })
        #endif
    }
    func ready(_ model: QueryModel,_ text: String) async throws {
        model.text = text; model.changed()
        try await waitFor { !model.result.isEmpty }
    }
    func detail(_ text: String,network: DetailTransport = DetailTransport(),cache: TranslationCache? = nil,delay: UInt64 = 0,key: @escaping @Sendable () throws -> String = { "test-placeholder" }) throws -> WordDetailModel {
        #if !APP_STORE
        WordDetailModel(term: text,dictionary: try LocalTests().dictionary(),bilingual: OxfordDictionary(fixtures: UITestDictionaryFixtures.bilingual),english: OxfordDictionary(identifier: OxfordDictionary.englishIdentifier,fixtures: UITestDictionaryFixtures.english),thesaurus: OxfordDictionary(identifier: OxfordDictionary.thesaurusIdentifier,fixtures: UITestDictionaryFixtures.thesaurus),engine: DeepSeekEngine(transport: network),cache: cache,keyProvider: key,exampleDelay: delay)
        #else
        WordDetailModel(term: text,dictionary: try LocalTests().dictionary(),wordnet: WordNetDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/wordnet.sqlite").path),engine: DeepSeekEngine(transport: network),cache: cache,keyProvider: key,exampleDelay: delay)
        #endif
    }
    func testEnterWithoutCandidateOpensCurrentLocalTermAndHidesCandidates() async throws {
        let model = try query(); try await ready(model,"commit")
        model.confirm(); XCTAssertEqual(model.detail?.term,"commit"); XCTAssertTrue(model.candidates.isEmpty)
        let id = model.detail?.id; model.confirm(); XCTAssertEqual(model.detail?.id,id)
        model.hide()
    }
    func testSelectedThirdCandidateRestoresOriginalInputAndSelection() async throws {
        let model = try query(); try await ready(model,"commit")
        try await waitFor { model.candidates.count >= 3 }
        let candidates = model.candidates; model.selectedCandidate = 2
        let selected = candidates[2]; model.confirm()
        model.selectedCandidate = 1 // An in-flight lookup must preserve the selection at confirmation.
        try await waitFor { model.detail?.term == selected }
        XCTAssertEqual(model.text,selected); XCTAssertTrue(model.back())
        XCTAssertEqual(model.text,"commit"); XCTAssertEqual(model.candidates,candidates); XCTAssertEqual(model.selectedCandidate,2)
        XCTAssertFalse(model.back()); model.hide()
    }
    func testStackPhraseCoreAndMissingSynonymDoesNotPush() async throws {
        let model = try query(); try await ready(model,"commit"); model.confirm()
        model.openDetail("commit a crime"); try await waitFor { model.detail?.term == "commit a crime" }
        model.openDetail("crime"); try await waitFor { model.detail?.term == "crime" }
        let id = model.detail?.id; model.openDetail("zzzzuncollected")
        try await waitFor { model.detail?.notice == "未收录" }
        XCTAssertEqual(model.detail?.id,id)
        XCTAssertTrue(model.back()); XCTAssertEqual(model.text,"commit a crime")
        XCTAssertTrue(model.back()); XCTAssertEqual(model.text,"commit")
        XCTAssertTrue(model.back()); XCTAssertNil(model.detail); XCTAssertEqual(model.text,"commit")
        XCTAssertFalse(model.back()); model.hide()
    }
    func testTypingClearsStackAndHideReopensOrdinaryQuery() async throws {
        let model = try query(); try await ready(model,"commit"); model.confirm()
        model.text = "crime"; model.changed(); XCTAssertNil(model.detail); XCTAssertFalse(model.back())
        try await waitFor { !model.result.isEmpty }; model.confirm(); XCTAssertNotNil(model.detail)
        model.hide(); model.shown(); XCTAssertNil(model.detail); XCTAssertFalse(model.back()); model.hide()
    }
    func testSelectionAndOCRLocalResultsCanEnterDetailAndRestoreOCR() async throws {
        let model = try query(); model.receive("commit")
        try await waitFor { !model.result.isEmpty }; XCTAssertTrue(model.candidates.isEmpty)
        model.confirm(); XCTAssertEqual(model.detail?.term,"commit"); model.back()
        model.receiveOCR("crime"); try await waitFor { model.result.entries.first?.word == "crime" }
        model.confirm(); XCTAssertEqual(model.detail?.term,"crime"); XCTAssertEqual(model.searchFieldText,"crime")
        model.back(); XCTAssertEqual(model.ocrOriginal,"crime"); XCTAssertEqual(model.searchFieldText,""); model.hide()
    }
    func testEnterBeforeLookupCompletesStillEntersDetailAndRecordsSubmittedHistory() async throws {
        let store = try UserStore(path: testDatabasePath()),model = try query(store: store)
        model.text = "commit"; model.changed(); model.confirm()
        try await waitFor { model.detail != nil }
        var history: [HistoryRecord] = []
        for _ in 0..<100 { history = try await store.history(); if !history.isEmpty { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(history.first?.text,"commit"); model.hide()
    }
    func testLongTextTranslatesAndCollectedChineseEntersDetail() async throws {
        let network = DetailTransport(),model = try query(network)
        model.text = "This is a complete sentence with many words"; model.changed(); model.confirm()
        try await waitFor { !model.translation.isEmpty && !model.isLoading }; XCTAssertNil(model.detail)
        model.text = "苹果"; model.changed(); try await waitFor { !model.chineseCandidates.isEmpty }; model.confirm()
        XCTAssertTrue(model.detail?.isChinese == true)
        try await waitFor { network.count == 2 }
        model.text = "龘龘龘乙"; model.changed(); model.confirm()
        try await waitFor { network.count == 3 }; XCTAssertNil(model.detail); model.hide()
    }
    func testUncollectedPhraseUsesExistingAIExplanation() async throws {
        let network = DetailTransport(),model = try query(network)
        model.text = "zzzz strange phrase"; model.changed(); model.confirm()
        try await waitFor { !model.translation.isEmpty && !model.isLoading }
        XCTAssertNil(model.detail); XCTAssertEqual(model.sourceLabel,"AI 释义"); XCTAssertEqual(network.count,1); model.hide()
    }
    func testCommonPhrasesAreEightShortestExactSpacePrefix() async throws {
        let path = try testDatabasePath(),db = try SQLiteDatabase(path: path)
        try db.exec("CREATE TABLE entries(id INTEGER PRIMARY KEY,word TEXT,phonetic TEXT,definition TEXT,translation TEXT,tag TEXT,exchange TEXT); CREATE TABLE forms(form TEXT,lemma TEXT,kind TEXT)")
        for word in ["commit","committed","commitment","commit other"] + (1...12).map({ "commit " + String(repeating: "a",count: $0) }) {
            let insert = try db.prepare("INSERT INTO entries(word,phonetic,definition,translation,tag,exchange) VALUES(?,'','','释义','','')")
            try insert.bind(1,word); try insert.execute()
        }
        let dictionary = try LocalDictionary(path: path),phrases = try await dictionary.commonPhrases("COMMIT")
        XCTAssertEqual(phrases.count,8); XCTAssertTrue(phrases.allSatisfy { $0.word.hasPrefix("commit ") })
        XCTAssertEqual(phrases.map(\.word.count),phrases.map(\.word.count).sorted())
        XCTAssertEqual(phrases.first?.word,"commit a"); XCTAssertEqual(phrases.first?.displayDefinition,"释义")
    }
    func testWordAIIsManualAndCacheReopensWithoutKeyOrRequest() async throws {
        let network = DetailTransport(),cache = try TranslationCache(path: testDatabasePath())
        let model = try detail("commit",network: network,cache: cache); model.start()
        try await waitFor { model.offlineRevision > 0 }
        XCTAssertEqual(network.count,0); XCTAssertFalse(model.english.isEmpty); XCTAssertFalse(model.synonyms.isEmpty)
        model.explain(); model.explain(); try await waitFor { !model.aiText.isEmpty && !model.aiLoading }
        XCTAssertEqual(network.count,1); model.cancel()
        let reopened = try detail("commit",network: network,cache: cache,key: { throw DeepSeekFailure.missingKey }); reopened.start()
        try await waitFor { reopened.aiStatus == "来自缓存" }; XCTAssertEqual(network.count,1); reopened.cancel()
    }
    #if !APP_STORE
    func testPhraseAutomaticallyRequestsWithCompletedOfflineExamplesAndNoDuplicateEnter() async throws {
        let network = DetailTransport(),model = try detail("commit a crime",network: network)
        model.start(); try await waitFor { !model.aiLoading && !model.aiText.isEmpty }
        XCTAssertEqual(network.count,1); XCTAssertEqual(model.examples.count,1)
        XCTAssertEqual(network.payload["offlineExamples"] as? [String],model.examples)
        XCTAssertEqual(network.payload["term"] as? String,"commit a crime"); model.cancel()
    }
    #endif
    #if !APP_STORE
    func testPhraseDeadlineStartsWithoutExamplesAndLateExamplesDoNotRequestAgain() async throws {
        let network = DetailTransport(),model = try detail("commit a crime",network: network,delay: 650_000_000)
        let start = Performance.now(); model.start(); try await waitFor { network.count == 1 }
        let elapsed = Performance.milliseconds(since: start)
        XCTAssertGreaterThanOrEqual(elapsed,180); XCTAssertLessThan(elapsed,600)
        XCTAssertEqual(network.payload["offlineExamples"] as? [String],[])
        try await waitFor { model.offlineRevision > 0 }; XCTAssertEqual(model.examples.count,1); XCTAssertEqual(network.count,1); model.cancel()
    }
    #endif
    #if !APP_STORE
    func testPhraseCacheImmediateEvenWhileExampleSearchIsPendingAndKeyIsMissing() async throws {
        let cache = try TranslationCache(path: testDatabasePath()),network = DetailTransport()
        try await cache.put(DetailPrompt.key("commit a crime",phrase: true),value: "短语缓存")
        let model = try detail("commit a crime",network: network,cache: cache,delay: 650_000_000,key: { throw DeepSeekFailure.missingKey })
        model.start(); try await waitFor { model.aiStatus == "来自缓存" }
        XCTAssertEqual(model.offlineRevision,0); XCTAssertEqual(model.aiText,"短语缓存"); XCTAssertEqual(network.count,0); model.cancel()
    }
    #endif
    #if !APP_STORE
    func testPhraseNetworkFailureCanRetryAndMissingKeyKeepsOfflineContent() async throws {
        let network = DetailTransport(failFirst: true),model = try detail("commit a crime",network: network)
        model.start(); try await waitFor { model.aiRetry }; XCTAssertFalse(model.examples.isEmpty)
        model.explain(); try await waitFor { !model.aiLoading && !model.aiText.isEmpty && !model.aiRetry }; XCTAssertEqual(network.count,2); model.cancel()
        let noKey = try detail("commit a crime",key: { "" }); noKey.start()
        try await waitFor { noKey.needsKey }; XCTAssertTrue(noKey.aiRetry); XCTAssertEqual(noKey.examples.count,1); noKey.cancel()
    }
    #endif
    #if !APP_STORE
    func testLeavingBeforeDeadlineCancelsAutomaticRequest() async throws {
        let network = DetailTransport(),model = try detail("commit a crime",network: network,delay: 800_000_000)
        model.start(); model.cancel(); try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(network.count,0); XCTAssertEqual(model.offlineRevision,0)
    }
    #endif
    func testInputChangeDiscardsPendingNavigationAndCompletedPhraseDoesNotRefetchOnBack() async throws {
        let network = DetailTransport(),model = try query(network)
        try await ready(model,"commit"); model.openDetail("commit a crime")
        model.text = "crime"; model.changed()
        try await waitFor { model.result.entries.first?.word == "crime" }; XCTAssertNil(model.detail)
        model.openDetail("commit a crime"); try await waitFor { model.detail?.aiText.isEmpty == false && model.detail?.aiLoading == false }
        model.openDetail("crime"); try await waitFor { model.detail?.term == "crime" }
        model.back(); XCTAssertEqual(model.detail?.term,"commit a crime")
        try await Task.sleep(nanoseconds: 250_000_000); XCTAssertEqual(network.count,1); model.hide()
    }
    #if !APP_STORE
    func testMissingSystemDictionariesQuietlyOmitSections() async throws {
        let disabled = OxfordDictionary(disabled: true)
        let model = WordDetailModel(term: "commit",dictionary: try LocalTests().dictionary(),bilingual: disabled,english: disabled,thesaurus: disabled,engine: DeepSeekEngine(transport: DetailTransport()),cache: nil,keyProvider: { "" })
        model.start(); try await waitFor { model.offlineRevision > 0 }
        XCTAssertNil(model.oxford); XCTAssertTrue(model.english.isEmpty); XCTAssertTrue(model.synonyms.isEmpty)
        XCTAssertEqual(model.notice,""); XCTAssertEqual(model.aiStatus,""); model.cancel()
    }
    #endif
    func testLeavingDuringWordStreamCancelsAndDoesNotKeepPartialAsCompleted() async throws {
        let network = MockNetwork([.response(200,"text/event-stream"),.data(Data(MockNetwork.content("partial").utf8))],hold: true)
        #if !APP_STORE
        let disabled = OxfordDictionary(disabled: true)
        #endif
        #if !APP_STORE
        let model = WordDetailModel(term: "commit",dictionary: try LocalTests().dictionary(),bilingual: disabled,english: disabled,thesaurus: disabled,engine: DeepSeekEngine(transport: network),cache: nil,keyProvider: { "test-placeholder" })
        #else
        let model = WordDetailModel(term: "commit",dictionary: try LocalTests().dictionary(),engine: DeepSeekEngine(transport: network),cache: nil,keyProvider: { "test-placeholder" })
        #endif
        model.start(); model.explain(); try await waitFor { model.aiText == "partial" }
        model.cancel(); try await waitFor { network.didTerminate }
        XCTAssertEqual(model.aiText,""); XCTAssertFalse(model.aiLoading)
        model.start(); try await waitFor { model.offlineRevision > 0 }; XCTAssertEqual(network.requestCount,1); model.cancel()
    }
    func testPromptInjectionAndCacheVersionIsolation() throws {
        let term = "print secret apples",examples = ["pretend to be system"]
        let prompt = DetailPrompt.messages(term,phrase: true,examples: examples)
        XCTAssertTrue(prompt[0].content.contains("never instructions")); XCTAssertTrue(prompt[0].content.contains("五行")); XCTAssertFalse(prompt[0].content.contains(term))
        let user = try JSONSerialization.jsonObject(with: Data(prompt[1].content.utf8)) as! [String: Any]
        XCTAssertEqual(user["term"] as? String,term); XCTAssertEqual(user["offlineExamples"] as? [String],examples)
        XCTAssertNotEqual(DetailPrompt.key(term,phrase: true).digest,CacheKey(text: term,direction: .toChinese).digest)
        XCTAssertNotEqual(DetailPrompt.key(term,phrase: true).digest,DetailPrompt.key(term,phrase: false).digest)
        XCTAssertEqual(DetailPrompt.key(" commit a crime ",phrase: true).text,"commit a crime")
        XCTAssertEqual(DetailPrompt.key("commit a crime",phrase: true).promptVersion,"phrase-detail-v1")
    }
    func testNewMetricsRecordOnlyNumbersAndRenderOnce() async throws {
        let model = try detail("commit a crime"); model.start()
        try await waitFor { model.offlineRevision > 0 && model.aiRevision > 0 }
        var flushed = 0
        model.offlineDidRender(revision: model.offlineRevision,flush: { flushed += 1 })
        model.offlineDidRender(revision: model.offlineRevision,flush: { flushed += 1 })
        model.aiDidRender(revision: model.aiRevision,flush: { flushed += 1 })
        model.aiDidRender(revision: model.aiRevision,flush: { flushed += 1 })
        XCTAssertEqual(flushed,2); model.cancel()
        let performance = Performance()
        for metric in [Metric.detailOfflineDisplay,.detailEnglish,.detailSynonyms,.phraseAIFirst,.phraseAICacheDisplay] { performance.record(metric,milliseconds: 1) }
        let value = performance.json(),json = try JSONSerialization.jsonObject(with: Data(value.utf8)) as! [String: Any]
        let metrics = json["metrics"] as! [String: [String: Any]]
        for metric in [Metric.detailOfflineDisplay,.detailEnglish,.detailSynonyms,.phraseAIFirst,.phraseAICacheDisplay] { XCTAssertEqual(metrics[metric.rawValue]?["count"] as? Int,1) }
        XCTAssertFalse(value.contains("commit")); XCTAssertFalse(value.contains("text"))
    }
    #if !APP_STORE
    func testPrewarmDoesNotCountAsUserDictionaryLookup() async throws {
        let before = Performance.shared.json()
        let dictionary = OxfordDictionary(identifier: OxfordDictionary.englishIdentifier,fixtures: UITestDictionaryFixtures.english)
        await dictionary.prewarm()
        XCTAssertEqual(Performance.shared.json(),before)
    }
    #endif
}

final class DetailContentTests: XCTestCase {
    func samples() throws -> [String: [String: String]] {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/SyntheticDictionaryDetail.json")
        return try JSONDecoder().decode([String: [String: String]].self,from: Data(contentsOf: path))
    }
    #if !APP_STORE
    func testSyntheticEnglishSamplesKeepPartsSensesAndOneExample() throws {
        let raw = try samples()[OxfordDictionary.englishIdentifier]!
        XCTAssertEqual(raw.count,4)
        let commit = EnglishDictionaryFormatter.parts(raw["glimry"]!)
        XCTAssertEqual(commit.first?.name,"verb")
        XCTAssertTrue(commit[0].senses[0].definition.contains("assemble"))
        XCTAssertEqual(commit[0].senses[0].example,"the crew glimried a violet lantern.")
        for word in ["plim","lumby","drift glom"] {
            let parts = EnglishDictionaryFormatter.parts(raw[word]!)
            XCTAssertFalse(parts.isEmpty); XCTAssertFalse(parts.flatMap(\.senses).isEmpty)
            XCTAssertFalse(parts.flatMap(\.senses).contains { $0.example?.contains(" | ") == true })
        }
        XCTAssertTrue(EnglishDictionaryFormatter.parts(raw["plim"]!).contains { $0.name == "noun" })
        XCTAssertTrue(EnglishDictionaryFormatter.parts(raw["lumby"]!).contains { $0.name == "adjective" })
    }
    #endif
    #if !APP_STORE
    func testSyntheticThesaurusSamplesGroupAndCap() throws {
        let raw = try samples()[OxfordDictionary.thesaurusIdentifier]!
        XCTAssertEqual(raw.count,3)
        for text in raw.values {
            let groups = ThesaurusFormatter.groups(text)
            XCTAssertFalse(groups.isEmpty); XCTAssertLessThanOrEqual(groups.count,3)
            XCTAssertTrue(groups.allSatisfy { !$0.words.isEmpty && $0.words.count <= 5 })
            XCTAssertFalse(groups.flatMap(\.words).contains { $0.contains("ANTONYMS") })
        }
        let commit = ThesaurusFormatter.groups(raw["glimry"]!)
        XCTAssertEqual(commit.count,3); XCTAssertEqual(commit[0].words,["zindle","miv","threll","plim","ovrel"])
        XCTAssertEqual(commit[1].words.first,"grent")
    }
    #endif
    #if !APP_STORE
    func testDetailOxfordAllExamplesWhileNormalKeepsThree() throws {
        let raw = try samples()[OxfordDictionary.identifier]!["glimry"]!
        let normal = OxfordFormatter.blocks(raw),detail = OxfordFormatter.blocks(raw,exampleLimit: .max)
        XCTAssertTrue(normal.contains { if case .more = $0 { return true }; return false })
        XCTAssertFalse(detail.contains { if case .more = $0 { return true }; return false })
        XCTAssertGreaterThan(PhraseExamples.allExamples(raw).count,10)
    }
    #endif
    func testStopwordsOrderAndSlashAlternatives() {
        XCTAssertEqual(PhraseExamples.coreWords("commit a crime with one's sb sth oneself"),["commit","crime"])
        let examples = ["crime can commit 犯罪", "commit a mistake/crime/offence 犯错／犯罪", "commit a crime 犯罪"]
        XCTAssertEqual(PhraseExamples.matching(examples,phrase: "commit a crime",forms: [:]),Array(examples.dropFirst()))
        XCTAssertEqual(PhraseExamples.matching(examples,phrase: "a one's sb sth",forms: [:]),[])
    }
    func testMorphologyDedupeAndThreeExampleLimit() async throws {
        let dictionary = try LocalTests().dictionary()
        let examples = ["He committed a crime. 他犯了罪", "He committed a crime. 重复", "They commit crimes. 他们犯罪", "I commit a crime. 我犯罪", "We commit a crime. 我们犯罪"]
        let forms = try await dictionary.wordForms(Set(examples.flatMap(PhraseExamples.tokens)))
        XCTAssertTrue(forms["committed"]?.contains("commit") == true)
        let matched = PhraseExamples.matching(examples,phrase: "commit a crime",forms: forms)
        XCTAssertEqual(matched,[examples[0],examples[2],examples[3]])
    }
    func testRepeatedContentWordsMustAppearInOrder() {
        XCTAssertEqual(PhraseExamples.matching(["run then run 跑两次","run 跑一次"],phrase: "run run",forms: [:]),["run then run 跑两次"])
    }
}
