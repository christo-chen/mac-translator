import XCTest

@MainActor final class CaptionRefinementTests: XCTestCase {
    let helper = CaptionUpgradeTests()
    func make(_ server: ControlledCaptionTranslation,_ clock: CaptionTestClock) -> CaptionModel {
        let model = helper.make(server,clock); model.engine = .deepSeek; model.start(); return model
    }
    func emit(_ model: CaptionModel,_ text: String) { model.receive(CaptionUpdate(key: text,text: text,final: true)) }
    func finishApple(_ text: String,_ server: ControlledCaptionTranslation,_ model: CaptionModel) async throws {
        let index = try await helper.call(server,.apple,text)
        await server.finish(index,["苹果："+text]); try await helper.wait { model.lines.first(where: { $0.text == text })?.appleFinished == true }
    }
    func testAppleWaitsInGrayThenDeepSeekSettlesAndExportUsesFinalText() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"target"); XCTAssertEqual(model.refinementStatus,"等待精修")
        try await finishApple("target",server,model)
        XCTAssertEqual(model.lines[0].quality,.apple); XCTAssertEqual(model.lines[0].translationState,.waitingRefinement)
        XCTAssertTrue(model.translationSpans[0].mutable)
        let deep = try await helper.call(server,.deepSeek,"target")
        await server.finish(deep,["精修定稿"]); try await helper.wait { model.lines[0].quality == .deepSeek }
        XCTAssertEqual(model.refinementStatus,"已定"); XCTAssertFalse(model.translationSpans[0].mutable)
        XCTAssertTrue(model.export().contains("精修定稿")); XCTAssertFalse(model.export().contains("苹果：")); model.end(); await server.cancelAll()
    }
    func testRequestDeadlineFiveSecondsFreezesAppleAndRejectsLateSuccess() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"target"); try await finishApple("target",server,model)
        let deep = try await helper.call(server,.deepSeek,"target")
        XCTAssertEqual(model.lines[0].refinementRequestedAt,0)
        clock.time = 4.99; model.tick(); XCTAssertEqual(model.refinementStatus,"等待精修")
        clock.time = 5; model.tick(); XCTAssertEqual(model.refinementStatus,"已定"); XCTAssertTrue(model.refinementFailed)
        XCTAssertEqual(model.lines[0].translation,"苹果：target")
        await server.finish(deep,["过期精修"]); try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(model.lines[0].translation,"苹果：target"); XCTAssertFalse(model.export().contains("过期精修")); model.end(); await server.cancelAll()
    }
    func testTotalDeadlineEightSecondsIncludesQueueTimeAndWinsBeforeRequestFive() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"first"); try await finishApple("first",server,model)
        let firstDeep = try await helper.call(server,.deepSeek,"first")
        emit(model,"queued"); try await finishApple("queued",server,model)
        XCTAssertNil(model.lines[1].refinementRequestedAt)
        clock.time = 4; await server.finish(firstDeep,["first 已定"])
        let queuedDeep = try await helper.call(server,.deepSeek,"queued")
        XCTAssertEqual(model.lines[1].refinementRequestedAt,4)
        clock.time = 7.99; model.tick(); XCTAssertEqual(model.lines[1].translationState,.waitingRefinement)
        clock.time = 8; model.tick(); XCTAssertEqual(model.lines[1].translationState,.settled)
        XCTAssertEqual(model.lines[1].translation,"苹果：queued")
        await server.finish(queuedDeep,["超过总上限"]); try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(model.lines[1].translation,"苹果：queued"); model.end(); await server.cancelAll()
    }
    func testQueuedEightSecondExpiryNeverDispatchesExpiredLines() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"first"); _ = try await helper.call(server,.deepSeek,"first")
        for text in ["A","B","C","D"] { emit(model,text) }
        clock.time = 8; model.tick()
        XCTAssertTrue(model.lines.allSatisfy(\.refinementFinished))
        try await Task.sleep(nanoseconds: 5_000_000)
        let calls = await server.calls.filter { $0.engine == .deepSeek }
        XCTAssertEqual(calls.count,1); XCTAssertTrue(model.lines.dropFirst().allSatisfy { $0.refinementRequestedAt == nil })
        model.end(); await server.cancelAll()
    }
    func testRequestDeadlineStartsAtDispatchAndDoesNotCountTimeInQueue() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"first"); _ = try await helper.call(server,.deepSeek,"first")
        clock.time = 3; emit(model,"queued"); try await finishApple("first",server,model); try await finishApple("queued",server,model)
        clock.time = 5; model.tick(); _ = try await helper.call(server,.deepSeek,"queued")
        XCTAssertEqual(model.lines[1].refinementRequestedAt,5)
        clock.time = 9.99; model.tick(); XCTAssertEqual(model.lines[1].translationState,.waitingRefinement)
        clock.time = 10; model.tick(); XCTAssertEqual(model.lines[1].translationState,.settled)
        XCTAssertEqual(CaptionRefinementPolicy.totalTimeout,8); XCTAssertEqual(CaptionRefinementPolicy.requestTimeout,5)
        model.end(); await server.cancelAll()
    }
    func testMergedBatchKeepsIndividualTotalDeadlinesAndDiscardsOnlyExpiredResult() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"first"); try await finishApple("first",server,model)
        let firstDeep = try await helper.call(server,.deepSeek,"first")
        emit(model,"A"); try await finishApple("A",server,model)
        clock.time = 1
        for text in ["B","C","D"] { emit(model,text); try await finishApple(text,server,model) }
        clock.time = 4; await server.finish(firstDeep,["first 精修"])
        _ = try await helper.call(server,.deepSeek,"A")
        let calls = await server.calls
        let merged = try XCTUnwrap(calls.firstIndex { $0.engine == .deepSeek && $0.texts == ["A","B","C","D"] })
        clock.time = 8; model.tick()
        XCTAssertEqual(model.lines[1].translationState,.settled); XCTAssertEqual(model.lines[1].translation,"苹果：A")
        XCTAssertTrue(model.lines.suffix(3).allSatisfy { $0.translationState == .waitingRefinement })
        clock.time = 8.5; await server.finish(merged,["过期 A","精修 B","精修 C","精修 D"])
        try await helper.wait { model.lines.last?.quality == .deepSeek }
        XCTAssertEqual(model.lines[1].translation,"苹果：A"); XCTAssertEqual(model.lines.suffix(3).compactMap(\.translation),["精修 B","精修 C","精修 D"])
        model.end(); await server.cancelAll()
    }
    func testLateResponseChecksBothDeadlinesEvenBeforeTimerTick() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"target"); try await finishApple("target",server,model)
        let deep = try await helper.call(server,.deepSeek,"target")
        clock.time = 5; await server.finish(deep,["恰好到期"])
        try await helper.wait { model.lines[0].refinementFinished }
        XCTAssertEqual(model.lines[0].translation,"苹果：target"); XCTAssertTrue(model.refinementFailed)
        model.end(); await server.cancelAll()
    }
    func testFailureFreezesAppleAndPausingDoesNotStopDeadline() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"fail"); try await finishApple("fail",server,model)
        let failure = try await helper.call(server,.deepSeek,"fail"); await server.fail(failure)
        try await helper.wait { model.lines[0].refinementFinished }
        XCTAssertEqual(model.lines[0].translationState,.settled); XCTAssertEqual(model.lines[0].translation,"苹果：fail")
        emit(model,"paused"); try await finishApple("paused",server,model); _ = try await helper.call(server,.deepSeek,"paused")
        model.togglePause(); clock.time = 5; model.tick()
        XCTAssertEqual(model.lines[1].translationState,.settled); XCTAssertEqual(model.lines[1].translation,"苹果：paused")
        model.end(); await server.cancelAll()
    }
    func testTimeoutBeforeAppleArrivesSettlesWhenAppleEventuallyReturns() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"target"); _ = try await helper.call(server,.deepSeek,"target")
        clock.time = 5; model.tick(); XCTAssertEqual(model.lines[0].translationState,.translating)
        try await finishApple("target",server,model)
        XCTAssertEqual(model.lines[0].translationState,.settled); XCTAssertEqual(model.lines[0].quality,.apple)
        model.end(); await server.cancelAll()
    }
    func testDeepSeekFirstAndUserEndBothFreezeAgainstLateReplacement() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = make(server,clock)
        emit(model,"first"); let deep = try await helper.call(server,.deepSeek,"first")
        await server.finish(deep,["精修先到"]); try await helper.wait { model.lines[0].quality == .deepSeek }
        try await finishApple("first",server,model)
        XCTAssertEqual(model.lines[0].translation,"精修先到"); XCTAssertEqual(model.lines[0].translationState,.settled)
        emit(model,"end"); try await finishApple("end",server,model); let late = try await helper.call(server,.deepSeek,"end")
        model.end(); XCTAssertEqual(model.lines[1].translationState,.settled); XCTAssertFalse(model.refinementFailed)
        await server.finish(late,["结束后迟到"]); try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(model.lines[1].translation,"苹果：end"); XCTAssertTrue(model.export().contains("苹果：end")); await server.cancelAll()
    }
}
