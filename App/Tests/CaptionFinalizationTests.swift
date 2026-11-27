import XCTest

@MainActor final class CaptionFinalizationTests: XCTestCase {
    func make(_ providedClock: CaptionTestClock? = nil) -> CaptionModel {
        let clock = providedClock ?? CaptionTestClock()
        return CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,_,_ in texts.map { "译："+$0 } },clock: { clock.time },automaticallyTicks: false)
    }
    func testThirtySecondsOfRevisedInterimNeverCreatesAFormalLine() {
        let model = make(); model.start()
        for second in 0...35 {
            let text = "A revised unfinished sentence " + String(repeating: "word ",count: second+1)
            model.receive(CaptionUpdate(key: "long",text: text,final: false),now: Double(second)); model.tick(now: Double(second))
            XCTAssertTrue(model.lines.isEmpty); XCTAssertEqual(model.interim,text)
        }
        let full = "  A complete sentence with its original punctuation!  "
        model.receive(CaptionUpdate(key: "long",text: full,final: true),now: 36)
        XCTAssertEqual(model.lines.map(\.text),[full]); XCTAssertTrue(model.interim.isEmpty); model.end()
    }
    func testSyntheticRevisionsKeepEveryFinalBeginningAndCommitExactlyOnce() {
        let sentences = [
            "Could you move the blue lantern, Nell?",
            "The silver kite took longer to build than our small team expected.",
            "We can pause beside the painted bridge, check every paper map, and choose another route before sunset.",
            "Ah, the lantern is ready.","Which route shall we try?","The paper bridge needs another coat of paint.","We should test the tiny bell again."
        ]
        let model = make(); model.start()
        for (index,full) in sentences.enumerated() {
            let key = "sentence-\(index)", start = Double(index*40)
            for (revision,text) in ["nil?",String(full.prefix(12)),full.lowercased(),full].enumerated() {
                model.receive(CaptionUpdate(key: key,text: text,final: false),now: start+Double(revision*8))
                model.tick(now: start+Double(revision*8)+5)
                XCTAssertEqual(model.lines.count,index)
            }
            model.receive(CaptionUpdate(key: key,text: full,final: true),now: start+32)
            model.receive(CaptionUpdate(key: key,text: full,final: true),now: start+33)
            XCTAssertEqual(model.lines.count,index+1); XCTAssertEqual(model.lines.last?.text,full)
        }
        XCTAssertEqual(model.lines.map(\.text),sentences); model.end()
    }
    func testChangedKeyDropsInterimButDoesNotTextDeduplicateDifferentSentences() {
        let model = make(); model.start()
        model.receive(CaptionUpdate(key: "a",text: "The same complete sentence.",final: true),now: 0)
        model.receive(CaptionUpdate(key: "b",text: "discard this unfinished prefix",final: false),now: 1)
        model.receive(CaptionUpdate(key: "c",text: "new interim",final: false),now: 2)
        XCTAssertEqual(model.interim,"new interim"); XCTAssertEqual(model.lines.count,1)
        model.receive(CaptionUpdate(key: "c",text: "The same complete sentence.",final: true),now: 3)
        XCTAssertEqual(model.lines.map(\.text),Array(repeating: "The same complete sentence.",count: 2)); model.end()
    }
    func testPauseRestartAndSourceLanguageChangesPreserveOnlyFinalLines() {
        let model = make(); model.start()
        model.receive(CaptionUpdate(key: "0",text: "First complete sentence.",final: true),now: 0)
        model.receive(CaptionUpdate(key: "1",text: "unfinished",final: false),now: 1)
        model.togglePause(); XCTAssertTrue(model.interim.isEmpty); XCTAssertEqual(model.lines.count,1)
        model.togglePause()
        model.receive(CaptionUpdate(key: "0",text: "Full sentence after recognizer restart.",final: true),now: 2)
        model.receive(CaptionUpdate(key: "2",text: "not saved",final: false),now: 3)
        model.changeSource(.microphone); XCTAssertTrue(model.interim.isEmpty); XCTAssertEqual(model.lines.count,2)
        model.receive(CaptionUpdate(key: "3",text: "also not saved",final: false),now: 4)
        model.changeLanguage(.chinese); XCTAssertTrue(model.interim.isEmpty); XCTAssertEqual(model.lines.count,2)
        XCTAssertFalse(model.export().contains("not saved")); model.end(); model.start(); XCTAssertTrue(model.lines.isEmpty); model.end()
    }
    func testFinalClearsDisplayedTemporaryImmediately() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),helper = CaptionUpgradeTests(),model = helper.make(server,clock)
        model.start(); model.receive(CaptionUpdate(key: "a",text: "Hello, one two three",final: false)); try await helper.waitCalls(server,1)
        await server.finish(0,["临时全文译文"]); try await helper.wait { !model.temporaryTranslation.isEmpty }
        model.receive(CaptionUpdate(key: "a",text: "Hello, one two three.",final: true),now: 2)
        XCTAssertTrue(model.temporaryTranslation.isEmpty); XCTAssertEqual(model.lines.first?.text,"Hello, one two three.")
        model.end(); await server.cancelAll()
    }
    func testChangedKeyAndFinalRejectLateTemporaryResults() async throws {
        let server = ControlledCaptionTranslation(),clock = CaptionTestClock(),helper = CaptionUpgradeTests(),model = helper.make(server,clock)
        model.start(); model.receive(CaptionUpdate(key: "a",text: "Old source, one two three",final: false)); try await helper.waitCalls(server,1)
        model.receive(CaptionUpdate(key: "b",text: "Current source, one two three",final: false)); try await helper.waitCalls(server,2)
        await server.finish(0,["旧 key 迟到"]); try await Task.sleep(nanoseconds: 5_000_000); XCTAssertTrue(model.temporaryTranslation.isEmpty)
        model.receive(CaptionUpdate(key: "b",text: "Current source, one two three.",final: true),now: 2)
        await server.finish(1,["定稿后迟到"]); try await Task.sleep(nanoseconds: 5_000_000); XCTAssertTrue(model.temporaryTranslation.isEmpty)
        XCTAssertEqual(model.lines.map(\.text),["Current source, one two three."]); model.end(); await server.cancelAll()
    }
    func testNumericCommasAndProvisionalRulesRemain() {
        XCTAssertTrue(CaptionWords.boundaries("13,000 and 1,000,000 or 13，000").isEmpty)
        XCTAssertEqual(CaptionWords.boundaries("3, 4 and 5").count,1)
        var gate = CaptionProvisionalGate(); gate.observe("A 13,000 years and 1,000,000 years",now: 0)
        XCTAssertFalse(gate.eligible("A 13,000 years and 1,000,000 years",now: 0))
        XCTAssertTrue(gate.eligible("A 13,000 years, one two three",now: 0))
        gate = CaptionProvisionalGate(); gate.observe("one two three four",now: 0)
        XCTAssertFalse(gate.eligible("one two three four",now: 1.49)); XCTAssertTrue(gate.eligible("one two three four",now: 1.5))
    }
    func testPerformanceHasNoAlignmentCounterAndKeepsExistingMetricKeys() throws {
        let performance = Performance(),json = performance.json()
        let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        XCTAssertNil(root["counters"]); XCTAssertFalse(json.contains("对齐失败次数")); XCTAssertFalse(json.contains("alignment"))
        let metrics = root["metrics"] as! [String: Any]
        for name in ["captionTemporaryDisplay","captionAppleDisplay","captionDeepSeekDisplay","captionFirstTranslation","localResult","detailOfflineDisplay"] { XCTAssertNotNil(metrics[name]) }
    }
}
