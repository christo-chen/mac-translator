import XCTest
import Foundation

func testDatabasePath(_ name: String = UUID().uuidString) throws -> String {
    let dir = LocalTests.appRoot.appendingPathComponent("build/TestData/\(name)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("test.sqlite").path
}
final class CacheTests: XCTestCase {
    func testCacheHitAndDirectionModelPromptIsolation() async throws {
        let cache = try TranslationCache(path: testDatabasePath())
        let a = CacheKey(text: " Hello   world! ", direction: .toChinese)
        try await cache.put(a, value: "你好")
        let hit = try await cache.get(CacheKey(text: "Hello world", direction: .toChinese))
        XCTAssertEqual(hit, "你好")
        for key in [CacheKey(text: "Hello world", direction: .toEnglish), CacheKey(text: "Hello world", direction: .toChinese, model: "other"), CacheKey(text: "Hello world", direction: .toChinese, promptVersion: "v2")] {
            let value = try await cache.get(key); XCTAssertNil(value)
        }
    }
    func testLRUEvictionAndClearAndReopen() async throws {
        let path = try testDatabasePath()
        let cache = try TranslationCache(path: path, limit: 2)
        let keys = ["a", "b", "c"].map { CacheKey(text: $0, direction: .toChinese) }
        try await cache.put(keys[0], value: "A"); try await cache.put(keys[1], value: "B")
        _ = try await cache.get(keys[0]); try await cache.put(keys[2], value: "C")
        let a = try await cache.get(keys[0]), b = try await cache.get(keys[1]); XCTAssertEqual(a, "A"); XCTAssertNil(b)
        let reopened = try TranslationCache(path: path, limit: 2), c = try await reopened.get(keys[2]); XCTAssertEqual(c, "C")
        try await reopened.clear(); let empty = try await reopened.get(keys[0]); XCTAssertNil(empty)
    }
    func testUncollectedPhraseFallback() async throws {
        let dictionary = try LocalTests().dictionary()
        let input = "zzzz unknown phrase", result = try await dictionary.lookup(input)
        XCTAssertTrue(result.isEmpty); XCTAssertTrue(TextRouter.canTranslateMiss(input, result: result, oxford: nil))
    }
}
