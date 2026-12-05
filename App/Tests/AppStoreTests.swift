import XCTest
import os

final class BuildCapabilityTests: XCTestCase {
    func testAllKeychainServicesAreIsolatedByDistribution() {
        let services = Set(KeychainService.allCases.map(\.rawValue))
        let github: Set<String> = ["com.cwz.mac-translator.deepseek", "com.cwz.mac-translator.free-ai"]
        #if APP_STORE
        XCTAssertTrue(services.isDisjoint(with: github))
        XCTAssertEqual(services, ["com.cwz.mac-translator.appstore.deepseek", "com.cwz.mac-translator.appstore.free-ai"])
        #else
        XCTAssertEqual(services, github)
        #endif
    }

    func testPersonalKeychainServiceForDistribution() {
        #if APP_STORE
        XCTAssertEqual(KeyStore.service, "com.cwz.mac-translator.appstore.deepseek")
        XCTAssertNotEqual(KeyStore.service, "com.cwz.mac-translator.deepseek")
        #else
        XCTAssertEqual(KeyStore.service, "com.cwz.mac-translator.deepseek")
        #endif
    }

    func testDistributionCapabilitiesAndShortcutLabels() {
        #if APP_STORE
        let store = true
        #else
        let store = false
        #endif
        XCTAssertEqual(BuildCapabilities.selectionService, store)
        XCTAssertEqual(BuildCapabilities.requiresAIConsent, store)
        for capability in [BuildCapabilities.shortcutSelection, BuildCapabilities.automaticSelection,
                           BuildCapabilities.systemDictionary, BuildCapabilities.dictionaryGuide, BuildCapabilities.checksUpdates] {
            XCTAssertEqual(capability, !store)
        }
        XCTAssertEqual(Shortcut.labels.contains("Option+X"), !store)
    }
}

#if APP_STORE
import AppKit

@MainActor final class AppStoreTests: XCTestCase {
    func testClosingDisclosureRestoresRunExplanationWithoutReadingKey() async throws {
        let suite = "DismissConsent." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let original = AIConsent.shared
        var disclosure: NSPanel?
        let consent = AIConsent(defaults: defaults, version: 1) { panel in
            disclosure = panel
            panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            panel.orderFront(nil)
        }
        AIConsent.shared = consent
        defer { AIConsent.shared = original; defaults.removePersistentDomain(forName: suite) }

        let helper = DetailTests(), network = DetailTransport()
        let detail = try helper.detail("run", network: network) {
            XCTFail("未选择同意时读取了 Key")
            return ""
        }
        detail.start()
        defer { detail.cancel() }
        let dismissals: [(NSPanel) -> Void] = [
            { $0.performClose(nil) }, { $0.cancelOperation(nil) }, { $0.orderOut(nil) },
            { _ in consent.dismissForFocusChange() }
        ]
        for dismiss in dismissals {
            consent.revoke()
            detail.explain()
            try await helper.waitFor { consent.presenting }
            let panel = try XCTUnwrap(disclosure)
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(detail.aiLoading)
            dismiss(panel)
            try await helper.waitFor { !detail.aiLoading && detail.aiStatus == AIConsentRequired.message }
            XCTAssertTrue(detail.aiRetry)
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(consent.presenting)
            XCTAssertFalse(consent.protectsQueryPanel)
            XCTAssertFalse(consent.accepted)
            XCTAssertTrue(consent.declined)
            XCTAssertEqual(network.count, 0)
        }
    }

    func testOutsideClickDeclinesAndRespectsPinWhileReviewingRun() async throws {
        let suite = "OutsideConsent." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let original = AIConsent.shared
        let consent = AIConsent(defaults: defaults, version: 1) { _ in }
        AIConsent.shared = consent
        defer { AIConsent.shared = original; defaults.removePersistentDomain(forName: suite) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".plist")
        let preferences = PanelPreferences(store: PanelPreferenceFile(url: url))
        let helper = DetailTests(), network = DetailTransport()
        let model = try helper.query(network)
        let panel = QueryPanelController(model: model, preferences: preferences, kind: .menu)
        panel.window.contentView = nil
        panel.window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        panel.window.orderFront(nil)
        defer { panel.hide(); try? FileManager.default.removeItem(at: url) }
        try await helper.ready(model, "run")
        model.confirm()
        let detail = try XCTUnwrap(model.detail)
        for pinned in [true, false] {
            consent.revoke()
            preferences.setPinned(pinned)
            detail.explain()
            try await helper.waitFor { consent.presenting }
            panel.outsideMouseDown(at: .zero)
            try await helper.waitFor { !detail.aiLoading && detail.aiStatus == AIConsentRequired.message }
            XCTAssertFalse(consent.presenting)
            XCTAssertEqual(panel.window.isVisible, pinned)
            XCTAssertTrue(model.detail === detail)
            XCTAssertTrue(detail.aiRetry)
            XCTAssertEqual(network.count, 0)
        }
    }

    func testRunDetailWaitsForConsentAndKeepsPanelDuringKeychainAuthorization() async throws {
        let suite = "DetailConsent." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let original = AIConsent.shared
        let consent = AIConsent(defaults: defaults, version: 1) { _ in }
        AIConsent.shared = consent
        defer { AIConsent.shared = original; defaults.removePersistentDomain(forName: suite) }

        let transport = MockNetwork(MockNetwork.good)
        let engine = DeepSeekEngine(transport: transport, proxyURL: nil)
        let keyReads = OSAllocatedUnfairLock(initialState: 0)
        let authorize = DispatchSemaphore(value: 0)
        defer { authorize.signal() }
        let model = QueryModel(dictionary: try LocalTests().dictionary(), deepSeek: engine, keyProvider: {
            let attempt = keyReads.withLock { count in count += 1; return count }
            authorize.wait()
            if attempt == 1 { throw AppFailure("钥匙串拒绝访问") }
            return "test-placeholder"
        })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".plist")
        let panel = QueryPanelController(model: model, preferences: PanelPreferences(store: PanelPreferenceFile(url: url)), kind: .menu)
        panel.window.contentView = nil // Exercise window dismissal without mounting unrelated SwiftUI fields.
        panel.window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        panel.window.orderFront(nil)
        defer { panel.hide(); panel.window.contentView = nil; try? FileManager.default.removeItem(at: url) }
        let helper = DetailTests()
        try await helper.ready(model, "run")
        model.confirm()
        let detail = try XCTUnwrap(model.detail)
        XCTAssertEqual(detail.term, "run")
        detail.explain()
        try await helper.waitFor { consent.presenting }
        panel.resignKey(mouseClickPoint: nil)
        XCTAssertTrue(model.detail === detail)
        XCTAssertNotEqual(detail.aiStatus, "正在生成…")
        engine.prewarm()
        XCTAssertEqual(transport.warmupCount, 0)
        XCTAssertEqual(keyReads.withLock { $0 }, 0)
        XCTAssertEqual(transport.requestCount, 0)
        consent.decide(false)
        try await helper.waitFor { detail.aiStatus == AIConsentRequired.message }
        XCTAssertEqual(keyReads.withLock { $0 }, 0)
        XCTAssertEqual(transport.requestCount, 0)

        let review = Task { await consent.review() }
        try await helper.waitFor { consent.presenting }
        consent.decide(true)
        await review.value
        detail.explain()
        try await helper.waitFor { keyReads.withLock { $0 } == 1 }
        panel.resignKey(mouseClickPoint: nil)
        panel.outsideMouseDown(at: .zero)
        XCTAssertTrue(panel.window.isVisible)
        XCTAssertTrue(model.detail === detail)
        XCTAssertEqual(transport.requestCount, 0)
        authorize.signal()
        try await helper.waitFor { detail.aiStatus == "钥匙串拒绝访问" }
        XCTAssertTrue(model.detail === detail)
        XCTAssertEqual(transport.requestCount, 0)
        detail.explain()
        try await helper.waitFor { keyReads.withLock { $0 } == 2 }
        authorize.signal()
        try await helper.waitFor { !detail.aiLoading && !detail.aiText.isEmpty }
        XCTAssertTrue(model.detail === detail)
        XCTAssertEqual(keyReads.withLock { $0 }, 2)
        XCTAssertEqual(transport.requestCount, 1)
        panel.resignKey(mouseClickPoint: nil)
        XCTAssertFalse(panel.window.isVisible)
    }

    func testDeclineGuardsSettingsDocumentAndCaptionCredentials() async throws {
        let suite = "ProxyConsent." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let original = AIConsent.shared
        let consent = AIConsent(defaults: defaults, version: 1) { _ in }
        AIConsent.shared = consent
        defer { AIConsent.shared = original; defaults.removePersistentDomain(forName: suite) }

        let keys = OSAllocatedUnfairLock(initialState: 0)
        let ids = OSAllocatedUnfairLock(initialState: 0)
        let key: @Sendable () throws -> String = { keys.withLock { $0 += 1 }; return "" }
        let transport = ProxyFixtureNetwork { _ in
            try ProxyFixtureNetwork.json(["caption_seconds": 30, "document_count": 1, "global_paused": false])
        }
        let engine = DeepSeekEngine(transport: transport, proxyURL: URL(string: "https://proxy.invalid"), deviceID: {
            ids.withLock { $0 += 1 }
            return UUID().uuidString
        })
        let settings = SettingsModel(cache: nil, engine: engine, keyProvider: key)
        settings.loadAISettings()
        try await DetailTests().waitFor { consent.presenting }
        XCTAssertEqual(keys.withLock { $0 }, 0)
        consent.decide(false)
        try await DetailTests().waitFor { settings.quotaConsentMessage == AIConsentRequired.message }
        let (admit, send) = FeatureTranslation.document(engine: engine, keyProvider: key)
        let document = UUID()
        do { try await admit(document); XCTFail("拒绝后仍准入") } catch is AIConsentRequired {}
        do { _ = try await send([], document); XCTFail("拒绝后仍翻译文档") } catch is AIConsentRequired {}
        let caption = FeatureTranslation.request(engine: engine, purpose: .caption, keyProvider: key)
        do { _ = try await caption([]); XCTFail("拒绝后仍精修") } catch is AIConsentRequired {}
        XCTAssertEqual(keys.withLock { $0 }, 0)
        XCTAssertEqual(ids.withLock { $0 }, 0)
        XCTAssertEqual(transport.requests.count, 0)
        let review = Task { await consent.review() }
        try await DetailTests().waitFor { consent.presenting }
        consent.decide(true)
        await review.value
        settings.loadAISettings()
        try await DetailTests().waitFor { settings.aiQuota != nil }
        XCTAssertEqual(keys.withLock { $0 }, 1)
        XCTAssertEqual(ids.withLock { $0 }, 1)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testServicePreservesSelectedTextAndUsesNormalLengthRouting() {
        XCTAssertNil(SelectionPolicy.selectedText(nil))
        XCTAssertNil(SelectionPolicy.selectedText(" \n\t "))
        let selected = "  What’s new? "
        XCTAssertEqual(SelectionPolicy.selectedText(selected), selected)
        XCTAssertEqual(TextRouter.normalize(selected), "What's new")
        let long = String(repeating: "One more sentence. ", count: 1000)
        XCTAssertEqual(SelectionPolicy.selectedText(long), long)
        XCTAssertEqual(TextRouter.route(long), .translation)
    }

    func testBuiltInterfaceContainsNoOxfordCopy() throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let app = try XCTUnwrap(Bundle(url: products.appendingPathComponent("MacTranslatorAppStore.app")))
        let bytes = try Data(contentsOf: XCTUnwrap(app.executableURL))
        for encoding in [String.Encoding.utf8, .utf16LittleEndian] {
            XCTAssertNil(bytes.range(of: try XCTUnwrap("牛津".data(using: encoding))))
        }
    }

    func testConsentRejectsAndRestoresAccessAcrossVersions() async throws {
        let domain = "ConsentTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let original = AIConsent.shared
        defer { AIConsent.shared = original; defaults.removePersistentDomain(forName: domain) }
        var presentations = 0
        let consent = AIConsent(defaults: defaults, version: 1) { _ in presentations += 1 }
        AIConsent.shared = consent
        let chatTransport = MockNetwork(MockNetwork.good)
        let chat = DeepSeekEngine(transport: chatTransport, proxyURL: URL(string: "https://proxy.invalid"),
                                  deviceID: { "11111111-1111-4111-8111-111111111111" })
        chat.prewarm()
        XCTAssertEqual(chatTransport.warmupCount, 0)
        let transport = ProxyFixtureNetwork { _ in try ProxyFixtureNetwork.json(["caption_seconds": 30, "document_count": 1, "global_paused": false]) }
        let engine = DeepSeekEngine(transport: transport, proxyURL: URL(string: "https://proxy.invalid"), deviceID: { UUID().uuidString })
        let proxy = try XCTUnwrap(engine.proxy)
        let first = Task { try await proxy.quota() }
        try await DetailTests().waitFor { consent.presenting }
        XCTAssertEqual(transport.requests.count, 0)
        consent.decide(false)
        do { _ = try await first.value; XCTFail("拒绝后仍然发送") } catch is AIConsentRequired {}
        do { _ = try await proxy.startDocument(UUID()); XCTFail("文档准入仍然发送") } catch is AIConsentRequired {}
        for key in ["", "test-placeholder"] {
            do {
                for try await _ in chat.stream(messages: [], key: key) {}
                XCTFail("拒绝后仍然发送")
            } catch is AIConsentRequired {}
        }
        let conversation = ChatModel(engine: chat, keyProvider: { "test-placeholder" })
        conversation.draft = "test question"
        conversation.send()
        try await DetailTests().waitFor { conversation.errorMessage == AIConsentRequired.message }
        conversation.draft = "next question"
        XCTAssertEqual(presentations, 1)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(chatTransport.requestCount, 0)
        let review = Task { await consent.review() }
        try await DetailTests().waitFor { consent.presenting }
        consent.decide(true)
        await review.value
        chat.prewarm()
        XCTAssertEqual(chatTransport.warmupCount, 1)
        for key in ["", "test-placeholder"] {
            var reply = ""
            for try await chunk in chat.stream(messages: [], key: key) { reply += chunk }
            XCTAssertFalse(reply.isEmpty)
        }
        XCTAssertEqual(chatTransport.requestCount, 2)
        conversation.continueAfterConsent()
        try await DetailTests().waitFor { conversation.turns.last?.complete == true }
        XCTAssertEqual(conversation.turns.map(\.user), ["test question"])
        XCTAssertEqual(conversation.draft, "next question")
        _ = try await proxy.quota()
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertTrue(AIConsent(defaults: defaults, version: 1).accepted)
        let revised = AIConsent(defaults: defaults, version: 2) { $0.close() }
        AIConsent.shared = revised
        do { _ = try await proxy.quota(); XCTFail("新版本应重新询问") } catch is AIConsentRequired {}
        XCTAssertTrue(revised.declined)
        AIConsent.shared = consent
        consent.revoke()
        let revoked = Task { try await proxy.quota() }
        try await DetailTests().waitFor { consent.presenting }
        consent.decide(false)
        do { _ = try await revoked.value; XCTFail("撤回后仍然发送") } catch is AIConsentRequired {}
        XCTAssertEqual(transport.requests.count, 1)
    }
}
#endif
