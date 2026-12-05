import XCTest
import AppKit

final class PresentationTests: XCTestCase {
    func testDefinitionPartsAndSubjectLabelsPreserveText() {
        let rows = DictionaryPresentation.definitions("n. 副本\\na. 复制的\\nvt. 复制\\n[计] 复制\\nphr. 原样\\n没有前缀")
        XCTAssertEqual(rows.map(\.label),["名词","形容","及物","计","phr.",""])
        XCTAssertEqual(rows.map(\.text),["副本","复制的","复制","复制","原样","没有前缀"])
        let prefixes = ["v.","vt.","vi.","n.","adj.","a.","adv.","prep.","conj.","pron.","int.","interj.","num.","art.","abbr.","aux."]
        XCTAssertEqual(DictionaryPresentation.definitions(prefixes.map { $0+" meaning" }.joined(separator: "\n")).map(\.label),["动词","及物","不及物","名词","形容","形容","副词","介词","连词","代词","感叹","感叹","数词","冠词","缩写","助动"])
    }
    func testExamNamesAndInflectionPresentation() {
        XCTAssertEqual(DictionaryPresentation.exams("zk gk cet4 cet6 ky ielts toefl gre custom"),"中考 / 高考 / CET4 / CET6 / 考研 / IELTS / TOEFL / GRE / custom")
        let relations = [Inflection(lemma: "duplicate",kind: "3"),Inflection(lemma: "duplicate",kind: "s"),Inflection(lemma: "duplicate",kind: "0")]
        XCTAssertEqual(DictionaryPresentation.relation(input: "duplicates",lemma: "duplicate",relations: relations),"你查的 duplicates 是 duplicate 的复数 / 第三人称单数")
    }
    func testRecentSummaryUsesDefinitionAndFirstSentence() {
        let record = HistoryRecord(id: 1,text: "apple",result: "apple [æpl]\nn. 苹果\n标签：中考",created: Date(),kind: "lookup")
        XCTAssertEqual(DictionaryPresentation.recentSummary(record),"苹果")
        XCTAssertEqual(DictionaryPresentation.firstSentence("First sentence. Second sentence."),"First sentence.")
        XCTAssertEqual(DictionaryPresentation.firstSentence("第一句。第二句。"),"第一句。")
    }
    @MainActor func testThemePaletteAndTemplateIconRepresentations() throws {
        XCTAssertEqual(Theme.inkLight.usingColorSpace(.sRGB)?.redComponent,17.0/255)
        XCTAssertEqual(Theme.accentNS.usingColorSpace(.sRGB)?.greenComponent,225.0/255)
        let image = Theme.statusItemImage()
        XCTAssertTrue(image.isTemplate); XCTAssertEqual(image.size,NSSize(width: 18,height: 18))
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        XCTAssertEqual(bitmaps.map(\.pixelsWide),[18,36])
        for bitmap in bitmaps {
            var opaque = 0, transparent = 0
            for y in 0..<bitmap.pixelsHigh { for x in 0..<bitmap.pixelsWide {
                let alpha = try XCTUnwrap(bitmap.colorAt(x: x,y: y)).alphaComponent
                if alpha > 0.95 { opaque += 1 }; if alpha < 0.05 { transparent += 1 }
            } }
            XCTAssertGreaterThan(opaque,0); XCTAssertGreaterThan(transparent,0,"译字必须镂空透明")
        }
    }
}
@MainActor final class PanelOverviewTests: XCTestCase {
    func testOverviewShowsThreeLatestAndHonorsHistorySwitch() async throws {
        let store = try UserStore(path: testDatabasePath()), overview = PanelOverview(store: store)
        for i in 0..<7 { try await store.record(text: "word\(i)",result: "definition",kind: "lookup",elapsed: 0,submitted: true,now: Date(timeIntervalSince1970: Double(i))) }
        _ = try await store.toggleFavorite(text: "apple",result: "苹果")
        overview.refresh()
        for _ in 0..<200 { if overview.recent.count == 3 { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(overview.recent.map(\.text),["word6","word5","word4"])
        XCTAssertEqual(overview.favoriteCount,1)
        // A pinned panel follows the displayed setting even before async persistence.
        overview.refresh(historyEnabled: false)
        for _ in 0..<200 { if overview.recent.isEmpty { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(overview.recent.isEmpty)
        let enabledBeforeSave = try await store.historyEnabled(); XCTAssertTrue(enabledBeforeSave)
        try await store.setHistoryEnabled(false)
        overview.refresh(historyEnabled: true)
        for _ in 0..<200 { if overview.recent.count == 3 { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(overview.recent.count,3)
        overview.refresh()
        for _ in 0..<200 { if overview.recent.isEmpty { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(overview.recent.isEmpty)
        let saved = try await store.history(); XCTAssertEqual(saved.count,7,"只隐藏面板展示，不删除已有历史")
        XCTAssertEqual(overview.favoriteCount,1)
    }
    #if !APP_STORE
    func testOxfordEntryIsStructured() {
        let raw = "what | BrE w\u{252}t, AmE (h)w\u{259}t | A. pronoun \u{2460} (in direct questions) \u{4EC0}\u{4E48} \u{25B8} what is happening? \u{25B8} ask what he wants \u{25B8} three \u{25B8} four \u{25B8} five \u{2461} (in exclamations) B. determiner \u{2460} which"
        let blocks = OxfordFormatter.blocks(raw)
        XCTAssertEqual(blocks.first, .pronunciation("BrE w\u{252}t, AmE (h)w\u{259}t"))
        XCTAssertTrue(blocks.contains(.part("\u{4EE3}\u{8BCD}")))
        XCTAssertTrue(blocks.contains(.part("\u{9650}\u{5B9A}\u{8BCD}")))
        XCTAssertTrue(blocks.contains(.sense(number: "\u{2460}", text: "(in direct questions) \u{4EC0}\u{4E48}")))
        XCTAssertTrue(blocks.contains(.example("what is happening?")))
        XCTAssertEqual(blocks.filter { if case .example = $0 { return true }; return false }.count, 3)
        XCTAssertTrue(blocks.contains(.more(2)))
        XCTAssertTrue(blocks.contains(.sense(number: "\u{2461}", text: "(in exclamations)")))
        XCTAssertEqual(OxfordFormatter.blocks("\u{82F9}\u{679C} apple"), [.text("\u{82F9}\u{679C} apple")])
    }
    #endif
    func testRecentSkipsSingleLetters() {
        XCTAssertFalse(DictionaryPresentation.showsInRecent("h"))
        XCTAssertFalse(DictionaryPresentation.showsInRecent(" a. "))
        XCTAssertTrue(DictionaryPresentation.showsInRecent("go"))
        XCTAssertTrue(DictionaryPresentation.showsInRecent("\u{597D}"))
    }
}
