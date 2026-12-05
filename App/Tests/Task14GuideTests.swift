#if !APP_STORE
import XCTest

private final class GuideClock: @unchecked Sendable { private let lock = NSLock();private var storage = 0.0;var value: Double { get { lock.lock();defer { lock.unlock() };return storage } set { lock.lock();storage = newValue;lock.unlock() } } }
private actor FakeSettingsAccess: DictionarySettingsAccess {
    let clock: GuideClock
    var errorAt = "",ambiguous = ""
    var startup: Double = 0,settings: Double = 0
    var opened = false
    var mutations: [String] = []
    var filled = ""
    init(_ clock: GuideClock,error: String = "",ambiguous: String = "",startup: Double = 0,settings: Double = 0) { self.clock = clock; errorAt = error; self.ambiguous = ambiguous; self.startup = startup; self.settings = settings }
    func launch() throws -> Int32 { if errorAt == "launch" { throw DictionarySettingsFailure.launch }; return 42 }
    func windows(_ pid: Int32,deadline: Double) throws -> [Int] { clock.value += startup; if errorAt == "windows" { throw DictionarySettingsFailure.windows }; return [1] }
    func searchFields(_ pid: Int32,deadline: Double) throws -> [Int] {
        if errorAt == "search" { throw DictionarySettingsFailure.search }
        if ambiguous == "search" { return [2,3] }
        return opened ? [2] : []
    }
    func settingsItems(_ pid: Int32,deadline: Double) throws -> [Int] {
        if errorAt == "menu" { throw DictionarySettingsFailure.menu }
        return ambiguous == "menu" ? [3,4] : [3]
    }
    func pressSettings(_ item: Int,deadline: Double) throws { mutations.append("settings"); opened = true; clock.value += settings; if errorAt == "press" { throw DictionarySettingsFailure.menu } }
    func listSnapshot(_ field: Int,deadline: Double) -> DictionarySearchSnapshot {
        .init(query: filled,rows: filled.isEmpty ? ["Wikipedia","Oxford Dictionary of English","牛津英汉汉英词典"] : [filled+" dictionary"])
    }
    func fillSearch(_ field: Int,text: String,deadline: Double) throws { if errorAt == "write" { throw DictionarySettingsFailure.write }; mutations.append("search"); filled = text }
}
private actor DelayedSettingsLaunch: DictionarySettingsAccess {
    var continuation: CheckedContinuation<Int32,Never>?
    var mutations = 0
    func launch() async -> Int32 { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(returning: 42);continuation = nil }
    func waiting() -> Bool { continuation != nil }
    func windows(_ pid: Int32,deadline: Double) -> [Int] { [1] }
    func searchFields(_ pid: Int32,deadline: Double) -> [Int] { [2] }
    func settingsItems(_ pid: Int32,deadline: Double) -> [Int] { [3] }
    func pressSettings(_ item: Int,deadline: Double) { mutations += 1 }
    func listSnapshot(_ field: Int,deadline: Double) -> DictionarySearchSnapshot { .init(query: "",rows: ["Wikipedia"]) }
    func fillSearch(_ field: Int,text: String,deadline: Double) { mutations += 1 }
}
private final class GuidePreferenceStore: PanelPreferenceStore {
    var values = PanelPreferenceValues(selectionEnabled: true,pinned: true)
    func load() throws -> PanelPreferenceValues { values }
    func save(_ values: PanelPreferenceValues) throws { self.values = values }
}
@MainActor final class Task14GuideTests: XCTestCase {
    private func settled(_ session: DictionarySettingsSession) async throws {
        for _ in 0..<500 { if !session.busy { return };try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("Settings session did not settle")
    }
    func testSuccessfulSettingsAccessUsesOnlyAllowedActionsAndChineseSearch() async throws {
        let clock = GuideClock(),access = FakeSettingsAccess(GuideClock())
        let session = DictionarySettingsSession(access: access,clock: { clock.value },automatic: false)
        session.open(search: "Oxford");try await settled(session)
        XCTAssertFalse(session.manual);let firstActions = await access.mutations,firstText = await access.filled;XCTAssertEqual(firstActions,["settings","search"]);XCTAssertEqual(firstText,"Oxford")
        session.open(search: "牛津");try await settled(session)
        let text = await access.filled,actions = await access.mutations;XCTAssertEqual(text,"牛津");XCTAssertEqual(actions,["settings","search","search"])
    }
    func testSeparateFiveAndThreeSecondBudgets() async throws {
        XCTAssertEqual(DictionarySettingsPolicy.launchTimeout,5);XCTAssertEqual(DictionarySettingsPolicy.settingsTimeout,3)
        let clock = GuideClock()
        let successful = FakeSettingsAccess(clock,startup: 4.99,settings: 2.99)
        let session = DictionarySettingsSession(access: successful,clock: { clock.value },automatic: false)
        session.open(search: "Oxford");try await settled(session)
        XCTAssertFalse(session.manual);XCTAssertEqual(clock.value,7.98,accuracy: 0.0001)
    }
    func testLaunchAndSettingsDeadlineBoundariesPreventLaterMutations() async throws {
        for (startup,settings,expected) in [(5.0,0.0,DictionarySettingsFailure.launchTimeout),(4.0,3.0,.settingsTimeout)] {
            let clock = GuideClock()
            let fake = FakeSettingsAccess(clock,startup: startup,settings: settings)
            let session = DictionarySettingsSession(access: fake,clock: { clock.value },automatic: false)
            session.open(search: "Oxford");try await settled(session)
            XCTAssertEqual(session.failure,expected);XCTAssertTrue(session.manual)
            let actions = await fake.mutations;XCTAssertFalse(actions.contains("search"))
        }
    }
    func testEachAccessFailureStopsAndFallsBackWithoutFurtherActions() async throws {
        for stage in ["launch","windows","menu","press","search","write"] {
            let clock = GuideClock(),fake = FakeSettingsAccess(GuideClock(),error: stage)
            let session = DictionarySettingsSession(access: fake,clock: { clock.value },automatic: false)
            session.open(search: "Oxford");try await settled(session)
            XCTAssertTrue(session.manual,stage);XCTAssertNotNil(session.failure,stage)
            let actions = await fake.mutations;XCTAssertFalse(actions.contains("search"),stage)
        }
    }
    func testAmbiguousMenuOrSearchNeverMutates() async throws {
        for stage in ["menu","search"] {
            let clock = GuideClock(),fake = FakeSettingsAccess(GuideClock(),ambiguous: stage)
            let session = DictionarySettingsSession(access: fake,clock: { clock.value },automatic: false)
            session.open(search: "Oxford");try await settled(session)
            let actions = await fake.mutations;XCTAssertTrue(session.manual);XCTAssertTrue(actions.isEmpty)
        }
    }
    func testStalledLaunchDeadlineAndCloseDiscardLateCompletion() async throws {
        for close in [false,true] {
            let clock = GuideClock(),access = DelayedSettingsLaunch()
            let session = DictionarySettingsSession(access: access,clock: { clock.value },automatic: false)
            session.open(search: "Oxford")
            for _ in 0..<100 { if await access.waiting() { break };try await Task.sleep(nanoseconds: 1_000_000) }
            let waiting = await access.waiting();XCTAssertTrue(waiting)
            if close { session.stop() } else { clock.value = 5;session.tick();XCTAssertEqual(session.failure,.launchTimeout);XCTAssertTrue(session.manual) }
            await access.release();try await Task.sleep(nanoseconds: 2_000_000)
            let count = await access.mutations;XCTAssertEqual(count,0);XCTAssertFalse(session.busy)
        }
    }
    func testRecommendationOnlyEmptyMenuAndGoDoesNotHandlePreference() throws {
        let unavailable = Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,SystemDictionaryReadiness.disabled) })
        XCTAssertTrue(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: unavailable,handled: false,empty: true))
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: unavailable,handled: false,empty: false))
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .result,allowed: true,states: unavailable,handled: false))
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: unavailable,handled: true))
        let available = Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,SystemDictionaryReadiness.available) })
        XCTAssertFalse(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: available,handled: false))
        let store = GuidePreferenceStore(),preferences = PanelPreferences(store: store)
        var opens = 0
        DictionaryRecommendationAction.enable.perform(preferences: preferences) { opens += 1 }
        XCTAssertEqual(opens,1);XCTAssertFalse(preferences.values.oxfordGuideHandled)
        XCTAssertTrue(DictionaryRecommendationPolicy.shouldShow(kind: .menu,allowed: true,states: unavailable,handled: preferences.values.oxfordGuideHandled))
        DictionaryRecommendationAction.dismiss.perform(preferences: preferences) { opens += 1 }
        XCTAssertEqual(opens,1);XCTAssertTrue(preferences.values.oxfordGuideHandled)
        let reloaded = PanelPreferences(store: store)
        XCTAssertTrue(reloaded.values.oxfordGuideHandled);XCTAssertTrue(reloaded.values.pinned);XCTAssertTrue(reloaded.values.selectionEnabled)
    }
}
#endif
