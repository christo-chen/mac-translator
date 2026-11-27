import XCTest
import AVFoundation
import AppKit

final class CaptionTests: XCTestCase {
    func testVisibleTailKeepsLatestInterimAndWrappedText() {
        XCTAssertEqual(CaptionTextLayout.tail("old first\nold second\nlatest interim",width: 800,size: 13),"…old second\nlatest interim")
        let text = String(repeating: "Earlier wrapped text. ",count: 20)+"\nLATEST"
        let tail = CaptionTextLayout.tail(text,width: 100,size: 18)
        XCTAssertTrue(tail.hasSuffix("LATEST")); XCTAssertLessThan(tail.count,text.count)
    }
    func testAudioFixtureCopyOwnsItsMemoryWithoutOpeningAnyInput() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000,channels: 1)!
        let original = AVAudioPCMBuffer(pcmFormat: format,frameCapacity: 16)!
        original.frameLength = 16; original.floatChannelData![0][0] = 0.25
        let copy: AVAudioPCMBuffer
        if #available(macOS 27,*),MacOSCompatibility.current.usesModernAudio { copy = CaptionPCM.copy(AVReadOnlyAudioPCMBuffer(copying: original)) }
        else { copy = try CaptionPCM.copy(original) }
        original.floatChannelData![0][0] = 0.75
        XCTAssertEqual(copy.floatChannelData![0][0],0.25); XCTAssertEqual(copy.frameLength,16)
    }

}
@MainActor final class TestCaptionRecognizer: CaptionRecognizer {
    var starts = 0, stops = 0
    var delay: UInt64 = 0
    var activeSource: CaptionSource?
    func start(source: CaptionSource,language: CaptionLanguage,update: @escaping (CaptionUpdate) -> Void,failure: @escaping (Error) -> Void) async throws {
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        starts += 1; activeSource = source
    }
    func stop() async { stops += 1; activeSource = nil }
    func download(language: CaptionLanguage) async throws {}
}
actor CaptionTestRequests {
    var batches: [[String]] = [], engines: [CaptionEngine] = [], active = 0, maximum = 0
    var deepActive = 0, deepMaximum = 0
    func translate(_ texts: [String],_ engine: CaptionEngine,_ language: CaptionLanguage) async throws -> [String] {
        batches.append(texts); engines.append(engine); active += 1; maximum = max(maximum,active)
        if engine == .deepSeek { deepActive += 1; deepMaximum = max(deepMaximum,deepActive) }
        defer { active -= 1; if engine == .deepSeek { deepActive -= 1 } }
        try await Task.sleep(nanoseconds: 50_000_000)
        if texts.contains("FAIL") { throw AppFailure("failure") }; return texts.map { "译："+$0 }
    }
}
@MainActor final class CaptionFlowTests: XCTestCase {
    func wait(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<600 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }; XCTFail("caption flow timed out")
    }
    func make(_ server: CaptionTestRequests) -> CaptionModel { CaptionModel(recognizer: TestCaptionRecognizer(),translate: { try await server.translate($0,$1,$2) }) }
    func emit(_ model: CaptionModel,_ text: String) { model.receive(CaptionUpdate(key: UUID().uuidString,text: text,final: true)) }
    func testSerialQueueMergesBacklogInOrder() async throws {
        let server = CaptionTestRequests(), model = make(server); model.engine = .deepSeek; model.start()
        emit(model,"first"); try await Task.sleep(nanoseconds: 10_000_000)
        for i in 0..<5 { emit(model,"queued\(i)") }
        try await wait { model.lines.count == 6 && model.lines.allSatisfy { $0.quality == .deepSeek } }
        let allBatches = await server.batches, engines = await server.engines, maximum = await server.deepMaximum
        let batches = zip(allBatches,engines).filter { $0.1 == .deepSeek }.map { $0.0 }
        XCTAssertEqual(batches,[ ["first"],(0..<5).map { "queued\($0)" } ]); XCTAssertEqual(maximum,1)
        XCTAssertEqual(model.lines.map(\.text),["first"]+(0..<5).map { "queued\($0)" }); model.end()
    }
    func testEngineSnapshotFailureAndLaterSentenceContinues() async throws {
        let server = CaptionTestRequests(), model = make(server); model.start()
        emit(model,"FAIL"); model.engine = .deepSeek; emit(model,"success")
        try await wait { model.lines.last?.translation != nil && model.lines.first?.appleFinished == true }
        XCTAssertEqual(model.lines[0].error,"翻译失败"); XCTAssertEqual(model.lines[1].translation,"译：success")
        let engines = await server.engines; XCTAssertEqual(engines.filter { $0 == .apple }.count,3); XCTAssertEqual(model.lines.map(\.engine),[.apple,.deepSeek]); model.end()
    }
    func testPauseSourceLanguageAndEndGrace() async throws {
        let recognizer = TestCaptionRecognizer(), server = CaptionTestRequests()
        let model = CaptionModel(recognizer: recognizer,translate: { try await server.translate($0,$1,$2) })
        model.start(); try await wait { model.listening }; model.togglePause(); XCTAssertTrue(model.paused)
        model.changeSource(.microphone); model.changeLanguage(.chinese); model.togglePause(); try await wait { model.listening }
        emit(model,"last"); model.end(); try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(model.listening); XCTAssertEqual(model.lines.last?.translation,"译：last"); XCTAssertGreaterThanOrEqual(recognizer.starts,2)
        let output = model.export(); XCTAssertTrue(output.contains("麦克风")); XCTAssertTrue(output.contains("last\n译：last")); XCTAssertTrue(output.contains("日期时间："))
    }
    func testDeepSeekSentenceCacheAvoidsSecondRequest() async throws {
        let cache = try TranslationCache(path: testDatabasePath()), calls = DocumentTestCounter()
        let service = CaptionTranslation(cache: cache,request: { _ in await calls.add(); return "译文" })
        let first = try await service.translate(["hello"],engine: .deepSeek,language: .english)
        let second = try await service.translate(["hello"],engine: .deepSeek,language: .english)
        XCTAssertEqual(first,second); let count = await calls.count; XCTAssertEqual(count,1)
    }
    func testMergedTranslationCachesEverySentenceSeparately() async throws {
        let cache = try TranslationCache(path: testDatabasePath()), calls = DocumentTestCounter()
        let service = CaptionTranslation(cache: cache,request: { messages in
            await calls.add()
            let payload = try JSONSerialization.jsonObject(with: Data(messages.last!.content.utf8)) as! [String: Any]
            return payload["target_sections"] as? String ?? payload["target"] as! String
        })
        let values = try await service.translate(["one","two","three","four"],engine: .deepSeek,language: .english)
        XCTAssertEqual(values,["one","two","three","four"])
        let cached = try await service.translate(["three"],engine: .deepSeek,language: .english)
        XCTAssertEqual(cached,["three"]); let count = await calls.count; XCTAssertEqual(count,1)
    }
    func testRapidCaptureChangesWaitForOldStartCleanup() async throws {
        let recognizer = TestCaptionRecognizer(); recognizer.delay = 40_000_000
        let model = CaptionModel(recognizer: recognizer,translate: { texts,_,_ in texts })
        model.start(); try await Task.sleep(nanoseconds: 5_000_000)
        model.changeSource(.microphone); model.changeLanguage(.chinese); model.togglePause(); model.togglePause()
        try await wait { model.listening }
        XCTAssertEqual(recognizer.activeSource,.microphone)
        model.end(); try await Task.sleep(nanoseconds: 20_000_000); XCTAssertNil(recognizer.activeSource)
    }
}
