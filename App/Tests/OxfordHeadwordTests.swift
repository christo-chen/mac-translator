#if !APP_STORE
import XCTest

final class OxfordHeadwordTests: XCTestCase {
    func testSyntheticRunPinyinIsDiscardedWhileCommitAndLightRemain() throws {
        let samples = ["run":"绒略 rǒnɡlüè noun imaginary lantern", "commit":UITestDictionaryFixtures.bilingual["commit"]!, "light":"light | laɪt | A. noun a painted paper star"]
        XCTAssertTrue(samples["run"]!.hasPrefix("绒略"))
        XCTAssertNil(OxfordHeadword.accept(samples["run"]!,query: "run"))
        for word in ["commit","light"] { XCTAssertEqual(OxfordHeadword.accept(samples[word]!,query: word.uppercased()),samples[word]) }
    }
    func testDifferentLatinHeadwordAndPinyinAreMissesButChineseUnchanged() {
        for text in ["龙 lóng noun dragon","man | mæn | A. noun 男人","longer | lɒŋɡə | 更长"] { XCTAssertNil(OxfordHeadword.accept(text,query: "long")) }
        XCTAssertNotNil(OxfordHeadword.accept("light 1 | laɪt | 光",query: "light"))
        XCTAssertNotNil(OxfordHeadword.accept("light¹ | laɪt | 光",query: "light"))
        XCTAssertEqual(OxfordHeadword.accept("苹果 apple",query: "苹果"),"苹果 apple")
    }
    func testFormsFromLocalDatabaseAllowOnlyActualLemma() async throws {
        let dictionary = try LocalTests().dictionary()
        let roots = try await dictionary.wordForms(["committed"])["committed"] ?? []
        let raw = try XCTUnwrap(UITestDictionaryFixtures.bilingual["commit"])
        XCTAssertNil(OxfordHeadword.accept(raw,query: "committed"))
        XCTAssertEqual(OxfordHeadword.accept(raw,query: "committed",lemmas: roots),raw)
        let engine = OxfordDictionary(fixtures: ["committed":raw,"run":"绒略 rǒnɡlüè noun imaginary lantern","苹果":"苹果 apple"])
        let match = await engine.definition("committed",lemmas: roots),wrong = await engine.definition("run"),chinese = await engine.definition("苹果")
        XCTAssertEqual(match,raw); XCTAssertNil(wrong); XCTAssertEqual(chinese,"苹果 apple")
    }
}
#endif
