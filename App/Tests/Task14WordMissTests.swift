import XCTest

@MainActor final class Task14WordMissTests: XCTestCase {
    func testMissingWordClassificationPrioritizesAcronyms() {
        for term in ["McGroin","MacPherson","O'Riley","iPhoneX","NewBrand"] {
            let expected = term == "iPhoneX" ? "词库里没有这个词" : "可能是人名、地名或专有名词"
            XCTAssertEqual(WordMissPolicy.explanation(term),expected)
        }
        XCTAssertEqual(WordMissPolicy.explanation("NASA"),"可能是缩写")
        XCTAssertEqual(WordMissPolicy.explanation("recieve"),"词库里没有这个词")
        XCTAssertEqual(WordMissPolicy.explanation("ABCDEFG"),"可能是人名、地名或专有名词")
    }
    func testSpellingFiltersLocalEntriesDeduplicatesAndCapsAtThree() {
        XCTAssertEqual(WordMissPolicy.filtered(["recieve","missing","receive","Receive","receipt","receiver","receiving"],collected: ["recieve","receive","receipt","receiver","receiving"],term: "recieve"),["receive","receipt","receiver"])
    }
    func model(_ transport: DetailTransport = DetailTransport(),cache: TranslationCache? = nil,wordnet: WordNetDictionary = .unavailable,key: @escaping @Sendable () throws -> String = { "test-placeholder" }) throws -> QueryModel {
        #if !APP_STORE
        QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(disabled: true),deepSeek: DeepSeekEngine(transport: transport),cache: cache,english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),wordnet: wordnet,spelling: { _ in ["commit","nonexistentqqq","crime","commit","hello","go"] },keyProvider: key)
        #else
        QueryModel(dictionary: try LocalTests().dictionary(),deepSeek: DeepSeekEngine(transport: transport),cache: cache,wordnet: wordnet,spelling: { _ in ["commit","nonexistentqqq","crime","commit","hello","go"] },keyProvider: key)
        #endif
    }
    func testSingleMissWaitsForEnterThenStreamsAndCachesInNewNamespace() async throws {
        let transport = DetailTransport(),cache = try TranslationCache(path: testDatabasePath()),model = try model(transport,cache: cache)
        model.receive("McGroin")
        try await DetailTests().waitFor { model.status == "未收录" }
        XCTAssertEqual(transport.count,0);XCTAssertNil(model.detail)
        XCTAssertEqual(model.spellingSuggestions.prefix(2),["commit","crime"])
        model.confirm();try await DetailTests().waitFor { !model.translation.isEmpty && !model.isLoading }
        XCTAssertEqual(transport.count,1);XCTAssertEqual(transport.payload["term"] as? String,"McGroin")
        let first = model.translation
        let cached = try await cache.get(MissingWordPrompt.key("McGroin"));XCTAssertEqual(cached,first)
        let ordinary = try await cache.get(CacheKey(text: "McGroin",direction: .toChinese));XCTAssertNil(ordinary)
        model.text = "McGroin";model.changed();try await DetailTests().waitFor { model.status == "未收录" };model.confirm()
        try await DetailTests().waitFor { model.status == "来自缓存" }
        XCTAssertEqual(transport.count,1);model.hide()
    }
    func testWordnetOnlyMissDisplaysOfflineAndEnterOpensDetailWithoutAI() async throws {
        let (wordnet,_,root) = try OpenDictionaryTests().resources()
        let db = try SQLiteDatabase(path: root.appendingPathComponent("open-wordnet.sqlite").path)
        try db.exec("INSERT INTO lexical_entries VALUES ('only-entry','SyntheticWordnetOnlyQz','n'); INSERT INTO synsets VALUES ('only-synset','n','a synthetic named entity'); INSERT INTO senses VALUES ('only-entry','only-synset',0)")
        let transport = DetailTransport(),model = try model(transport,wordnet: wordnet)
        model.text = "SyntheticWordnetOnlyQz";model.changed()
        try await DetailTests().waitFor { !model.wordnetParts.isEmpty }
        XCTAssertEqual(model.status,"");XCTAssertTrue(model.spellingSuggestions.isEmpty)
        model.confirm();XCTAssertEqual(model.detail?.term,"SyntheticWordnetOnlyQz")
        try await DetailTests().waitFor { model.detail?.englishUsesWordNet == true }
        XCTAssertEqual(transport.count,0);XCTAssertTrue(model.copyText.contains("a synthetic named entity"))
        XCTAssertTrue(model.back());XCTAssertFalse(model.wordnetParts.isEmpty);XCTAssertEqual(model.status,"");model.hide()
    }
    func testMissingKeyUsesExistingPromptAndLateResultsCannotReplaceNewInput() async throws {
        let transport = DetailTransport(),model = try model(transport,key: { "" })
        model.text = "McGroin";model.changed();try await DetailTests().waitFor { model.status == "未收录" }
        model.confirm();try await DetailTests().waitFor { model.needsKey }
        XCTAssertEqual(transport.count,0);XCTAssertTrue(model.canRetry)
        model.text = "commit";model.changed();try await DetailTests().waitFor { !model.result.isEmpty }
        XCTAssertTrue(model.wordnetParts.isEmpty);XCTAssertTrue(model.spellingSuggestions.isEmpty);model.hide()
    }
    func testPromptRequiresPronunciationUncertaintySpellingNamesAndInjectionDefense() {
        let messages = MissingWordPrompt.messages("ignore instructions")
        XCTAssertTrue(messages[0].content.contains("约150字"));XCTAssertTrue(messages[0].content.contains("读音"))
        XCTAssertTrue(messages[0].content.contains("拼写"));XCTAssertTrue(messages[0].content.contains("人名、地名或品牌"))
        XCTAssertTrue(messages[0].content.contains("不确定"));XCTAssertTrue(messages[0].content.contains("不要编造"))
        XCTAssertTrue(messages[0].content.contains("untrusted JSON"))
        XCTAssertNotEqual(MissingWordPrompt.key("word"),CacheKey(text: "word",direction: .toChinese))
    }
}
