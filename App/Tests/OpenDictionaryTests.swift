import XCTest
import AppKit

@MainActor final class OpenDictionaryTests: XCTestCase {
    func resources() throws -> (WordNetDictionary,CEDICTDictionary,URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Task13Synthetic-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true)
        let pair = try UITestOpenDictionaries.make(root: root)
        return (pair.0,pair.1,root)
    }
    func testPinyinTonePlacementUmlautNeutralSyllablesAndProperNames() {
        let examples = ["lu:4":"lǜ","nu:3":"nǚ","lü4":"lǜ","lü5":"lü","ma5":"ma","peng2 you5":"péngyou","fang1 bian4":"fāngbiàn","sheng3 lu:e4":"shěnglüè","Bei3 jing1":"Běijīng","Zhong1 guo2":"Zhōngguó","LU:4":"LǛ","liu2":"liú","gui4":"guì","ou3":"ǒu","xi1'an1":"xī'ān","u:":"ü","TV":"TV","m2":"ḿ","ng3":"ňg","ê2":"ế","B52":"B52","B1":"B1"]
        for (source,wanted) in examples { XCTAssertEqual(PinyinDisplay.symbols(source),wanted,source) }
    }
    func testCcedictPreservesSensesTraditionalQueriesAndOnlyCleansMarkup() async throws {
        let (_,dictionary,_) = try resources()
        let convenient = await dictionary.lookup("方便")
        XCTAssertEqual(convenient.first?.pinyin,"fāngbiàn"); XCTAssertEqual(convenient.first?.definitions,["convenient","suitable"])
        let traditional = await dictionary.lookup("蘋果"),simplified = await dictionary.lookup("苹果")
        XCTAssertEqual(traditional,simplified)
        XCTAssertEqual(CEDICTPresentation.definition("CL:個|个[ge4]"),"classifier: 個／个（gè）")
        XCTAssertEqual(CEDICTPresentation.definition("(informal) useful"),"(informal) useful")
    }
    func testWordNetUsesExistingWentLemmaAndEnforcesSenseAndSynonymLimits() async throws {
        let (wordnet,_,root) = try resources(),dictionary = try LocalTests().dictionary()
        let roots = try await dictionary.wordForms(["went"])
        let went = await wordnet.definitions("went",lemmas: roots["went"] ?? [])
        XCTAssertTrue(went.flatMap(\.senses).contains { $0.definition == "move in a synthetic example" })
        let db = try SQLiteDatabase(path: root.appendingPathComponent("open-wordnet.sqlite").path)
        try db.exec("INSERT INTO lexical_entries VALUES ('limit','limitword','v')")
        for index in 0..<8 {
            try db.exec("INSERT INTO synsets VALUES ('limit\(index)','v','synthetic sense \(index)'); INSERT INTO senses VALUES ('limit','limit\(index)',\(index));")
            for member in 0..<7 { try db.exec("INSERT INTO lexical_entries VALUES ('member\(index)x\(member)','boundword\(index)x\(member)','v'); INSERT INTO senses VALUES ('member\(index)x\(member)','limit\(index)',0);") }
        }
        let parts = await wordnet.definitions("limitword"),groups = await wordnet.synonyms("limitword")
        XCTAssertEqual(parts.flatMap(\.senses).count,6)
        XCTAssertEqual(groups.count,3); XCTAssertTrue(groups.allSatisfy { $0.words.count == 5 && !$0.words.contains("limitword") })
    }
    func testParallelChoiceDisplaysOpenFirstButLateOxfordWinsAndCompletesOnce() {
        var displayed = "",completions = 0
        let choice = DictionaryFallback<String,String>(update: { native,open in displayed = native ?? open ?? "" },complete: { completions += 1 })
        choice.openCompleted("open"); XCTAssertEqual(displayed,"open"); XCTAssertEqual(completions,0)
        choice.nativeCompleted("Oxford"); XCTAssertEqual(displayed,"Oxford"); XCTAssertEqual(completions,1)
        choice.openCompleted("late"); XCTAssertEqual(displayed,"Oxford"); XCTAssertEqual(completions,1)
        let absent = DictionaryFallback<String,String>(update: { native,open in displayed = native ?? open ?? "" },complete: { completions += 1 })
        absent.nativeCompleted(nil); absent.openCompleted("fallback")
        XCTAssertEqual(displayed,"fallback"); XCTAssertEqual(completions,2)
    }
    #if !APP_STORE
    func testEnglishAndChineseModelsChooseOxfordOrOpenIndependently() async throws {
        let (wordnet,cedict,_) = try resources(),dictionary = try LocalTests().dictionary(),helper = DetailTests()
        for native in [false,true] {
            let bilingual = OxfordDictionary(disabled: !native,fixtures: ["方便":"方便 fāngbiàn adjective convenient"])
            let model = WordDetailModel(term: "commit",dictionary: dictionary,bilingual: bilingual,english: OxfordDictionary(disabled: !native,identifier: OxfordDictionary.englishIdentifier,fixtures: UITestDictionaryFixtures.english),thesaurus: OxfordDictionary(disabled: !native,identifier: OxfordDictionary.thesaurusIdentifier,fixtures: UITestDictionaryFixtures.thesaurus),wordnet: wordnet,cedict: cedict,engine: DeepSeekEngine(transport: MockNetwork(MockNetwork.good)),cache: nil,keyProvider: { "" })
            model.start(); try await helper.waitFor { model.offlineRevision == 1 }
            XCTAssertFalse(model.english.isEmpty); XCTAssertFalse(model.synonyms.isEmpty)
            XCTAssertEqual(model.englishUsesWordNet,!native); XCTAssertEqual(model.synonymsUseWordNet,!native)
            model.cancel()
            let chinese = WordDetailModel(term: "方便",dictionary: dictionary,bilingual: bilingual,english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),wordnet: wordnet,cedict: cedict,engine: DeepSeekEngine(transport: MockNetwork(MockNetwork.good)),cache: nil,keyProvider: { "" })
            chinese.start(); try await helper.waitFor { chinese.offlineRevision == 1 }
            XCTAssertEqual(chinese.usesCEDICT,!native)
            if !native { XCTAssertEqual(chinese.cedictEntries.first?.pinyin,"fāngbiàn") }
            chinese.cancel()
        }
    }
    #endif
    func testCcedictQueryCanOpenDetailAndBackWithoutChangingReverseRanking() async throws {
        let (wordnet,cedict,root) = try resources(),helper = DetailTests()
        let db = try SQLiteDatabase(path: root.appendingPathComponent("open-cedict.sqlite").path)
        try db.exec("INSERT INTO entries VALUES ('合成甲乙','合成甲乙','he2 cheng2 jia3 yi3','[\"synthetic entry\"]')")
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(disabled: true),deepSeek: DeepSeekEngine(transport: MockNetwork(MockNetwork.good)),wordnet: wordnet,cedict: cedict,keyProvider: { "" })
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(),deepSeek: DeepSeekEngine(transport: MockNetwork(MockNetwork.good)),wordnet: wordnet,cedict: cedict,keyProvider: { "" })
        #endif
        model.text = "合成甲乙"; model.changed()
        try await helper.waitFor { !model.cedictEntries.isEmpty }
        XCTAssertTrue(model.chineseCandidates.isEmpty); model.confirm()
        try await helper.waitFor { model.detail?.usesCEDICT == true }
        XCTAssertTrue(model.back()); XCTAssertEqual(model.cedictEntries.first?.pinyin,"héchéngjiǎyǐ")
        model.text = "方便"; model.changed(); model.text = "commit"; model.changed()
        try await helper.waitFor { model.result.entries.first?.word == "commit" }
        XCTAssertTrue(model.cedictEntries.isEmpty); model.hide()
    }
    func testOnlyCollectedWholeGlossesBecomeLocalButtons() {
        XCTAssertEqual(CEDICTView.target("to (be) convenient",collected: ["convenient"]),"convenient")
        XCTAssertNil(CEDICTView.target("convenient, unknownzz.",collected: ["convenient"]))
        XCTAssertNil(CEDICTView.target("to make things",collected: ["make","things"]))
        XCTAssertEqual(CEDICTView.target("to give up",collected: ["give up"]),"give up")
    }
    func testWrongResourceSchemaReturnsNoResults() async throws {
        let (_,_,root) = try resources()
        let path = root.appendingPathComponent("open-wordnet.sqlite").path
        try SQLiteDatabase(path: path).exec("PRAGMA user_version=0")
        let dictionary = WordNetDictionary(path: path)
        let values = await dictionary.definitions("commit"); XCTAssertTrue(values.isEmpty)
    }
}

#if !APP_STORE
private final class ResourceReadyFlag: @unchecked Sendable {
    private let lock = NSLock(); private var ready = false
    func set(_ value: Bool) { lock.lock(); ready = value; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return ready }
}
@MainActor private final class GuideTestClock { var now: TimeInterval = 0 }
@MainActor final class DictionaryGuideTests: XCTestCase {
    private var allReady: [SystemDictionaryKind:SystemDictionaryReadiness] { Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,.available) }) }
    func testDisabledDownloadingAndAvailableAreDistinctFromMissingWord() async throws {
        let disabled = OxfordDictionary(disabled: true)
        let waiting = OxfordDictionary(fixtures: [:])
        let available = OxfordDictionary(fixtures: UITestDictionaryFixtures.bilingual)
        let a = await disabled.readiness(),b = await waiting.readiness(),c = await available.readiness()
        XCTAssertEqual(a,.disabled); XCTAssertEqual(b,.downloading); XCTAssertEqual(c,.available)
        let missing = await available.definition("notcollectedzz"),stillAvailable = await available.readiness()
        XCTAssertNil(missing); XCTAssertEqual(stillAvailable,.available)
        let loads = await available.loadCount; XCTAssertEqual(loads,1)
    }
    func testDownloadCompletionWithUnchangedEnabledPreferencesUpdatesRevision() async {
        let flag = ResourceReadyFlag(),status = SystemDictionaryStatus { SystemDictionaryKind.allCases.map(\.identifier) }
        let dictionaries = SystemDictionaryKind.allCases.map { OxfordDictionary(identifier: $0.identifier,fixtures: [:],availability: status,readinessProbe: { flag.get() }) }
        let availability = DictionaryAvailability(status: status,bilingual: dictionaries[0],english: dictionaries[1],thesaurus: dictionaries[2])
        let first = await availability.refresh(),preferenceRevision = status.revision,revision = availability.revision
        XCTAssertTrue(first.values.allSatisfy { $0 == .downloading })
        flag.set(true); let second = await availability.refresh()
        XCTAssertTrue(second.values.allSatisfy { $0 == .available }); XCTAssertEqual(status.revision,preferenceRevision); XCTAssertEqual(availability.revision,revision+1)
        await availability.refresh(); XCTAssertEqual(availability.revision,revision+1)
    }
    func testGuideRefreshIntervalAndClosesAtTwoSecondsAfterAllReady() async throws {
        let clock = GuideTestClock(),helper = DetailTests(); var calls = 0,closed = 0
        let ready = allReady
        let model = DictionaryGuideModel(clock: { clock.now },automatic: false) { calls += 1; return ready }
        model.closed = { closed += 1 }; model.start()
        try await helper.waitFor { model.completed }; XCTAssertEqual(calls,1)
        clock.now = 1.49; model.tick(); XCTAssertEqual(calls,1)
        clock.now = 1.5; model.tick(); try await helper.waitFor { calls == 2 }
        clock.now = 1.99; model.tick(); XCTAssertTrue(model.showing)
        clock.now = 2; model.tick(); XCTAssertFalse(model.showing); XCTAssertEqual(closed,1)
        clock.now = 100; model.tick(); XCTAssertEqual(calls,2)
    }
    func testGuideStateRegressionCancelsClosingAndManualDismissStopsPolling() async throws {
        let clock = GuideTestClock(),helper = DetailTests(); var states = allReady,calls = 0
        let model = DictionaryGuideModel(clock: { clock.now },automatic: false) { calls += 1; return states }
        model.start(); try await helper.waitFor { model.completed }
        states[.bilingual] = .downloading; clock.now = 1.5; model.tick()
        try await helper.waitFor { !model.completed }
        clock.now = 2; model.tick(); XCTAssertTrue(model.showing)
        model.dismiss(); let count = calls
        clock.now = 20; model.tick(); XCTAssertEqual(calls,count); XCTAssertFalse(model.showing)
    }
    func testClosedGuideRejectsLateRefreshAndDoesNotScheduleMoreWork() async throws {
        let helper = DetailTests(); var continuation: CheckedContinuation<[SystemDictionaryKind:SystemDictionaryReadiness],Never>?
        let model = DictionaryGuideModel(automatic: false) { await withCheckedContinuation { continuation = $0 } }
        model.start(); try await helper.waitFor { continuation != nil }; model.stop()
        continuation?.resume(returning: allReady)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(model.showing); XCTAssertFalse(model.completed); XCTAssertTrue(model.states.isEmpty)
    }
    func testRecommendationMigrationBothChoicesAndReadyOrTestModeSuppression() throws {
        let path = URL(fileURLWithPath: try testDatabasePath()).deletingLastPathComponent().appendingPathComponent("panel-preferences.plist")
        try PropertyListSerialization.data(fromPropertyList: ["selectionEnabled":true,"pinned":true],format: .binary,options: 0).write(to: path)
        let preferences = PanelPreferences(store: PanelPreferenceFile(url: path))
        XCTAssertTrue(preferences.values.selectionEnabled); XCTAssertTrue(preferences.values.pinned); XCTAssertFalse(preferences.values.oxfordGuideHandled)
        var states = allReady; states[.bilingual] = .disabled
        XCTAssertTrue(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: states,handled: false))
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .result,allowed: true,states: states,handled: false))
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: false,states: states,handled: false))
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: allReady,handled: false))
        preferences.dismissDictionaryRecommendation()
        let reloaded = PanelPreferences(store: PanelPreferenceFile(url: path))
        XCTAssertTrue(reloaded.values.oxfordGuideHandled); XCTAssertTrue(reloaded.values.pinned); XCTAssertTrue(reloaded.values.selectionEnabled)
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: states,handled: reloaded.values.oxfordGuideHandled))
    }
    func testResourceReadinessRevisionSurvivesDetailHideAndReopen() async throws {
        let flag = ResourceReadyFlag(),status = SystemDictionaryStatus { SystemDictionaryKind.allCases.map(\.identifier) }
        let bilingual = OxfordDictionary(fixtures: UITestDictionaryFixtures.bilingual,availability: status,readinessProbe: { flag.get() })
        let english = OxfordDictionary(identifier: OxfordDictionary.englishIdentifier,fixtures: UITestDictionaryFixtures.english,availability: status,readinessProbe: { flag.get() })
        let thesaurus = OxfordDictionary(identifier: OxfordDictionary.thesaurusIdentifier,fixtures: UITestDictionaryFixtures.thesaurus,availability: status,readinessProbe: { flag.get() })
        let availability = DictionaryAvailability(status: status,bilingual: bilingual,english: english,thesaurus: thesaurus)
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: bilingual,deepSeek: DeepSeekEngine(transport: MockNetwork(MockNetwork.good)),english: english,thesaurus: thesaurus,dictionaryStatus: status,availability: availability,keyProvider: { "" })
        availability.changed = { [weak model] in model?.dictionaryAvailabilityChanged() }
        defer { model.hide() }
        let helper = DetailTests()
        model.text = "commit"; model.changed(); model.shown()
        try await helper.waitFor { model.missingDictionaries.count == 3 && !model.result.isEmpty }
        let preferenceRevision = status.revision
        model.confirm(); try await helper.waitFor { model.detail?.offlineRevision == 1 }
        flag.set(true); await availability.refresh()
        try await helper.waitFor { model.allDictionariesAvailable && model.detail?.missingDictionaries.isEmpty == true }
        XCTAssertEqual(status.revision,preferenceRevision)
        model.hide(); model.shown()
        try await helper.waitFor { model.detail == nil && model.missingDictionaries.isEmpty }
        let count = await bilingual.loadCount; XCTAssertEqual(count,1)
    }
}
#endif
