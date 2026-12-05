#if !APP_STORE
import XCTest
import Foundation

private final class UpdateProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (Int,Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            Self.lock.lock();let handler = Self.handler;Self.lock.unlock()
            let (status,data) = try XCTUnwrap(handler)(request)
            client?.urlProtocol(self,didReceive: HTTPURLResponse(url: request.url!,statusCode: status,httpVersion: nil,headerFields: nil)!,cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self,didLoad: data);client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError: error) }
    }
    override func stopLoading() {}
}
private final class UpdateCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock();defer { lock.unlock() };return value }
    func increment() { lock.lock();value += 1;lock.unlock() }
}
private final class UpdateMemory: UpdateStateStore {
    var value = UpdateState()
    func load() throws -> UpdateState { value }
    func save(_ value: UpdateState) throws { self.value = value }
}
private final class UpdateTestTime: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 100_000)
    private var sleeps: [(Date,CheckedContinuation<Void,Error>)] = []
    var now: Date { lock.lock();defer { lock.unlock() };return date }
    var pending: Int { lock.lock();defer { lock.unlock() };return sleeps.count }
    func advance(_ seconds: TimeInterval) {
        lock.lock();date.addTimeInterval(seconds);let ready = sleeps.filter { $0.0 <= date };sleeps.removeAll { $0.0 <= date };lock.unlock()
        for row in ready { row.1.resume() }
    }
    func sleep(_ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            lock.lock();sleeps.append((date.addingTimeInterval(seconds),continuation));lock.unlock()
        }
        try Task.checkCancellation()
    }
    var clock: UpdateClock { UpdateClock(now: { self.now },sleep: { try await self.sleep($0) }) }
}
private final class UpdateRequestGate: @unchecked Sendable {
    private let lock = NSLock(),gate = DispatchSemaphore(value: 0)
    private var requests = 0
    var count: Int { lock.lock();defer { lock.unlock() };return requests }
    func begin() { lock.lock();requests += 1;let first = requests == 1;lock.unlock();if first { _ = gate.wait(timeout: .now()+3) } }
    func release() { gate.signal() }
}
@MainActor final class AppUpdateTests: XCTestCase {
    private let configuration = UpdateConfiguration(repository: "christo-chen/mac-translator",currentVersion: "0.2.0")
    private func client(_ handler: @escaping (URLRequest) throws -> (Int,Data)) -> GitHubUpdateClient {
        UpdateProtocol.lock.lock();UpdateProtocol.handler = handler;UpdateProtocol.lock.unlock()
        let config = URLSessionConfiguration.ephemeral;config.protocolClasses = [UpdateProtocol.self]
        return GitHubUpdateClient(configuration: configuration,session: URLSession(configuration: config))
    }
    private func release(_ tag: String = "v0.3.0",draft: Bool = false,prerelease: Bool = false,url: String = "https://github.com/christo-chen/mac-translator/releases/tag/v0.3.0") -> Data {
        try! JSONSerialization.data(withJSONObject: ["tag_name":tag,"draft":draft,"prerelease":prerelease,"html_url":url])
    }
    private func settle(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<200 { if condition() { return };try await Task.sleep(nanoseconds: 2_000_000) }
        XCTFail("更新状态未在测试期限内就绪")
    }
    func testNumericVersionsPrefixPaddingAndInvalidTags() {
        XCTAssertGreaterThan(AppVersion("0.10.0")!,AppVersion("0.9.0")!)
        XCTAssertEqual(AppVersion("v0.2.0"),AppVersion("0.2"));XCTAssertEqual(AppVersion("00.02.000"),AppVersion("0.2"))
        for raw in ["","v","V0.2.0","0..2","0.2-beta","0.2+build"," 0.2","0.2\n","0.2\r\n","1.","-1.2","版本0.2"] { XCTAssertNil(AppVersion(raw)) }
        XCTAssertGreaterThan(AppVersion("999999999999999999999999.0")!,AppVersion("99999999999999999999999.0")!)
    }
    func testPublicRequestHeadersNoCredentialsAndTenSecondTimeout() async throws {
        let data = release()
        let service = client { request in
            XCTAssertEqual(request.url?.absoluteString,"https://api.github.com/repos/christo-chen/mac-translator/releases/latest")
            XCTAssertEqual(request.httpMethod,"GET");XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"),"MacTranslator/0.2.0")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"),"application/vnd.github+json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"),"en");XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"));XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Device-ID"));XCTAssertEqual(request.timeoutInterval,10)
            return (200,data)
        }
        let value = try await service.latest();XCTAssertEqual(value?.version,"0.3.0")
    }
    func testDraftPrereleaseAndUnparseableTagMeanNoUpdate() async throws {
        for data in [release(draft: true),release(prerelease: true),release("v0.3.0-beta")] {
            let value = try await client { _ in (200,data) }.latest();XCTAssertNil(value)
        }
    }
    func testDownloadURLRejectsOtherHostsReposCredentialsAndTraversal() {
        XCTAssertTrue(configuration.safeDownload(URL(string: "https://github.com/christo-chen/mac-translator/releases/tag/v0.3.0")!))
        for link in ["http://github.com/christo-chen/mac-translator/releases/tag/v0.3.0","https://github.com.attacker.invalid/christo-chen/mac-translator/releases/tag/v0.3.0","https://github.com/other/repository/releases/tag/v0.3.0","https://github.com/christo-chen/mac-translator/releases-extra/tag/v0.3.0","https://github.com/christo-chen/mac-translator/releases/%2e%2e/issues","https://github.com/christo-chen/mac-translator/releases/%2fissues"] {
            XCTAssertFalse(configuration.safeDownload(URL(string: link)!),link)
        }
        var authenticated = URLComponents(string: "https://github.com/christo-chen/mac-translator/releases/tag/v0.3.0")!
        authenticated.user = "synthetic-user"
        XCTAssertFalse(configuration.safeDownload(authenticated.url!))
        XCTAssertFalse(UpdateConfiguration(repository: "",currentVersion: "0.2.0").enabled)
        XCTAssertFalse(UpdateConfiguration(repository: "../other/repo",currentVersion: "0.2.0").enabled)
    }
    func testHTTPFailureAndUnsafeReleaseURLProduceManualFailure() async {
        for (status,data) in [(503,release()),(200,release(url: "https://attacker.invalid/download"))] {
            let model = UpdateModel(configuration: configuration,fetcher: client { _ in (status,data) })
            await model.check(automatic: false);XCTAssertEqual(model.message,"检查失败，请稍后再试");XCTAssertNil(model.banner)
        }
    }
    func testAttemptThrottleIncludesFailureManualBypassesAndUpdatesTimestamp() async {
        let requests = UpdateCounter();let time = UpdateTestTime(),store = UpdateMemory()
        let model = UpdateModel(configuration: configuration,store: store,fetcher: client { _ in requests.increment();return (503,Data()) },clock: time.clock)
        await model.check(automatic: true);XCTAssertEqual(requests.count,1);XCTAssertEqual(model.result,.idle)
        time.advance(86_399);await model.check(automatic: true);XCTAssertEqual(requests.count,1)
        time.advance(1);await model.check(automatic: true);XCTAssertEqual(requests.count,2)
        await model.check(automatic: false);await model.check(automatic: false);XCTAssertEqual(requests.count,4)
        XCTAssertEqual(store.value.lastAttempt,time.now)
    }
    func testDisablingAutomaticSendsNothingButManualStillWorks() async {
        let requests = UpdateCounter();let data = release(),store = UpdateMemory()
        let model = UpdateModel(configuration: configuration,store: store,fetcher: client { _ in requests.increment();return (200,data) })
        model.setAutomatic(false);await model.check(automatic: true);XCTAssertEqual(requests.count,0)
        await model.check(automatic: false);XCTAssertEqual(requests.count,1);XCTAssertEqual(model.message,"发现新版本 0.3.0")
        XCTAssertNil(model.banner);XCTAssertFalse(store.value.automatic)
    }
    func testIgnorePersistsOnlySuppressesThatAutomaticVersionAndManualStillShowsIt() async {
        let store = UpdateMemory(),time = UpdateTestTime();var data = release()
        let model = UpdateModel(configuration: configuration,store: store,fetcher: client { _ in (200,data) },clock: time.clock)
        await model.check(automatic: true);XCTAssertEqual(model.banner?.version,"0.3.0")
        model.ignore();XCTAssertNil(model.banner);XCTAssertEqual(store.value.ignoredVersion,"0.3.0")
        await model.check(automatic: false);XCTAssertEqual(model.manualRelease?.version,"0.3.0");XCTAssertNil(model.banner)
        data = release("v0.4.0");time.advance(UpdateModel.interval);await model.check(automatic: true)
        XCTAssertEqual(model.banner?.version,"0.4.0")
        let restored = UpdateModel(configuration: configuration,store: store)
        XCTAssertEqual(restored.banner?.version,"0.4.0")
        model.ignore();data = release("v0.3.0");time.advance(UpdateModel.interval)
        await model.check(automatic: true);XCTAssertNil(model.banner)
        XCTAssertNil(UpdateModel(configuration: configuration,store: store).banner)
        await model.check(automatic: false);XCTAssertEqual(model.manualRelease?.version,"0.3.0")
    }
    func testInstalledSameOrNewerVersionClearsPersistedAutomaticDiscoveryBeforeDisplay() {
        for installed in ["0.3.0","0.3","0.4.0","1.0"] {
            let store = UpdateMemory();store.value.discovered = .init(version: "0.3.0",url: URL(string: "https://github.com/christo-chen/mac-translator/releases/tag/v0.3.0")!)
            let model = UpdateModel(configuration: .init(repository: configuration.repository,currentVersion: installed),store: store)
            XCTAssertNil(model.banner);XCTAssertNil(model.state.discovered);XCTAssertNil(store.value.discovered)
        }
    }
    func testInvalidCachedVersionAndUnsafeCachedURLAreDeleted() {
        for cached in [AppRelease(version: "bad",url: URL(string: "https://github.com/christo-chen/mac-translator/releases/tag/bad")!),AppRelease(version: "0.4.0",url: URL(string: "https://attacker.invalid")!)] {
            let store = UpdateMemory();store.value.discovered = cached
            let model = UpdateModel(configuration: configuration,store: store)
            XCTAssertNil(model.banner);XCTAssertNil(store.value.discovered)
        }
    }
    func testControlledLaunchDelayAndNextDayCheckWhileRunning() async throws {
        let time = UpdateTestTime();let requests = UpdateCounter();let data = release("v0.1.0")
        let model = UpdateModel(configuration: configuration,fetcher: client { _ in requests.increment();return (200,data) },clock: time.clock)
        model.start();try await settle { time.pending == 1 }
        time.advance(9);XCTAssertEqual(requests.count,0)
        time.advance(1);try await settle { requests.count == 1 && time.pending == 1 }
        time.advance(86_399);XCTAssertEqual(requests.count,1)
        time.advance(1);try await settle { requests.count == 2 && time.pending == 1 }
        model.stop();time.advance(UpdateModel.interval);await Task.yield()
    }
    func testSuccessfulManualOlderReleaseShowsCurrentVersionAndDoesNotCreateAutomaticBanner() async {
        let data = release("v0.1.0")
        let model = UpdateModel(configuration: configuration,fetcher: client { _ in (200,data) })
        await model.check(automatic: false);XCTAssertEqual(model.message,"已是最新版本（0.2.0）");XCTAssertNil(model.banner)
    }
    func testConcurrentManualChecksShareOneRequest() async throws {
        let gate = UpdateRequestGate(),data = release()
        let model = UpdateModel(configuration: configuration,fetcher: client { _ in gate.begin();return (200,data) })
        let first = Task { await model.check(automatic: false) }
        try await settle { gate.count == 1 }
        let second = Task { await model.check(automatic: false) }
        await Task.yield();XCTAssertEqual(gate.count,1)
        gate.release();await first.value;await second.value
        XCTAssertEqual(gate.count,1);XCTAssertEqual(model.message,"发现新版本 0.3.0")
    }
    func testDisablingAnInflightAutomaticCheckDiscardsResultAndManualCanRetry() async throws {
        let gate = UpdateRequestGate(),data = release()
        let model = UpdateModel(configuration: configuration,fetcher: client { _ in gate.begin();return (200,data) })
        let automatic = Task { await model.check(automatic: true) }
        try await settle { gate.count == 1 };model.setAutomatic(false);gate.release()
        XCTAssertNil(model.banner);XCTAssertNil(model.state.discovered)
        await model.check(automatic: false);await automatic.value
        XCTAssertEqual(model.manualRelease?.version,"0.3.0");XCTAssertEqual(gate.count,2)
    }
    func testEmptyRepositoryDisablesAllChecksIncludingManual() async {
        let count = UpdateCounter();let data = release()
        let model = UpdateModel(configuration: .init(repository: "",currentVersion: "0.2.0"),fetcher: client { _ in count.increment();return (200,data) })
        model.start();await model.check(automatic: true);await model.check(automatic: false)
        XCTAssertFalse(model.enabled);XCTAssertEqual(count.count,0);XCTAssertEqual(model.result,.idle)
    }
    func testStateFileRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at: root) }
        let store = UpdateStateFile(url: root.appendingPathComponent("updates.plist"))
        var value = UpdateState();value.automatic = false;value.lastAttempt = Date(timeIntervalSince1970: 42);value.ignoredVersion = "0.3"
        try store.save(value);XCTAssertEqual(try store.load(),value)
    }
}
#endif
