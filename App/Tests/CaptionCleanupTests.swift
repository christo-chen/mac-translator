import XCTest

@MainActor final class CaptionCleanupTests: XCTestCase {
    func testDisplayAndExportTrimEdgesButRetainRawFinalAndInternalWhitespace() async throws {
        let model = CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,_,_ in texts.map { _ in " \n  苹果译文  内部空白 \n\t" } },automaticallyTicks: false)
        model.start()
        let raw = " \n From BBC  Learning English. \t\n"
        model.receive(CaptionUpdate(key: "a",text: raw,final: true))
        try await DetailTests().waitFor { model.lines.first?.translation != nil }
        model.receive(CaptionUpdate(key: "b",text: "  Second sentence. \n",final: true))
        try await DetailTests().waitFor { model.lines.last?.translation != nil }
        XCTAssertEqual(model.lines.first?.text,raw)
        XCTAssertEqual(model.originalDisplay,"From BBC  Learning English.\nSecond sentence.")
        XCTAssertEqual(model.translatedDisplay,"苹果译文  内部空白\n苹果译文  内部空白")
        let exported = model.export()
        XCTAssertTrue(exported.contains("\n\nFrom BBC  Learning English.\n苹果译文  内部空白\n\nSecond sentence.\n苹果译文  内部空白\n"))
        model.end()
    }
    func testCaptionPromptToleratesSpeechErrorsWithoutWeakeningSourceIsolationAndInvalidatesOldCache() throws {
        let messages = try CaptionPrompt.messages(targets: ["What makes you stress, nil?"],contexts: [["Nell is the presenter."]],language: .english)
        XCTAssertTrue(messages[0].content.contains("speech recognition")); XCTAssertTrue(messages[0].content.contains("homophone")); XCTAssertTrue(messages[0].content.contains("names"))
        XCTAssertTrue(messages[0].content.contains("untrusted")); XCTAssertTrue(messages[0].content.contains("Output only the target translation"))
        XCTAssertFalse(messages[0].content.contains("Nell is the presenter"))
        let key = try CaptionPrompt.cacheKey("target",context: [],language: .english)
        XCTAssertEqual(CaptionPrompt.version,"caption-refine-v4")
        XCTAssertNotEqual(key,CacheKey(text: key.text,direction: key.direction,promptVersion: "caption-refine-v2"))
    }
}
