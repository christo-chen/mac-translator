import XCTest
import Foundation

final class LocalTests: XCTestCase {
    static var appRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }
    func dictionary() throws -> LocalDictionary { try LocalDictionary(path: Self.appRoot.appendingPathComponent("Resources/ecdict.sqlite").path) }
    func testNormalization() {
        XCTAssertEqual(TextRouter.normalize("  “DUPLICATES!” \n"), "DUPLICATES")
        XCTAssertEqual(TextRouter.normalize("\t look   forward\n to..."), "look forward to")
        XCTAssertEqual(TextRouter.normalize(" …！？ "), "")
        XCTAssertEqual(TextRouter.normalize("don't"), "don't")
    }
    func testRoutesIncludingConfirmedChineseBoundary() {
        XCTAssertEqual(TextRouter.route("Duplicate"), .local)
        XCTAssertEqual(TextRouter.route("look forward to"), .local)
        XCTAssertEqual(TextRouter.route("one two three four five"), .local)
        XCTAssertEqual(TextRouter.route("one two three four five six"), .translation)
        XCTAssertEqual(TextRouter.route("中华人民共和国万"), .oxford) // Eight characters.
        XCTAssertEqual(TextRouter.route("中华人民共和国万岁"), .translation)
        XCTAssertEqual(TextRouter.route("你好，世界"), .translation)
        XCTAssertEqual(TextRouter.route(""), .empty)
    }
    func testRealInflectionsAndCase() async throws {
        let db = try dictionary()
        let lower = try await db.lookup("duplicates"), upper = try await db.lookup("DUPLICATES")
        XCTAssertEqual(lower, upper)
        XCTAssertTrue(lower.lemmas.contains { $0.word == "duplicate" })
        XCTAssertTrue(lower.relations.contains { $0.lemma == "duplicate" && $0.kind == "s" })
        XCTAssertTrue(lower.relations.contains { $0.lemma == "duplicate" && $0.kind == "3" })
        let went = try await db.lookup("went")
        XCTAssertTrue(went.lemmas.contains { $0.word == "go" })
    }
    func testExactPhrasesAndMissing() async throws {
        let db = try dictionary()
        for term in ["give up", "look forward to", "in terms of"] {
            let result = try await db.lookup(term)
            XCTAssertEqual(result.entries.first?.word, term)
            XCTAssertFalse(result.entries.first?.translation.isEmpty ?? true)
        }
        let missing = try await db.lookup("zzzz_no_such_word_20261116")
        XCTAssertTrue(missing.isEmpty)
    }
    func testStablePrefixLimitAndExactPrefix() async throws {
        let db = try dictionary()
        let first = try await db.candidates("a"), second = try await db.candidates("A")
        XCTAssertEqual(first.count, LocalDictionary.candidateLimit); XCTAssertEqual(first, second)
        XCTAssertEqual(first, first.sorted { $0.lowercased() < $1.lowercased() })
        let percent = try await db.candidates("a%b")
        XCTAssertTrue(percent.allSatisfy { $0.lowercased().hasPrefix("a%b") })
    }
    #if !APP_STORE
    func testUnavailableOxfordDoesNotAffectLocal() async throws {
        let db = try dictionary(), oxford = OxfordDictionary(disabled: true)
        let result = try await db.lookup("duplicate"), extra = await oxford.definition("duplicate")
        XCTAssertNil(extra); XCTAssertFalse(result.isEmpty)
    }
    #endif
    func testFallbackRules() {
        XCTAssertTrue(TextRouter.canTranslateMiss("unknown phrase", result: .empty, oxford: nil))
        XCTAssertTrue(TextRouter.canTranslateMiss("zzzzunknown", result: .empty, oxford: nil))
        XCTAssertTrue(TextRouter.canTranslateMiss("新词", result: .empty, oxford: nil))
        XCTAssertFalse(TextRouter.canTranslateMiss("苹果", result: .empty, oxford: "apple"))
    }
    func testPerformanceSummaryHasNoInput() throws {
        let store = Performance()
        for i in 1...20 { store.record(.localResult, milliseconds: Double(i)) }
        let data = try XCTUnwrap(store.json().data(using: .utf8))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metrics = root["metrics"] as! [String: [String: Any]], summary = metrics["localResult"]!
        XCTAssertEqual(summary["count"] as? Int, 20)
        XCTAssertEqual(summary["median_ms"] as? Double, 10.5)
        XCTAssertEqual(summary["p95_ms"] as? Double, 19)
        XCTAssertEqual(summary["max_ms"] as? Double, 20)
        XCTAssertFalse(store.json().contains("Authorization"))
    }
    func testTypographicApostropheMatchesDictionary() {
        XCTAssertEqual(TextRouter.normalize("what\u{2019}s"), "what's")
        XCTAssertEqual(TextRouter.normalize("\u{2018}don\u{2019}t\u{2019}"), "don't")
        XCTAssertEqual(TextRouter.route("what\u{2019}s"), .local)
    }
}
