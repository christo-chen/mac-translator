import XCTest

final class ChineseReverseTests: XCTestCase {
    func testSenseSplittingDropsNotesAndNetworkLinesOnly() {
        let input = "n. 苹果（水果，红色）；发展(演变;变化),省略、方便\n[网络] 噪音;发展\n[计] 省略的；adj. 方便的\n【医】 发展地"
        XCTAssertEqual(ChineseReverseIndex.terms(input).map(\.term),["苹果","发展","省略","方便","省略的","方便的","发展地"])
        XCTAssertEqual(ChineseReverseIndex.terms("vt. 省略\\nvi. 发展").map(\.term),["省略","发展"])
    }
    func testEligibilityAndRankingHaveExplicitBoundaries() {
        func eligible(_ word: String,_ stars: String = "0",_ oxford: String = "0",_ tag: String = "",_ rank: String = "0") -> Bool {
            ChineseReverseIndex.eligible(word: word,collins: stars,oxford: oxford,tag: tag,bnc: rank,frq: "0")
        }
        XCTAssertFalse(eligible("Apple","5")); XCTAssertFalse(eligible("a b c d","5"))
        XCTAssertTrue(eligible("a b c","1")); XCTAssertTrue(eligible("word","0","1")); XCTAssertTrue(eligible("word","0","0","cet4"))
        XCTAssertTrue(eligible("word","0","0","","30000")); XCTAssertFalse(eligible("word","0","0","","30001"))
        let common = ChineseReverseIndex.rank(collins: "3",oxford: "1",bnc: "200",frq: "0",position: 0)
        XCTAssertGreaterThan(common,ChineseReverseIndex.rank(collins: "0",oxford: "0",bnc: "0",frq: "0",position: 0))
        XCTAssertGreaterThan(common,ChineseReverseIndex.rank(collins: "3",oxford: "1",bnc: "200",frq: "0",position: 1))
    }
    func testRealChineseWordsAndLimits() async throws {
        let dictionary = try LocalTests().dictionary()
        let omitted = try await dictionary.reverseLookup("省略")
        XCTAssertEqual(omitted.first?.word,"omit"); XCTAssertLessThanOrEqual(omitted.count,5)
        let apple = try await dictionary.reverseLookup("苹果"); XCTAssertTrue(apple.contains { $0.word == "apple" })
        let development = try await dictionary.reverseLookup("发展",limit: 10)
        XCTAssertTrue(development.contains { $0.word == "develop" }); XCTAssertTrue(development.contains { $0.word == "development" })
        XCTAssertLessThanOrEqual(development.count,10); XCTAssertEqual(Set(development.map(\.word)).count,development.count)
    }
    func testExactAndGrammaticalSuffixesAlwaysShareRanking() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteDatabase(path: url.path)
        try db.exec("CREATE TABLE entries(id INTEGER PRIMARY KEY,word TEXT,phonetic TEXT,definition TEXT,translation TEXT,tag TEXT,exchange TEXT); CREATE TABLE forms(form TEXT,lemma TEXT,kind TEXT); CREATE TABLE chinese_reverse(term TEXT,word TEXT,rank INTEGER);")
        for (index,word) in ["exact","adjective","unrelated","third","fourth"].enumerated() {
            try db.exec("INSERT INTO entries VALUES(\(index),'\(word)','','','省略','','')")
        }
        // A case-insensitive index join must not pull a proper-name entry back into results.
        try db.exec("INSERT INTO entries VALUES(-1,'Exact','','','专有名词','','')")
        try db.exec("INSERT INTO chinese_reverse VALUES('省略','exact',1),('省略的','adjective',9),('省略的','exact',10),('省略号','unrelated',100);")
        let dictionary = try LocalDictionary(path: url.path)
        let first = try await dictionary.reverseLookup("省略",limit: 10)
        XCTAssertEqual(first.map(\.word),["exact","adjective"])
        try db.exec("INSERT INTO chinese_reverse VALUES('省略','third',3),('省略','fourth',2)")
        let second = try await dictionary.reverseLookup("省略",limit: 10)
        XCTAssertEqual(second.map(\.word),["exact","adjective","third","fourth"])
    }
}
