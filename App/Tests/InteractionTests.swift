import XCTest
import Foundation

@MainActor final class InteractionTests: XCTestCase {
    func testOCRSourceAppearsOnlyInEditorAndKeepsTranslationAndCacheInput() async throws {
        let mock = MockNetwork(MockNetwork.good), cache = try TranslationCache(path: testDatabasePath())
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/ecdict.sqlite").path),oxford: OxfordDictionary(disabled: true),deepSeek: DeepSeekEngine(transport: mock),cache: cache,keyProvider: { "test-placeholder" })
        #else
        let model = QueryModel(dictionary: try LocalDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/ecdict.sqlite").path),deepSeek: DeepSeekEngine(transport: mock),cache: cache,keyProvider: { "test-placeholder" })
        #endif
        let source = "This screenshot contains a complete English sentence."
        model.receiveOCR(source)
        XCTAssertEqual(model.searchFieldText,""); XCTAssertEqual(model.ocrOriginal,source); XCTAssertEqual(model.text,source)
        try await waitFor { !model.isLoading }
        let cached = try await cache.get(CacheKey(text: source,direction: .toChinese))
        XCTAssertEqual(cached,"苹果很好"); XCTAssertEqual(mock.requestCount,1)
        let edited = "This edited screenshot contains another complete sentence."
        model.editOCR(edited)
        XCTAssertEqual(model.searchFieldText,""); XCTAssertEqual(model.text,edited); XCTAssertEqual(model.ocrOriginal,edited)
        XCTAssertEqual(mock.requestCount,1)
        model.retranslateOCR(); try await waitFor { !model.isLoading }
        XCTAssertEqual(mock.requestCount,2)
        model.receive("apple"); XCTAssertEqual(model.searchFieldText,"apple"); XCTAssertNil(model.ocrOriginal)
        model.hide()
    }
    func waitFor(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<200 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("condition did not become true"); throw AppFailure("等待测试条件超时")
    }
    func waitForHistory(_ store: UserStore,count: Int) async throws -> [HistoryRecord] {
        var records: [HistoryRecord] = []
        for _ in 0..<200 {
            records = try await store.history()
            if records.count >= count { return records }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return records
    }
    func testChatMessagesOnlyIncludeCompletedTurns() {
        var first = ChatTurn(user: "hello"); first.assistant = "你好"; first.complete = true
        var stopped = ChatTurn(user: "stopped"); stopped.assistant = "partial"
        let messages = ChatMessages.assemble(completed: [first, stopped], user: "next")
        XCTAssertEqual(messages.map(\.role), ["system","user","assistant","user"])
        XCTAssertEqual(messages.map(\.content).suffix(3), ["hello","你好","next"])
    }
    func testChatStreaming() async throws {
        let model = ChatModel(engine: DeepSeekEngine(transport: MockNetwork(MockNetwork.good)), keyProvider: { "test-placeholder" })
        model.draft = "你好"; model.send(); try await waitFor { !model.isLoading }
        XCTAssertEqual(model.turns.first?.assistant, "苹果很好"); XCTAssertTrue(model.turns.first?.complete ?? false)
        model.draft = "下一轮"; model.send(); try await waitFor { !model.isLoading }
        XCTAssertEqual(model.turns.count, 2); XCTAssertTrue(model.errorMessage.isEmpty)
    }
    func testChatStopCancelsAndKeepsIncompleteTurn() async throws {
        let mock = MockNetwork([.response(200, "text/event-stream"), .data(Data(MockNetwork.content("部分").utf8))], hold: true)
        let model = ChatModel(engine: DeepSeekEngine(transport: mock), keyProvider: { "test-placeholder" })
        model.draft = "question"; model.send(); try await waitFor { model.turns.first?.assistant == "部分" }
        model.stop(); try await waitFor { mock.didTerminate }
        XCTAssertFalse(model.isLoading); XCTAssertFalse(model.turns[0].complete)
    }
    func testManualSentenceWaitsForEnterAndHideCancels() async throws {
        let mock = MockNetwork([.response(200,"text/event-stream")], hold: true)
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(), oxford: OxfordDictionary(disabled: true), deepSeek: DeepSeekEngine(transport: mock), keyProvider: { "test-placeholder" })
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(), deepSeek: DeepSeekEngine(transport: mock), keyProvider: { "test-placeholder" })
        #endif
        model.text = "This is a sentence with several words"; model.changed()
        try await Task.sleep(nanoseconds: 20_000_000); XCTAssertEqual(mock.requestCount, 0)
        model.submit(); try await waitFor { mock.requestCount == 1 }
        model.hide(); try await waitFor { mock.didTerminate }; XCTAssertFalse(model.isLoading)
    }
    func testInputChangeDiscardsOldStreamAndAutomaticSelectionStarts() async throws {
        let mock = MockNetwork([.response(200,"text/event-stream"), .data(Data(MockNetwork.content("旧结果").utf8))], hold: true)
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(), oxford: OxfordDictionary(disabled: true), deepSeek: DeepSeekEngine(transport: mock), keyProvider: { "test-placeholder" })
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(), deepSeek: DeepSeekEngine(transport: mock), keyProvider: { "test-placeholder" })
        #endif
        model.receive("This is a sentence with several words")
        try await waitFor { model.translation == "旧结果" }
        model.text = "duplicate"; model.changed(); try await waitFor { !model.result.isEmpty }
        XCTAssertEqual(model.translation, ""); try await waitFor { mock.didTerminate }
        model.hide()
    }
    func testChineseOxfordMissWaitsForEnter() async throws {
        let mock = MockNetwork(MockNetwork.good)
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(), oxford: OxfordDictionary(disabled: true), deepSeek: DeepSeekEngine(transport: mock), keyProvider: { "test-placeholder" })
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(), deepSeek: DeepSeekEngine(transport: mock), keyProvider: { "test-placeholder" })
        #endif
        model.text = "新造词"; model.changed(); try await waitFor { model.status == "未收录" }
        XCTAssertTrue(model.chineseCandidates.isEmpty);XCTAssertTrue(model.cedictEntries.isEmpty)
        XCTAssertEqual(mock.requestCount, 0); model.submit(); try await waitFor { !model.translation.isEmpty && !model.isLoading }
        XCTAssertEqual(mock.requestCount, 1); model.hide()
    }
    func testCacheHitDisplaysWithoutNetwork() async throws {
        let cache = try TranslationCache(path: testDatabasePath())
        let text = "This is a sentence with several words"
        try await cache.put(CacheKey(text: text, direction: .toChinese), value: "缓存译文")
        let mock = MockNetwork(MockNetwork.good)
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(), oxford: OxfordDictionary(disabled: true), deepSeek: DeepSeekEngine(transport: mock), cache: cache, keyProvider: { "test-placeholder" })
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(), deepSeek: DeepSeekEngine(transport: mock), cache: cache, keyProvider: { "test-placeholder" })
        #endif
        model.receive(text); try await waitFor { model.translation == "缓存译文" && !model.isLoading }
        XCTAssertEqual(mock.requestCount, 0); XCTAssertEqual(model.status, "来自缓存"); model.hide()
    }
    func testCandidateEnterCountsAsSubmittedHistory() async throws {
        let store = try UserStore(path: testDatabasePath())
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(), oxford: OxfordDictionary(disabled: true), userStore: store)
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(), userStore: store)
        #endif
        model.text = "apple"; model.changed(); try await waitFor { model.candidates.contains("apple") }
        model.selectedCandidate = try XCTUnwrap(model.candidates.firstIndex(of: "apple"))
        XCTAssertTrue(model.chooseCandidate()); try await waitFor { model.result.entries.first?.word == "apple" }
        let records = try await waitForHistory(store,count: 1); XCTAssertEqual(records.first?.text, "apple"); model.hide()
    }
    func testDebouncedHistoryAndImmediateSubmit() async throws {
        let store = try UserStore(path: testDatabasePath())
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(), oxford: OxfordDictionary(disabled: true), userStore: store)
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(), userStore: store)
        #endif
        model.text = "app"; model.changed(); try await waitFor { !model.result.isEmpty }
        model.text = "apple"; model.changed(); try await waitFor { model.result.entries.first?.word == "apple" }
        let before = try await store.history(); XCTAssertTrue(before.isEmpty)
        try await Task.sleep(nanoseconds: 1_550_000_000)
        let stable = try await waitForHistory(store,count: 1); XCTAssertEqual(stable.map(\.text), ["apple"])
        model.text = "banana"; model.changed(); model.submit()
        try await waitFor { model.result.entries.first?.word == "banana" }
        let submitted = try await waitForHistory(store,count: 2); XCTAssertEqual(submitted.first?.text, "banana"); XCTAssertEqual(submitted.count, 2)
        model.hide()
    }
}
