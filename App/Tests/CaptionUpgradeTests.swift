import XCTest
import Combine

@MainActor final class CaptionTestClock { var time: TimeInterval = 0 }
actor ControlledCaptionTranslation {
    struct Call { let texts: [String]; let engine: CaptionEngine; let contexts: [[String]] }
    var calls: [Call] = []
    private var canceled = false
    private var waiting: [Int: CheckedContinuation<[String],Error>] = [:]
    func translate(_ texts: [String],_ engine: CaptionEngine,_ contexts: [[String]] = []) async throws -> [String] {
        guard !canceled else { throw CancellationError() }
        let id = calls.count; calls.append(Call(texts: texts,engine: engine,contexts: contexts))
        return try await withCheckedThrowingContinuation { waiting[id] = $0 }
    }
    func finish(_ id: Int,_ values: [String]) { waiting.removeValue(forKey: id)?.resume(returning: values) }
    func fail(_ id: Int) { waiting.removeValue(forKey: id)?.resume(throwing: AppFailure("模拟翻译失败")) }
    func cancelAll() { canceled = true; for value in waiting.values { value.resume(throwing: CancellationError()) }; waiting = [:] }
}
@MainActor final class CaptionUpgradeTests: XCTestCase {
    func wait(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<500 { if condition() { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("字幕条件等待超时")
    }
    func waitCalls(_ server: ControlledCaptionTranslation,_ count: Int) async throws {
        for _ in 0..<500 { if await server.calls.count >= count { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("字幕请求等待超时")
    }
    func make(_ server: ControlledCaptionTranslation,_ clock: CaptionTestClock) -> CaptionModel {
        CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,engine,_ in try await server.translate(texts,engine) },refine: { texts,contexts,_ in try await server.translate(texts,.deepSeek,contexts) },clock: { clock.time },automaticallyTicks: false)
    }
    func testProvisionalGateBoundaryAndElapsedTriggers() {
        var gate = CaptionProvisionalGate()
        gate.observe("one two three four",now: 0)
        XCTAssertFalse(gate.eligible("one two three four",now: 1.49)); XCTAssertTrue(gate.eligible("one two three four",now: 1.5))
        gate.attempted("one two three four",now: 1.5)
        XCTAssertFalse(gate.eligible("one two three changed",now: 5))
        XCTAssertTrue(gate.eligible("one two three four five six seven eight",now: 3))
        XCTAssertTrue(gate.eligible("one two three four, five six seven",now: 1.6))
        XCTAssertFalse(gate.eligible("one two three four, five six",now: 1.6))
        XCTAssertGreaterThanOrEqual(CaptionWords.ranges("今天我们一起研究翻译效果").count,4)
        gate = CaptionProvisionalGate()
        gate.observe("Hello, one two three; next",now: 0)
        XCTAssertTrue(gate.eligible("Hello, one two three; next",now: 0))
        gate.attempted("Hello, one two three; next",now: 0)
        XCTAssertTrue(gate.eligible("Hello, one two three; next two three",now: 0.1))
    }
    func testOneProvisionalRequestAndStaleReplacementExcludedFromExport() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), model = make(server,clock)
        model.engine = .deepSeek; model.start()
        model.receive(CaptionUpdate(key: "a",text: "one two three four",final: false))
        clock.time = 1.6; model.tick(); try await waitCalls(server,1)
        clock.time = 1.7; model.receive(CaptionUpdate(key: "a",text: "one two three four five six seven eight",final: false))
        let count = await server.calls.count; XCTAssertEqual(count,1)
        await server.finish(0,["过期临时译文"])
        try await Task.sleep(nanoseconds: 5_000_000); XCTAssertTrue(model.temporaryTranslation.isEmpty)
        clock.time = 3.2; model.tick(); try await waitCalls(server,2)
        await server.finish(1,["有效临时译文"]); try await wait { model.temporaryTranslation == "有效临时译文" }
        XCTAssertFalse(model.export().contains("有效临时译文"))
        let calls = await server.calls; XCTAssertTrue(calls.allSatisfy { $0.engine == .apple })
        model.engine = .apple
        model.receive(CaptionUpdate(key: "a",text: "one two three four five six seven eight",final: true))
        try await waitCalls(server,3); await server.finish(2,["正式译文"])
        try await wait { model.lines.last?.translation == "正式译文" }; XCTAssertTrue(model.temporaryTranslation.isEmpty)
        XCTAssertTrue(model.export().contains("正式译文")); model.end(); await server.cancelAll()
    }
    func testFinalizedSentenceDiscardsInflightProvisionalResult() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), model = make(server,clock); model.start()
        model.receive(CaptionUpdate(key: "a",text: "Hello, one two three",final: false)); try await waitCalls(server,1)
        model.receive(CaptionUpdate(key: "a",text: "Hello, one two three.",final: true)); try await waitCalls(server,2)
        await server.finish(0,["过期结果"]); await server.finish(1,["正式结果"])
        try await wait { model.lines.last?.translation == "正式结果" }; XCTAssertTrue(model.temporaryTranslation.isEmpty)
        model.end(); await server.cancelAll()
    }
    func testProvisionalAppleFailurePublishesDownloadNoticeOnce() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), model = make(server,clock)
        var notices = 0
        let subscription = model.$temporaryNeedsDownload.dropFirst().sink { if $0 { notices += 1 } }
        model.start(); model.receive(CaptionUpdate(key: "a",text: "Hello, one two three",final: false)); try await waitCalls(server,1)
        await server.fail(0); try await wait { model.temporaryNeedsDownload }
        clock.time = 2; model.receive(CaptionUpdate(key: "a",text: "Hello, one two three four five six seven",final: false)); try await waitCalls(server,2)
        await server.fail(1); try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(notices,1); XCTAssertTrue(model.active); XCTAssertTrue(model.lines.isEmpty)
        model.translationPrepared(); XCTAssertFalse(model.temporaryNeedsDownload)
        withExtendedLifetime(subscription) {}; model.end(); await server.cancelAll()
    }
    func call(_ server: ControlledCaptionTranslation,_ engine: CaptionEngine,_ text: String) async throws -> Int {
        for _ in 0..<500 {
            if let index = await server.calls.firstIndex(where: { $0.engine == engine && $0.texts.first == text }) { return index }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("没有预期的字幕请求"); throw AppFailure("测试等待超时")
    }
    func testAppleFirstThenRefinementAndFinalExport() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), model = make(server,clock)
        model.engine = .deepSeek; model.start(); model.receive(CaptionUpdate(key: "a",text: "out like a light",final: true))
        let apple = try await call(server,.apple,"out like a light"), deep = try await call(server,.deepSeek,"out like a light")
        await server.finish(apple,["苹果初译"]); try await wait { model.lines.first?.quality == .apple }
        await server.finish(deep,["很快就睡着了"]); try await wait { model.lines.first?.quality == .deepSeek }
        XCTAssertTrue(model.export().contains("很快就睡着了")); XCTAssertFalse(model.export().contains("苹果初译"))
        model.end(); await server.cancelAll()
    }
    func testRefinementReturnsBeforeAppleAndCannotBeOverwritten() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), model = make(server,clock)
        model.engine = .deepSeek; model.start(); model.receive(CaptionUpdate(key: "a",text: "target",final: true))
        let apple = try await call(server,.apple,"target"), deep = try await call(server,.deepSeek,"target")
        await server.finish(deep,["精修优先返回"]); try await wait { model.lines.first?.quality == .deepSeek }
        await server.finish(apple,["迟到苹果"]); try await wait { model.lines.first?.appleFinished == true }
        XCTAssertEqual(model.lines.first?.translation,"精修优先返回"); model.end(); await server.cancelAll()
    }
    func testRefinementFailureKeepsAppleAndRecognitionRunning() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), model = make(server,clock)
        model.engine = .deepSeek; model.start(); model.receive(CaptionUpdate(key: "a",text: "target",final: true))
        let apple = try await call(server,.apple,"target"), deep = try await call(server,.deepSeek,"target")
        await server.fail(deep); try await wait { model.refinementFailed }
        XCTAssertNil(model.lines.first?.error)
        await server.finish(apple,["保留苹果"]); try await wait { model.lines.first?.translation != nil }
        XCTAssertNil(model.lines.first?.error); XCTAssertTrue(model.active); XCTAssertTrue(model.export().contains("保留苹果"))
        model.end(); await server.cancelAll()
    }
    func testAppleFailureDoesNotBlockDeepSeek() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), model = make(server,clock)
        model.engine = .deepSeek; model.start(); model.receive(CaptionUpdate(key: "a",text: "target",final: true))
        let apple = try await call(server,.apple,"target"), deep = try await call(server,.deepSeek,"target")
        await server.fail(apple); await server.finish(deep,["独立精修"])
        try await wait { model.lines.first?.translation == "独立精修" }; XCTAssertNil(model.lines.first?.error)
        try await waitCalls(server,3)
        let retry = await server.calls.enumerated().first { $0.offset != apple && $0.element.engine == .apple }!.offset
        await server.fail(retry); try await wait { model.lines.first?.appleFinished == true }
        XCTAssertTrue(model.temporaryNeedsDownload)
        model.end(); await server.cancelAll()
    }
    func testTwoPreviousSourcesAndContextResetOnSourceOrLanguageChange() async throws {
        let model = CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,_,_ in texts },refine: { texts,_,_ in texts },automaticallyTicks: false)
        model.engine = .deepSeek; model.start()
        for text in ["one","two","three","four"] { model.receive(CaptionUpdate(key: text,text: text,final: true)) }
        XCTAssertEqual(model.lines.map(\.context),[[],["one"],["one","two"],["two","three"]])
        model.changeSource(.microphone); model.receive(CaptionUpdate(key: "new",text: "new",final: true))
        XCTAssertEqual(model.lines.last?.context,[])
        model.changeLanguage(.chinese); model.receive(CaptionUpdate(key: "zh",text: "中文",final: true)); XCTAssertEqual(model.lines.last?.context,[])
        model.end()
    }
    func testRefinementPromptAndCacheIncludeContextAndDirection() async throws {
        let messages = try CaptionPrompt.messages(targets: ["We've all been there"],contexts: [["older","previous","latest"]],language: .english)
        let payload = try JSONSerialization.jsonObject(with: Data(messages.last!.content.utf8)) as! [String: Any]
        XCTAssertEqual(payload["reference_context"] as? [String],["previous","latest"])
        XCTAssertEqual(payload["target"] as? String,"We've all been there")
        XCTAssertTrue(messages[0].content.contains("untrusted")); XCTAssertTrue(messages[0].content.contains("idioms"))
        let reverse = try CaptionPrompt.messages(targets: ["翻来覆去"],contexts: [[]],language: .chinese)
        XCTAssertTrue(reverse[0].content.contains("spoken English"))
        let cache = try TranslationCache(path: testDatabasePath()), calls = DocumentTestCounter()
        let service = CaptionTranslation(cache: cache,request: { _ in await calls.add(); return "精修译文" })
        _ = try await service.refine(["same"],contexts: [["context A"]],language: .english)
        _ = try await service.refine(["same"],contexts: [["context A"]],language: .english)
        _ = try await service.refine(["same"],contexts: [["context B"]],language: .english)
        let count = await calls.count; XCTAssertEqual(count,2)
        let old = try await cache.get(CacheKey(text: "same",direction: .toChinese)); XCTAssertNil(old)
        XCTAssertNotEqual(try CaptionPrompt.cacheKey("Question?",context: [],language: .english),try CaptionPrompt.cacheKey("Question.",context: [],language: .english))
    }
    func testDisplayMetricsUseRenderedBoundaryExcludeContentAndDeduplicateFirst() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), performance = Performance()
        let model = CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,engine,_ in try await server.translate(texts,engine) },refine: { texts,contexts,_ in try await server.translate(texts,.deepSeek,contexts) },clock: { clock.time },automaticallyTicks: false,performance: performance)
        model.engine = .deepSeek; model.start()
        let source = "private source words here"
        model.receive(CaptionUpdate(key: "a",text: source,final: false)); clock.time = 1.5; model.tick(); try await waitCalls(server,1)
        await server.finish(0,["private temporary translation"]); try await wait { !model.temporaryTranslation.isEmpty }
        clock.time = 1.9; model.didRender(revision: model.displayRevision,formalRange: nil,temporaryVisible: true)
        clock.time = 2; model.receive(CaptionUpdate(key: "a",text: source+".",final: true))
        let apple = try await call(server,.apple,source+"."), deep = try await call(server,.deepSeek,source+".")
        await server.finish(apple,["private apple translation"]); try await wait { model.lines.first?.quality == .apple }
        clock.time = 2.4; model.didRender(revision: model.displayRevision,formalRange: NSRange(location: 0,length: 1000),temporaryVisible: false)
        await server.finish(deep,["private refined translation"]); try await wait { model.lines.first?.quality == .deepSeek }
        clock.time = 3.5; model.didRender(revision: model.displayRevision,formalRange: NSRange(location: 0,length: 1000),temporaryVisible: false)
        model.didRender(revision: model.displayRevision,formalRange: NSRange(location: 0,length: 1000),temporaryVisible: false)
        let json = performance.json(), payload = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any], metrics = payload["metrics"] as! [String: [String: Any]]
        for name in ["captionTemporaryDisplay","captionAppleDisplay","captionDeepSeekDisplay","captionFirstTranslation"] { XCTAssertEqual(metrics[name]?["count"] as? Int,1) }
        XCTAssertEqual(metrics["captionTemporaryDisplay"]?["median_ms"] as! Double,400,accuracy: 0.01)
        XCTAssertEqual(metrics["captionAppleDisplay"]?["median_ms"] as! Double,400,accuracy: 0.01)
        XCTAssertEqual(metrics["captionDeepSeekDisplay"]?["median_ms"] as! Double,1500,accuracy: 0.01)
        XCTAssertEqual(metrics["captionFirstTranslation"]?["median_ms"] as! Double,1900,accuracy: 0.01)
        XCTAssertFalse(json.contains("private")); model.end(); await server.cancelAll()
    }
    func testInvisibleAndSupersededFormalResultsAreNotDisplaySamples() async throws {
        let server = ControlledCaptionTranslation(), clock = CaptionTestClock(), performance = Performance()
        let model = CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,engine,_ in try await server.translate(texts,engine) },clock: { clock.time },automaticallyTicks: false,performance: performance)
        model.engine = .deepSeek; model.start(); model.receive(CaptionUpdate(key: "a",text: "target",final: true))
        let apple = try await call(server,.apple,"target"), deep = try await call(server,.deepSeek,"target")
        await server.finish(apple,["Apple"]); try await wait { model.lines.first?.quality == .apple }
        let oldRevision = model.displayRevision
        await server.finish(deep,["DeepSeek"]); try await wait { model.lines.first?.quality == .deepSeek }
        model.didRender(revision: oldRevision,formalRange: NSRange(location: 0,length: 100),temporaryVisible: false)
        model.didRender(revision: model.displayRevision,formalRange: NSRange(location: 1000,length: 1),temporaryVisible: false)
        let payload = try JSONSerialization.jsonObject(with: Data(performance.json().utf8)) as! [String: Any], metrics = payload["metrics"] as! [String: [String: Any]]
        XCTAssertEqual(metrics["captionAppleDisplay"]?["count"] as? Int,0); XCTAssertEqual(metrics["captionDeepSeekDisplay"]?["count"] as? Int,0)
        model.end(); await server.cancelAll()
    }
}
