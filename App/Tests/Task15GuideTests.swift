#if !APP_STORE
import XCTest
import CoreGraphics

@MainActor private final class SearchClock { var now = 0.0 }
private actor SearchFixture: DictionarySettingsAccess {
    enum Mode { case filtered,unchanged,missingField,already,unreadable }
    let mode: Mode
    var query = "",typed = "",pressed = 0
    init(_ mode: Mode) { self.mode = mode;if mode == .already { query = "Oxford" } }
    func launch() -> Int32 { 42 }
    func windows(_ pid: Int32,deadline: Double) -> [Int] { [1] }
    func searchFields(_ pid: Int32,deadline: Double) -> [Int] { mode == .missingField ? [] : [2] }
    func settingsItems(_ pid: Int32,deadline: Double) -> [Int] { [3] }
    func pressSettings(_ item: Int,deadline: Double) { pressed += 1 }
    func fillSearch(_ field: Int,text: String,deadline: Double) { query = text;typed = text }
    func listSnapshot(_ field: Int,deadline: Double) throws -> DictionarySearchSnapshot {
        if mode == .unreadable { throw DictionarySettingsFailure.list }
        let filtered = mode == .already || (mode == .filtered && !typed.isEmpty)
        return .init(query: query,rows: filtered ? [query+" dictionary"] : ["Wikipedia","Oxford Dictionary of English","牛津英汉汉英词典"])
    }
}
@MainActor final class Task15GuideTests: XCTestCase {
    private func run(_ mode: SearchFixture.Mode,query: String = "Oxford") async throws -> (DictionarySettingsSession,SearchFixture) {
        let clock = SearchClock(),fixture = SearchFixture(mode)
        let session = DictionarySettingsSession(access: fixture,clock: { clock.now },automatic: false,pause: { clock.now += 0.25;await Task.yield() })
        session.open(search: query)
        for _ in 0..<500 { if !session.busy { return (session,fixture) };try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("Search verification did not finish");return (session,fixture)
    }
    func testInputAndFilteredListAreRequiredForSuccessInBothLanguages() async throws {
        for query in ["Oxford","牛津"] {
            let (session,fixture) = try await run(.filtered,query: query)
            XCTAssertEqual(session.successQuery,query);XCTAssertFalse(session.manual);XCTAssertNil(session.failure)
            let typed = await fixture.typed;XCTAssertEqual(typed,query)
        }
    }
    func testUnchangedFullListContainingOxfordStillFails() async throws {
        let (session,_) = try await run(.unchanged)
        XCTAssertTrue(session.manual);XCTAssertNil(session.successQuery);XCTAssertEqual(session.failure,.filter)
    }
    func testMissingSearchOrUnreadableListFallsBackWithoutTyping() async throws {
        for mode in [SearchFixture.Mode.missingField,.unreadable] {
            let (session,fixture) = try await run(mode)
            XCTAssertTrue(session.manual);XCTAssertNil(session.successQuery)
            let typed = await fixture.typed;XCTAssertEqual(typed,"")
        }
    }
    func testAlreadyFilteredSearchIsIdempotentAndMixedRowsCannotConfirm() async throws {
        let (session,_) = try await run(.already)
        XCTAssertEqual(session.successQuery,"Oxford")
        let mixed = DictionarySearchSnapshot(query: "Oxford",rows: ["Wikipedia","Oxford Dictionary of English"])
        XCTAssertFalse(mixed.confirms("Oxford",after: mixed))
        XCTAssertFalse(DictionarySearchSnapshot(query: "Oxford",rows: []).matches("Oxford"))
        XCTAssertFalse(DictionarySearchSnapshot(query: "Oxford",rows: ["Oxford dictionary"],complete: false).matches("Oxford"))
    }
    func testChineseUnicodeEventsAndTargetPidAreGeneratedWithoutPosting() throws {
        var texts: [String] = [],pids: [Int32] = [],checks = 0
        try DictionarySearchInput.send("牛津",pid: 42,validate: { checks += 1 },post: { event,pid in
            pids.append(pid)
            if event.type == .keyDown,!event.flags.contains(.maskCommand),event.getIntegerValueField(.keyboardEventKeycode) == 0 {
                var length = 0,buffer = [UniChar](repeating: 0,count: 32)
                event.keyboardGetUnicodeString(maxStringLength: 32,actualStringLength: &length,unicodeString: &buffer)
                if length > 0 { texts.append(String(utf16CodeUnits: buffer,count: length)) }
            }
        })
        XCTAssertEqual(texts,["牛","津"]);XCTAssertTrue(pids.allSatisfy { $0 == 42 });XCTAssertEqual(checks,8)
        XCTAssertEqual(DictionarySearchInput.keys("牛津").filter { $0.command }.count,2)
        XCTAssertEqual(DictionarySearchInput.keys("牛津").suffix(2).map(\.down),[true,false])
    }
    func testFocusOrDeadlineLossStopsBeforeFurtherKeyEvents() throws {
        var checks = 0,events = 0
        XCTAssertThrowsError(try DictionarySearchInput.send("Oxford",pid: 42,validate: { checks += 1;if checks == 4 { throw DictionarySettingsFailure.focus } },post: { _,_ in events += 1 }))
        XCTAssertEqual(events,3)
        XCTAssertThrowsError(try DictionarySearchInput.send("牛津",pid: 0,validate: {},post: { _,_ in XCTFail("No event may go to an unspecified process") }))
    }
}
#endif
