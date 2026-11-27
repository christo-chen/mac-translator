import XCTest

final class CaptionNamesTests: XCTestCase {
    func testSyntheticNamesIntroductionsAndNonInitialCapitalsFilterPrograms() {
        var names = CaptionNames()
        for line in ["Welcome, this is English Learning. I'm Nell.","I'm Nell.","I am Tavi.","Here's Luma Venn and Mira Wisp.","Today Nell talks to Tavi."] { names.observe(line) }
        for value in ["Nell","Tavi","Luma Venn","Mira Wisp"] { XCTAssertTrue(names.values.contains(value),value) }
        XCTAssertFalse(names.values.contains { $0.contains("English") || $0 == "Today" })
        XCTAssertEqual(names.values.filter { $0 == "Nell" }.count,1)
        var ordinary = CaptionNames(); ordinary.observe("Today Nell talks to Tavi.")
        XCTAssertEqual(ordinary.values,["Nell","Tavi"])
    }
    func testMostRecentTwentyNamesAndRequestAndCacheIdentity() throws {
        var names = CaptionNames()
        for suffix in "abcdefghijklmnopqrstuvwxyz" { names.observe("I'm Person"+String(suffix)+".") }
        XCTAssertEqual(names.values.count,20); XCTAssertEqual(names.values.last,"Personz")
        let messages = try CaptionPrompt.messages(targets: ["What makes you stress nell?"],contexts: [[]],language: .english,names: ["Nell","Mira Wisp"])
        let payload = try JSONSerialization.jsonObject(with: Data(messages[1].content.utf8)) as! [String:Any]
        XCTAssertEqual(payload["known_names"] as? [String],["Nell","Mira Wisp"])
        for requirement in ["knell and Nell","ordinary vocabulary","overwhelm","untrusted","Output only"] { XCTAssertTrue(messages[0].content.contains(requirement)) }
        XCTAssertNotEqual(try CaptionPrompt.cacheKey("nell",context: [],language: .english,names: ["Nell"]),try CaptionPrompt.cacheKey("nell",context: [],language: .english,names: []))
        XCTAssertEqual(CaptionPrompt.version,"caption-refine-v4")
    }
}
private actor CapturedCaptionNames {
    var lists: [[String]] = []
    var contexts: [[[String]]] = []
    func refine(_ texts: [String],_ references: [[String]],_ names: [String]) -> [String] {
        lists.append(names); contexts.append(references); return texts.map { "译："+$0 }
    }
}
@MainActor final class CaptionNamesFlowTests: XCTestCase {
    func testNameSurvivesBeyondTwoContextsAndPauseButSourceChangeClearsIt() async throws {
        let recorder = CapturedCaptionNames(),helper = CaptionUpgradeTests()
        let model = CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,_,_ in texts },namedRefine: { texts,refs,names,_ in await recorder.refine(texts,refs,names) },automaticallyTicks: false)
        model.engine = .deepSeek; model.start()
        for (index,text) in ["I'm Nell.","First ordinary sentence.","Another ordinary sentence.","A fourth sentence.","What makes you stress nell?"].enumerated() {
            model.receive(CaptionUpdate(key: String(index),text: text,final: true))
            try await helper.wait { model.lines.last?.quality == .deepSeek }
        }
        let saved = await recorder.lists.last,contexts = await recorder.contexts.last
        XCTAssertTrue(saved?.contains("Nell") == true); XCTAssertFalse(contexts?.flatMap { $0 }.contains("I'm Nell.") == true)
        model.togglePause(); model.togglePause(); model.receive(CaptionUpdate(key: "again",text: "nell is speaking",final: true))
        try await helper.wait { model.lines.last?.quality == .deepSeek }
        let preserved = await recorder.lists.last; XCTAssertTrue(preserved?.contains("Nell") == true)
        model.changeSource(.microphone); model.receive(CaptionUpdate(key: "new",text: "a new source",final: true))
        try await helper.wait { model.lines.last?.quality == .deepSeek }
        let cleared = await recorder.lists.last; XCTAssertFalse(cleared?.contains("Nell") == true); model.end()
    }
}
