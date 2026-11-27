import XCTest
import Foundation

@MainActor final class TextTranslationTests: XCTestCase {
    func waitFor(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<200 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("condition timed out"); throw AppFailure("测试等待超时")
    }
    func testTypingDoesNotRequestAndTranslationRecordsHistory() async throws {
        let mock = MockNetwork(MockNetwork.good), users = try UserStore(path: testDatabasePath()), cache = try TranslationCache(path: testDatabasePath())
        let model = TextTranslationModel(engine: DeepSeekEngine(transport: mock),cache: cache,users: users,keyProvider: { "test-placeholder" })
        model.input = "hello" // The translation page always translates, including a single word.
        try await Task.sleep(nanoseconds: 15_000_000); XCTAssertEqual(mock.requestCount,0)
        model.translate(); try await waitFor { !model.isLoading }
        for _ in 0..<100 { if try await users.history().count == 1 { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(model.output,"苹果很好"); XCTAssertEqual(mock.requestCount,1)
        let history = try await users.history(); XCTAssertEqual(history.map(\.text),["hello"]); XCTAssertEqual(history.first?.kind,"translation")
        let cached = try await cache.get(CacheKey(text: "hello",direction: .toChinese)); XCTAssertEqual(cached,"苹果很好")
    }
    func testStreamingAndStopDoNotCacheOrRecordPartialAnswer() async throws {
        let mock = MockNetwork([.response(200,"text/event-stream"),.data(Data(MockNetwork.content("部分译文").utf8))],hold: true)
        let users = try UserStore(path: testDatabasePath()), cache = try TranslationCache(path: testDatabasePath())
        let model = TextTranslationModel(engine: DeepSeekEngine(transport: mock),cache: cache,users: users,keyProvider: { "test-placeholder" })
        model.input = "some text"; model.translate(); try await waitFor { model.output == "部分译文" }
        XCTAssertTrue(model.isLoading); model.cancel(); try await waitFor { mock.didTerminate }
        XCTAssertFalse(model.isLoading)
        let history = try await users.history(), cached = try await cache.get(CacheKey(text: "some text",direction: .toChinese))
        XCTAssertTrue(history.isEmpty); XCTAssertNil(cached)
    }
    func testInputChangeCancelsAndClearsOldResult() async throws {
        let mock = MockNetwork([.response(200,"text/event-stream"),.data(Data(MockNetwork.content("旧译文").utf8))],hold: true)
        let model = TextTranslationModel(engine: DeepSeekEngine(transport: mock),cache: nil,users: nil,keyProvider: { "test-placeholder" })
        model.input = "old text"; model.translate(); try await waitFor { model.output == "旧译文" }
        model.input = "new text"; try await waitFor { mock.didTerminate }
        XCTAssertFalse(model.isLoading); XCTAssertEqual(model.output,"")
    }
    func testCacheHitUsesNoKeyAndNoNetworkButRecordsHistory() async throws {
        let mock = MockNetwork(MockNetwork.good), cache = try TranslationCache(path: testDatabasePath()), users = try UserStore(path: testDatabasePath())
        let text = "a cached sentence"
        try await cache.put(CacheKey(text: text,direction: .toChinese),value: "缓存译文")
        let model = TextTranslationModel(engine: DeepSeekEngine(transport: mock),cache: cache,users: users,keyProvider: { throw DeepSeekFailure.missingKey })
        model.input = text; model.translate(); try await waitFor { !model.isLoading }
        for _ in 0..<100 { if try await users.history().count == 1 { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(model.output,"缓存译文"); XCTAssertEqual(model.notice,"来自缓存"); XCTAssertEqual(mock.requestCount,0)
        let history = try await users.history(); XCTAssertEqual(history.first?.result,"缓存译文")
    }
    func testDisabledHistoryRespectedAndEmptyTextIgnored() async throws {
        let mock = MockNetwork(MockNetwork.good), users = try UserStore(path: testDatabasePath())
        try await users.setHistoryEnabled(false)
        let model = TextTranslationModel(engine: DeepSeekEngine(transport: mock),cache: nil,users: users,keyProvider: { "test-placeholder" })
        model.input = "  "; model.translate(); XCTAssertEqual(mock.requestCount,0)
        model.input = "hello"; model.translate(); try await waitFor { !model.isLoading }
        let history = try await users.history(); XCTAssertTrue(history.isEmpty)
    }
    func testMissingKeyAndHTTPErrorEndLoading() async throws {
        let model = TextTranslationModel(engine: DeepSeekEngine(transport: MockNetwork(MockNetwork.good)),cache: nil,users: nil,keyProvider: { "" })
        model.input = "text"; model.translate(); try await waitFor { !model.isLoading }
        XCTAssertTrue(model.needsKey); XCTAssertFalse(model.notice.isEmpty)
        let failure = TextTranslationModel(engine: DeepSeekEngine(transport: MockNetwork([.response(401,"application/json")])),cache: nil,users: nil,keyProvider: { "test-placeholder" })
        failure.input = "text"; failure.translate(); try await waitFor { !failure.isLoading }
        XCTAssertTrue(failure.notice.contains("401"))
    }
}
