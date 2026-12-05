import XCTest
import Foundation

final class ProxyFixtureNetwork: NetworkTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [URLRequest] = []
    let respond: @Sendable (URLRequest) throws -> [NetworkEvent]
    init(_ respond: @escaping @Sendable (URLRequest) throws -> [NetworkEvent] = { _ in MockNetwork.good }) { self.respond = respond }
    var requests: [URLRequest] { lock.lock();defer { lock.unlock() };return saved }
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent,Error> {
        lock.lock();saved.append(request);lock.unlock()
        return AsyncThrowingStream { continuation in
            do { for event in try respond(request) { continuation.yield(event) };continuation.finish() }
            catch { continuation.finish(throwing: error) }
        }
    }
    static func error(_ code: AIProxyFailure) -> [NetworkEvent] {
        [.response(429,"application/json")]+Data("{\"error\":{\"code\":\"\(code.rawValue)\"}}".utf8).map { .data(Data([$0])) }
    }
    static func json(_ object: [String:Any]) throws -> [NetworkEvent] { [.response(200,"application/json"),.data(try JSONSerialization.data(withJSONObject: object))] }
}
private final class ProxyFixtureState: @unchecked Sendable {
    private let lock = NSLock()
    private var secret = "",instant = Date(timeIntervalSince1970: 1795737599)
    var key: String { get { lock.lock();defer { lock.unlock() };return secret } set { lock.lock();secret = newValue;lock.unlock() } }
    var now: Date { get { lock.lock();defer { lock.unlock() };return instant } set { lock.lock();instant = newValue;lock.unlock() } }
}
@MainActor final class Task17ProxyTests: XCTestCase {
    private let base = URL(string: "https://proxy.invalid")!
    private let device = "11111111-1111-4111-8111-111111111111"
    private func engine(_ network: NetworkTransport) -> DeepSeekEngine { DeepSeekEngine(transport: network,proxyURL: base,deviceID: { "11111111-1111-4111-8111-111111111111" }) }
    private func collect(_ engine: DeepSeekEngine,key: String = "",purpose: AIPurpose = .lookup,context: AIRequestContext = AIRequestContext()) async throws -> String {
        var output = ""
        for try await chunk in engine.stream(messages: [.init(role: "user",content: "private fixture")],key: key,purpose: purpose,context: context) { output += chunk }
        return output
    }
    private func wait(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<600 { if condition() { return };try await Task.sleep(nanoseconds: 2_000_000) };XCTFail("proxy fixture timed out")
    }
    func testOwnKeyBypassesProxyAndNeverReadsDeviceStore() async throws {
        let network = ProxyFixtureNetwork(),engine = DeepSeekEngine(transport: network,proxyURL: base,deviceID: { throw AppFailure("device store must not be read") })
        let ownResult = try await collect(engine,key: "fake-own-key");XCTAssertEqual(ownResult,"苹果很好")
        let request = try XCTUnwrap(network.requests.first)
        XCTAssertEqual(request.url,DeepSeekEngine.endpoint);XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),"Bearer fake-own-key")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Device-ID"))
    }
    func testAllPurposesUseProxyWithoutAuthorizationOrClientModelParameters() async throws {
        let network = ProxyFixtureNetwork(),engine = engine(network)
        let segment = AICaptionSegment(id: UUID().uuidString,seconds: 12.5),token = UUID().uuidString
        for purpose in [AIPurpose.lookup,.chat,.translate,.caption,.document] {
            _ = try await collect(engine,purpose: purpose,context: AIRequestContext(captionSegments: [segment],documentToken: token))
            let request = try XCTUnwrap(network.requests.last),body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String:Any])
            XCTAssertEqual(request.url?.path,"/v1/chat");XCTAssertEqual(request.value(forHTTPHeaderField: "X-Device-ID"),device);XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(body["purpose"] as? String,purpose.rawValue);XCTAssertNil(body["model"]);XCTAssertNil(body["thinking"])
            XCTAssertEqual((body["messages"] as? [[String:String]])?.first?["content"],"private fixture")
            if purpose == .caption { XCTAssertEqual((body["caption_segments"] as? [[String:Any]])?.first?["seconds"] as? Double,12.5) }
            if purpose == .document { XCTAssertEqual(body["document_token"] as? String,token) }
        }
    }
    func testEmptyOrInvalidProxyKeepsMissingKeyAndDoesNotReadDeviceStore() async throws {
        guard KeyStore.isRunningUnitTests else { XCTFail("unit isolation was not installed");return }
        XCTAssertNil(try KeyStore.read());XCTAssertThrowsError(try AIProxyDeviceID.loadOrCreate())
        for value in ["","http://proxy.invalid","https://user:"+"fake"+"@"+"proxy.invalid","https://proxy.invalid?key=fake","bad"] { XCTAssertNil(AIProxyClient.configuredURL(value)) }
        let network = ProxyFixtureNetwork(),engine = DeepSeekEngine(transport: network,proxyURL: nil,deviceID: { throw AppFailure("must not read") })
        do { _ = try await collect(engine);XCTFail("expected missing key") } catch { XCTAssertEqual(error as? DeepSeekFailure,.missingKey) }
        XCTAssertTrue(network.requests.isEmpty)
    }
    func testSplitErrorResponsesRetainAllTypedCodesAndBilingualText() async throws {
        for code in [AIProxyFailure.rateLimited,.captionQuota,.documentQuota,.globalPaused,.badRequest,.upstreamError] {
            let network = ProxyFixtureNetwork { _ in ProxyFixtureNetwork.error(code) }
            do { _ = try await collect(engine(network));XCTFail("expected proxy refusal") }
            catch { XCTAssertEqual(error as? AIProxyFailure,code);XCTAssertEqual(error.localizedDescription,code.localizedDescription);XCTAssertTrue(error.localizedDescription.contains("\n")) }
        }
    }
    func testCaptionBlockResetsAtUTCDateAndOwnKeyStillBypassesIt() async throws {
        let state = ProxyFixtureState(),network = ProxyFixtureNetwork()
        let client = AIProxyClient(baseURL: base,transport: network,deviceID: { "11111111-1111-4111-8111-111111111111" },clock: { state.now })
        client.record(.captionQuota);XCTAssertFalse(client.captionAvailable)
        state.now = state.now.addingTimeInterval(2);XCTAssertTrue(client.captionAvailable)
        let engine = engine(network);engine.proxy?.record(.captionQuota)
        let ownResult = try await collect(engine,key: "fake-own-key",purpose: .caption);XCTAssertEqual(ownResult,"苹果很好")
    }
    func testDocumentSessionCoalescesStartsAndRenewalKeepsDocumentIdentity() async throws {
        let state = ProxyFixtureState()
        let network = ProxyFixtureNetwork { _ in try ProxyFixtureNetwork.json(["document_token":"22222222-2222-4222-8222-222222222222","expires_at":state.now.timeIntervalSince1970+7200]) }
        let sessions = AIDocumentSessions(engine: engine(network),clock: { state.now }),id = UUID()
        async let first = sessions.context(id,key: "")
        async let second = sessions.context(id,key: "")
        _ = try await (first,second);XCTAssertEqual(network.requests.count,1)
        _ = try await sessions.context(id,key: "");XCTAssertEqual(network.requests.count,1)
        state.now = state.now.addingTimeInterval(7201);_ = try await sessions.context(id,key: "");XCTAssertEqual(network.requests.count,2)
        let ids = try network.requests.map { (try JSONSerialization.jsonObject(with: $0.httpBody!) as! [String:String])["document_id"] }
        XCTAssertEqual(ids,[id.uuidString,id.uuidString])
        _ = try await sessions.context(UUID(),key: "fake-own-key");XCTAssertEqual(network.requests.count,2)
    }
    func testDocumentQuotaAndGlobalPauseRejectBeforeParagraphWork() async throws {
        for code in [AIProxyFailure.documentQuota,.globalPaused] {
            let network = ProxyFixtureNetwork(),model = DocumentTranslationModel(cache: nil,request: { _ in XCTFail("paragraph must not start");return "" },admission: { _ in throw code })
            model.install(try DocumentText.content(name: "fixture",pages: ["hello"]))
            model.start();try await wait { !model.preparing }
            XCTAssertFalse(model.running);XCTAssertTrue(model.document!.paragraphs.allSatisfy { !$0.working });XCTAssertEqual(model.notice,code.localizedDescription);XCTAssertTrue(network.requests.isEmpty)
        }
    }
    func testCaptionQuotaSettlesAppleAndStopsLaterFreeRequestsButOwnKeyResumes() async throws {
        let state = ProxyFixtureState(),network = ProxyFixtureNetwork { request in request.url?.host == "proxy.invalid" ? ProxyFixtureNetwork.error(.captionQuota) : MockNetwork.good },engine = engine(network)
        let model = CaptionModel(recognizer: TestCaptionRecognizer(),translate: { texts,_,_ in texts.map { "苹果："+$0 } },meteredRefine: { texts,_,_,_,segments in
            let value = try await FeatureTranslation.collect(engine: engine,messages: [.init(role: "user",content: texts.joined())],key: state.key,purpose: .caption,context: AIRequestContext(captionSegments: segments))
            return [value]
        },refinementAvailable: { !state.key.isEmpty || engine.proxy!.captionAvailable })
        model.engine = .deepSeek;model.start();try await wait { model.listening }
        model.receive(.init(key: "one",text: "one",final: true,audioDuration: 12))
        try await wait { model.lines.first?.translation != nil && model.lines.first?.refinementFinished == true }
        XCTAssertEqual(model.notice,AIProxyFailure.captionQuota.localizedDescription);XCTAssertFalse(model.refinementFailed)
        model.receive(.init(key: "two",text: "two",final: true,audioDuration: 10));try await wait { model.lines.last?.translation != nil }
        XCTAssertEqual(model.lines.last?.engine,.apple);XCTAssertEqual(network.requests.count,1)
        state.key = "fake-own-key";model.receive(.init(key: "three",text: "three",final: true,audioDuration: 5))
        try await wait { model.lines.last?.quality == .deepSeek };XCTAssertEqual(network.requests.count,2);model.end()
    }
    func testCaptionCacheOnlyMetersUncachedSegments() async throws {
        let cache = try TranslationCache(path: testDatabasePath()),segments = [AICaptionSegment(id: UUID().uuidString,seconds: 5),.init(id: UUID().uuidString,seconds: 7)]
        try await cache.put(CaptionPrompt.cacheKey("one",context: [],language: .english,names: []),value: "一")
        let recorder = ProxySegmentRecorder()
        let service = CaptionTranslation(cache: cache,request: { _ in XCTFail("legacy request must not run");return "" },meteredRequest: { _,values in await recorder.add(values);return "二" })
        let result = try await service.refine(["one","two"],contexts: [[],[]],language: .english,segments: segments)
        XCTAssertEqual(result,["一","二"]);let measured = await recorder.values;XCTAssertEqual(measured,[[segments[1]]])
        _ = try await service.refine(["one","two"],contexts: [[],[]],language: .english,segments: segments)
        let count = await recorder.values.count;XCTAssertEqual(count,1)
    }
    func testErrorNoticesReachTextChatAndQueryModels() async throws {
        for code in [AIProxyFailure.globalPaused,.rateLimited] {
            let network = ProxyFixtureNetwork { _ in ProxyFixtureNetwork.error(code) },engine = engine(network)
            let text = TextTranslationModel(engine: engine,cache: nil,users: nil,keyProvider: { "" });text.input = "hello world.";text.translate()
            let chat = ChatModel(engine: engine,keyProvider: { "" });chat.draft = "hello";chat.send()
            let query = QueryModel(dictionary: try LocalTests().dictionary(),deepSeek: engine,keyProvider: { "" });query.text = "hello world.";query.translate()
            try await wait { !text.isLoading && !chat.isLoading && !query.isLoading }
            XCTAssertEqual(text.notice,code.localizedDescription);XCTAssertFalse(text.needsKey);XCTAssertEqual(chat.errorMessage,code.localizedDescription);XCTAssertEqual(query.status,code.localizedDescription)
        }
    }
    func testFundingPolicyAndAcknowledgementSurviveReopenAndOldPreferences() throws {
        XCTAssertTrue(AIFundingPolicy.shouldShow(configured: true,ownKey: "",handled: false))
        for value in [AIFundingPolicy.shouldShow(configured: false,ownKey: "",handled: false),AIFundingPolicy.shouldShow(configured: true,ownKey: "fake",handled: false),AIFundingPolicy.shouldShow(configured: true,ownKey: nil,handled: false),AIFundingPolicy.shouldShow(configured: true,ownKey: "",handled: true),AIFundingPolicy.shouldShow(configured: true,ownKey: "",handled: false,allowed: false)] { XCTAssertFalse(value) }
        let url = URL(fileURLWithPath: try testDatabasePath()).appendingPathExtension("plist"),store = PanelPreferenceFile(url: url)
        try PropertyListEncoder().encode(["selectionEnabled":true,"pinned":true]).write(to: url)
        let preferences = PanelPreferences(store: store);XCTAssertFalse(preferences.values.aiFundingHandled);preferences.acknowledgeFunding()
        let reopened = PanelPreferences(store: store);XCTAssertTrue(reopened.values.aiFundingHandled);XCTAssertTrue(reopened.values.selectionEnabled);XCTAssertTrue(reopened.values.pinned)
    }
    func testSettingsDisplaysFreeQuotaOrPersonalSourceAndHidesFailedQuota() async throws {
        let network = ProxyFixtureNetwork { _ in try ProxyFixtureNetwork.json(["caption_seconds":3540,"document_count":9,"global_paused":false]) }
        let settings = SettingsModel(cache: nil,engine: engine(network))
        settings.aiCredentialLoaded(hasOwnKey: false);try await wait { settings.aiQuota != nil }
        XCTAssertEqual(settings.aiSource,"开发者提供的免费额度");XCTAssertEqual(settings.aiQuota?.document_count,9)
        settings.aiCredentialLoaded(hasOwnKey: true);XCTAssertEqual(settings.aiSource,"您自己的 API Key");XCTAssertNil(settings.aiQuota);XCTAssertEqual(network.requests.count,1)
        let failed = SettingsModel(cache: nil,engine: engine(ProxyFixtureNetwork { _ in ProxyFixtureNetwork.error(.upstreamError) }))
        failed.aiCredentialLoaded(hasOwnKey: false);try await Task.sleep(nanoseconds: 30_000_000);XCTAssertNil(failed.aiQuota);XCTAssertEqual(failed.notice,"")
    }
    func testUIProxySeparatesStartupQuotaFromOneChatPerSubmit() async throws {
        let previous = UITestEnvironment.current
        defer { UITestEnvironment.current = previous }
        for scenario in ["proxy-success","proxy-global-paused"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacTranslatorUITest-"+UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let environment = try UITestEnvironment(root: root,scenario: scenario,testCase: name)
            UITestEnvironment.current = environment
            let network = UITestTransport(environment: environment),engine = engine(network)
            func count(_ path: String) -> Int {
                let data = try? Data(contentsOf: root.appendingPathComponent("transport.json"))
                let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String:Any] }
                return (object?["proxy_requests_by_path"] as? [String:Int])?[path] ?? -1
            }
            func settle(_ condition: () -> Bool) async throws {
                for _ in 0..<2000 { if condition() { return };try await Task.sleep(nanoseconds: 2_000_000) }
                XCTFail("proxy path-count fixture timed out")
            }
            #if !APP_STORE
            let settings = SettingsModel(cache: nil,dictionaryStatus: SystemDictionaryStatus { [] },engine: engine)
            #else
            let settings = SettingsModel(cache: nil,engine: engine)
            #endif
            let controller = SettingsWindowController(model: settings)
            // Match AppDelegate: create the settings window, but never show it.
            try await settle { settings.aiQuota != nil }
            XCTAssertEqual(count("/v1/quota"),1);XCTAssertEqual(count("/v1/chat"),0)
            #if !APP_STORE
            let query = QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(disabled: true),deepSeek: engine,english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),dictionaryStatus: SystemDictionaryStatus { [] },keyProvider: { "" })
            #else
            let query = QueryModel(dictionary: try LocalTests().dictionary(),deepSeek: engine,keyProvider: { "" })
            #endif
            for (index,sentence) in ["Please close the window.","Please open the door."].enumerated() {
                query.acceptUserText(sentence)
                try await Task.sleep(nanoseconds: 30_000_000)
                XCTAssertEqual(count("/v1/chat"),index);XCTAssertEqual(count("/v1/quota"),1)
                query.submit()
                try await settle { count("/v1/chat") == index+1 && !query.isLoading }
                XCTAssertEqual(count("/v1/chat"),index+1);XCTAssertEqual(count("/v1/quota"),1)
                if scenario == "proxy-success" { XCTAssertEqual(query.translation,UITestTransport.output) }
                else { XCTAssertEqual(query.status,AIProxyFailure.globalPaused.localizedDescription) }
            }
            settings.refreshAIStatus()
            try await settle { settings.aiQuota != nil }
            XCTAssertEqual(count("/v1/quota"),2);XCTAssertEqual(count("/v1/chat"),2)
            XCTAssertEqual(count("/v1/document/start"),0)
            query.hide();withExtendedLifetime(controller) {}
        }
    }
}
private actor ProxySegmentRecorder {
    var values: [[AICaptionSegment]] = []
    func add(_ value: [AICaptionSegment]) { values.append(value) }
}
