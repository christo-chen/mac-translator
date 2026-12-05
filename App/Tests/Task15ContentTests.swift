import XCTest

@MainActor final class Task15ContentTests: XCTestCase {
    #if !APP_STORE
    func testAppleOxfordAccessibilityTextMatchesDisplayedFixtureAndExampleLimit() throws {
        let raw = try XCTUnwrap(UITestDictionaryFixtures.bilingual["苹果"])
        let entry = ChineseOxfordFormatter.entry(raw)
        XCTAssertEqual(entry.accessibilityText,"苹果 pínɡɡuǒ\n名词\napple")
        let limited = ChineseOxfordFormatter.entry("苹果 píngguǒ noun apple ▸ first ▸ second",exampleLimit: 1).accessibilityText
        XCTAssertTrue(limited.contains("▸ first"));XCTAssertTrue(limited.contains("另有 1 条例句"));XCTAssertFalse(limited.contains("second"))
    }
    #endif
    func testMarkdownPlainTextRecognizesRequestedSyntaxAndPreservesLiteralContent() {
        let source = "# Heading\n**bold** and *italic* and __strong__ and _emphasis_\n- `a*b`\n+ item\n1. numbered\nC# snake_case_value a*b \\*literal\\* **unfinished"
        XCTAssertEqual(MarkdownPlainText.clean(source),"Heading\nbold and italic and strong and emphasis\na*b\nitem\nnumbered\nC# snake_case_value a*b *literal* **unfinished")
        XCTAssertEqual(MarkdownPlainText.clean("### **nested *words***"),"nested words")
    }
    func testHistoryNewWritesArePlainAndOldDatabaseTextIsNotMigrated() async throws {
        let path = try testDatabasePath(),store = try UserStore(path: path)
        try await store.record(text: "recieve",result: "**receive** is `correct`",kind: "translation",elapsed: 2,submitted: true)
        let records = try await store.history();XCTAssertEqual(records.first?.result,"receive is correct")
        let db = try SQLiteDatabase(path: path)
        try db.exec("INSERT INTO history(text,result,created,kind) VALUES ('legacy','**McGroin** is a *name*',0,'translation')")
        let old = try await store.history(search: "legacy").first!
        XCTAssertEqual(old.result,"**McGroin** is a *name*");XCTAssertEqual(old.plainResult,"McGroin is a name")
        XCTAssertEqual(DictionaryPresentation.recentSummary(old),"McGroin is a name")
        let model = try DetailTests().query();model.restore(text: old.text,snapshot: old.plainResult)
        XCTAssertEqual(model.savedSnapshot,"McGroin is a name");model.hide()
        let raw = try db.prepare("SELECT result FROM history WHERE text='legacy'");XCTAssertTrue(try raw.row());XCTAssertEqual(raw.text(0),old.result)
    }
    func testPlainHistoryLiteralCodeSurvivesReopenWithoutSecondMarkdownPass() async throws {
        let path = try testDatabasePath(),store = try UserStore(path: path)
        try await store.record(text: "code",result: "`**literal**` and \\*escaped\\*",kind: "translation",elapsed: 2,submitted: true)
        let first = try await store.history().first!
        XCTAssertEqual(first.result,"**literal** and *escaped*");XCTAssertEqual(first.plainResult,first.result);XCTAssertEqual(first.kind,"translation")
        let reopened = try UserStore(path: path),saved = try await reopened.history().first!
        XCTAssertEqual(saved.plainResult,first.result);XCTAssertTrue(saved.resultIsPlain)
        try await reopened.record(text: "code",result: saved.plainResult,kind: "translation",elapsed: 2,submitted: true,resultIsPlain: true)
        let repeated = try await reopened.history().first!;XCTAssertEqual(repeated.plainResult,first.result)
    }
    func testCsvCleansDefinitionsKeepsSourceAndEscapesFields() {
        let row = SavedWord(text: "C#",result: "# Result\n- **a** \"quoted\" `value`",created: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(row.plainResult,"Result\na \"quoted\" value")
        let csv = UserStore.csv([row]);XCTAssertTrue(csv.contains("\"C#\",\"Result\na \"\"quoted\"\" value\""));XCTAssertFalse(csv.contains("**"))
    }
    func testCcedictSemicolonSubitemsHaveIndependentExactTargets() async throws {
        let entries = [CEDICTEntry(traditional: "方便",simplified: "方便",pinyin: "fāngbiàn",definitions: ["convenient; suitable","to facilitate; to make things easy"])]
        XCTAssertEqual(CEDICTPresentation.subitems(entries[0].definitions[0]),["convenient","suitable"])
        let collected: Set<String> = ["convenient","suitable","facilitate"]
        let terms = entries.flatMap(\.definitions).flatMap(CEDICTPresentation.subitems).map { CEDICTView.target($0,collected: collected) }
        XCTAssertEqual(terms,["convenient","suitable","facilitate",nil])
        XCTAssertEqual(CEDICTPresentation.englishWords(entries),["convenient","suitable","facilitate","make things easy"])
        XCTAssertEqual(CEDICTPresentation.subitems(" ; suitable;  "),["suitable"])
    }
}
