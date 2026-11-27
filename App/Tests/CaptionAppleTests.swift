import XCTest

private actor PreparationGate {
    private var continuations: [CheckedContinuation<Void,Error>] = []
    var count: Int { continuations.count }
    func prepare() async throws { try await withCheckedThrowingContinuation { continuations.append($0) } }
    func release() { let values = continuations; continuations = []; values.forEach { $0.resume() } }
}
@MainActor final class CaptionAppleTests: XCTestCase {
    let helper = CaptionUpgradeTests()
    private func waitForPreparations(_ gate: PreparationGate,count: Int) async throws {
        for _ in 0..<500 {
            if await gate.count >= count { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("准备任务未到达可控门闩"); throw AppFailure("准备任务未到达可控门闩")
    }
    func model(_ server: ControlledCaptionTranslation,_ clock: CaptionTestClock,prepare: @escaping CaptionPrepare = { _ in }) -> CaptionModel {
        let model = CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,engine,_ in try await server.translate(texts,engine) },prepare: prepare,clock: { clock.time },automaticallyTicks: false)
        model.start(); return model
    }
    func emit(_ model: CaptionModel,_ key: String) { model.receive(CaptionUpdate(key: key,text: key,final: true)) }
    func testFirstFinalWaitsForPreparedSessionThenTranslates() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),gate = PreparationGate(),model = model(server,clock,prepare: { _ in try await gate.prepare() })
        emit(model,"Hi, Phil."); try await waitForPreparations(gate,count: 1)
        let pending = await server.calls; XCTAssertTrue(pending.isEmpty)
        await gate.release(); let index = try await helper.call(server,.apple,"Hi, Phil.")
        await server.finish(index,["嗨，菲尔。"]); try await helper.wait { model.lines[0].translation != nil }
        XCTAssertEqual(model.lines[0].displayText,"嗨，菲尔。"); model.end(); await server.cancelAll()
    }
    func testFailureAndEmptyResponseRetryOnlyOnce() async throws {
        for empty in [false,true] {
            let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = model(server,clock)
            emit(model,"first"); _ = try await helper.call(server,.apple,"first")
            if empty { await server.finish(0,[" \n"]) } else { await server.fail(0) }
            try await helper.waitCalls(server,2); await server.finish(1,["重试译文"])
            try await helper.wait { model.lines[0].appleFinished }
            let count = await server.calls.count; XCTAssertEqual(count,2); XCTAssertEqual(model.lines[0].displayText,"重试译文")
            model.end(); await server.cancelAll()
        }
    }
    func testSecondFailureIsExplicitInDisplayAndExport() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = model(server,clock)
        emit(model,"first"); _ = try await helper.call(server,.apple,"first"); await server.fail(0)
        try await helper.waitCalls(server,2); await server.fail(1); try await helper.wait { model.lines[0].appleFinished }
        XCTAssertEqual(model.lines[0].displayText,"翻译失败"); XCTAssertTrue(model.export().contains("翻译失败"))
        let count = await server.calls.count; XCTAssertEqual(count,2); model.end(); await server.cancelAll()
    }
    func testRequestTimeoutUsesClockAndRejectsLateAttempt() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = model(server,clock)
        emit(model,"first"); _ = try await helper.call(server,.apple,"first")
        clock.time = 9.99; model.tick(); let before = await server.calls.count; XCTAssertEqual(before,1)
        clock.time = 10; model.tick(); try await helper.waitCalls(server,2)
        await server.finish(1,["新尝试"]); try await helper.wait { model.lines[0].appleFinished }
        await server.finish(0,["旧尝试"]); try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(model.lines[0].translation,"新尝试"); model.end(); await server.cancelAll()
    }
    func testPreparationTimeoutRetriesOnceAndFailsQueuedFinalClearly() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),gate = PreparationGate(),model = model(server,clock,prepare: { _ in try await gate.prepare() })
        emit(model,"first"); try await waitForPreparations(gate,count: 1)
        clock.time = 10; model.tick(); try await waitForPreparations(gate,count: 2)
        let attempts = await gate.count; XCTAssertEqual(attempts,2)
        clock.time = 20; model.tick(); try await helper.wait { model.lines[0].appleFinished }
        XCTAssertEqual(model.lines[0].displayText,"翻译失败"); let calls = await server.calls; XCTAssertTrue(calls.isEmpty)
        await gate.release(); model.end(); await server.cancelAll()
    }
    func testEndGraceFinishesInFlightAndQueuedLinesBeforeSaving() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = model(server,clock)
        emit(model,"first"); _ = try await helper.call(server,.apple,"first"); emit(model,"queued")
        var completed = 0; model.end { completed += 1 }
        XCTAssertTrue(model.ending); XCTAssertEqual(completed,0)
        clock.time = 1; await server.finish(0,["第一句"]); try await helper.waitCalls(server,2)
        clock.time = 1.5; await server.finish(1,["第二句"]); try await helper.wait { !model.ending }
        XCTAssertEqual(completed,1); XCTAssertEqual(model.lines.map(\.displayText),["第一句","第二句"])
        XCTAssertTrue(model.export().contains("第二句")); XCTAssertFalse(model.export().contains("（未翻译）")); await server.cancelAll()
    }
    func testEndGraceExactDeadlineMarksBothUnfinishedAndDropsLateSuccess() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = model(server,clock)
        emit(model,"first"); _ = try await helper.call(server,.apple,"first"); emit(model,"queued"); model.end()
        clock.time = 1.99; model.tick(); XCTAssertTrue(model.ending)
        clock.time = 2; model.tick(); XCTAssertFalse(model.ending)
        XCTAssertTrue(model.lines.allSatisfy { $0.displayText == "（结束时未完成）" })
        XCTAssertTrue(model.export().contains("（结束时未完成）")); XCTAssertFalse(model.export().contains("翻译失败"))
        await server.finish(0,["晚到译文"]); try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertNil(model.lines[0].translation); await server.cancelAll()
    }
    func testDeepSeekFreezesImmediatelyWhileAppleUsesEndGrace() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),model = model(server,clock)
        model.engine = .deepSeek; emit(model,"target")
        let apple = try await helper.call(server,.apple,"target"),deep = try await helper.call(server,.deepSeek,"target")
        model.end(); XCTAssertTrue(model.ending); XCTAssertTrue(model.lines[0].refinementFinished)
        clock.time = 0.5; await server.finish(deep,["结束后精修"]); try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertNil(model.lines[0].translation)
        clock.time = 1; await server.finish(apple,["宽限内苹果"]); try await helper.wait { !model.ending }
        XCTAssertEqual(model.lines[0].translation,"宽限内苹果"); XCTAssertFalse(model.refinementFailed)
        XCTAssertTrue(model.export().contains("宽限内苹果")); XCTAssertFalse(model.export().contains("结束后精修")); await server.cancelAll()
    }
}
