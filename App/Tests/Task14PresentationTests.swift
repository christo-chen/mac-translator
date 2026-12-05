import XCTest
import AppKit

@MainActor final class Task14PresentationTests: XCTestCase {
    func testWholeCcedictGlossMatchesOnlyExactLocalWordOrPhrase() async throws {
        let entries = [CEDICTEntry(traditional: "方便",simplified: "方便",pinyin: "fāngbiàn",definitions: ["to (be) convenient","a (useful) tool","to make things","to give up","to an (old) apple","to (unfinished"])]
        XCTAssertEqual(CEDICTPresentation.englishWords(entries),["convenient","tool","make things","give up","apple"])
        let dictionary = try LocalTests().dictionary()
        let collected = try await dictionary.collectedWords(["commit","to commit","commit to","not an entry qqq"])
        XCTAssertTrue(collected.contains("commit"));XCTAssertFalse(collected.contains("not an entry qqq"))
        XCTAssertEqual(CEDICTView.target("to commit",collected: collected),"commit")
        XCTAssertNil(CEDICTView.target("to commit qqq",collected: collected))
    }
    func testWordnetChinesePartLabelsAndUnnumberedElide() {
        for (raw,expected) in [("noun","名词"),("verb","动词"),("adjective","形容词"),("adjective satellite","形容词"),("adverb","副词")] { XCTAssertEqual(EnglishPartOfSpeech.display(raw),expected) }
#if !APP_STORE
        let raw = "elide | BrE ɪˈlaɪd | transitive verb 省略 shěnglüè ‹syllable, vowel›"
        let blocks = OxfordFormatter.blocks(raw)
        XCTAssertTrue(blocks.contains(.part("及物动词")))
        XCTAssertTrue(blocks.contains(.text("省略 shěnglüè ‹syllable, vowel›")))
        XCTAssertEqual(OxfordFormatter.blocks("commit | BrE kəˈmɪt | A. verb ① 承诺").filter { if case .part = $0 { return true };return false },[.part("动词")])
        XCTAssertTrue(OxfordFormatter.blocks("word | sound | verbatim text").contains(.text("verbatim text")))
#endif
    }
    func testEnglishChineseAndPhraseCopyFormatsExcludeAI() {
        let entry = DictionaryEntry(word: "commit",phonetic: "kəˈmɪt",definition: "",translation: "v. 承诺\\nn. 承诺",tags: "cet4 ielts",exchange: "")
        XCTAssertEqual(EntryCopyFormatter.english(entry),"commit [kəˈmɪt]\n动词 承诺\n名词 承诺\n考试：CET4 / IELTS")
        let cc = [CEDICTEntry(traditional: "方便",simplified: "方便",pinyin: "fāngbiàn",definitions: ["convenient","suitable","to facilitate","fourth omitted"])]
        let chinese = EntryCopyFormatter.chinese("方便",words: [],oxford: nil,cedict: cc)
        XCTAssertEqual(chinese,"方便 fāngbiàn\nconvenient\nsuitable\nto facilitate")
        XCTAssertEqual(EntryCopyFormatter.phrase("commit to",entries: [],examples: ["Commit to the plan. 承诺执行计划。"]),"commit to\nCommit to the plan. 承诺执行计划。")
        XCTAssertFalse(EntryCopyFormatter.english(entry).contains("[]"))
    }
    func testCopyFeedbackUsesControllableOnePointFiveSecondsAndResetsOnRepeat() {
        var time = 0.0,texts: [String] = []
        let state = CopyFeedback(clock: { time },automatic: false,write: { texts.append($0);return true })
        state.copy("first");XCTAssertTrue(state.copied)
        time = 1.49;state.tick();XCTAssertTrue(state.copied)
        state.copy("second");time = 1.5;state.tick();XCTAssertTrue(state.copied)
        time = 2.99;state.tick();XCTAssertFalse(state.copied);XCTAssertEqual(texts,["first","second"])
        let failed = CopyFeedback(automatic: false,write: { _ in false });failed.copy("x");XCTAssertFalse(failed.copied)
    }
    func testContextMenuContractProvidesBothLabelsAndCorrectPayloads() {
        var copied: [String] = [],page = "entire"
        let items = ResultCopyMenu.items(line: "current",whole: page,write: { copied.append($0);return true })
        XCTAssertEqual(items.map(\.title),["复制这一行","复制整个词条"])
        page = "new page after panel hide"
        items[0].perform();items[1].perform()
        XCTAssertEqual(copied,["current","entire"])
    }
    func testNonactivatingPanelDispatchesCommandCToItsOwnResponder() throws {
        final class CopyResponder: NSTextView { var copied = false;override func copy(_ sender: Any?) { copied = true } }
        let panel = FloatingQueryPanel(contentRect: CGRect(x: -20000,y: -20000,width: 100,height: 100),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        let editor = CopyResponder(frame: panel.contentView!.bounds);panel.contentView = editor
        XCTAssertTrue(panel.makeFirstResponder(editor))
        let event = NSEvent.keyEvent(with: .keyDown,location: .zero,modifierFlags: .command,timestamp: 0,windowNumber: panel.windowNumber,context: nil,characters: "c",charactersIgnoringModifiers: "c",isARepeat: false,keyCode: 8)!
        XCTAssertTrue(panel.performKeyEquivalent(with: event));XCTAssertTrue(editor.copied)
        panel.orderOut(nil)
    }
}
