import XCTest
import AppKit

#if DEBUG
/// All UI cases run Debug -UITestMode with .regular activation, not production .accessory.
/// No test talks to DeepSeek, uses the user's data directories, or changes TCC settings.
@MainActor final class MacTranslatorUITests: XCTestCase {
    private var app: XCUIApplication!
    private var root: URL!
    private var entryAttempts: [[String: Any]] = []
    private var usedFallback = false
    private var clipboard: [[NSPasteboard.PasteboardType: Data]]?
    private var lastClipboardChange: Int?
    private let sentence = "Please close the window before you leave."
    private let translation = "测试译文第一段，第二段，翻译完成。"
    private var panel: XCUIElement { window("panel.menu") }
    private var main: XCUIElement { window("main.window") }
    private var controls: XCUIElement { window("test.controls") }
    private var field: XCUIElement { panel.textFields["query.input"] }
    override func setUpWithError() throws {
        continueAfterFailure = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacTranslatorUITest-"+UUID().uuidString,isDirectory: true)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true)
        #if APP_STORE
        app = XCUIApplication()
        let unavailable = ["testUpdateNoticeIgnoreAndManualCheckResults", "testMenuFeaturesEscapeFocusAndSelectAll",
                           "testWordDetailPhraseAutomaticAIAndBackStack", "testSystemDictionarySettingsShowsFixedDisabledStates",
                           "testDictionaryRecommendationDismissalSurvivesRelaunch", "testRecommendationOnlyEmptyMenuAndGoKeepsCard",
                           "testOxfordChineseWord"]
        if unavailable.contains(where: name.contains) { throw XCTSkip("本用例依赖 GitHub 版的划词开关、系统词典或更新服务") }
        #else
        app = XCUIApplication(bundleIdentifier: "com.cwz.mac-translator")
        #endif
    }
    override func tearDownWithError() throws {
        // Restore user clipboard before any UI query can fail during teardown.
        restoreClipboard()
        var metadata: [String: Any] = ["test_case": name,"application_identity": "regular","production_identity": "accessory","identity_difference": "菜单栏面板测试使用普通 App 身份，与正式版 accessory 身份不同","used_fallback_entry": usedFallback,"entry_attempts": entryAttempts,"temporary_directory": root.path]
        for file in ["launch.json","entries.json","transport.json","ocr.json","performance.json","compatibility.json"] {
            if let data = try? Data(contentsOf: root.appendingPathComponent(file)),let value = try? JSONSerialization.jsonObject(with: data) { metadata[file] = value }
        }
        let data = try JSONSerialization.data(withJSONObject: metadata,options: [.prettyPrinted,.sortedKeys])
        let attachment = XCTAttachment(data: data,uniformTypeIdentifier: "public.json"); attachment.name = "ui-test-metadata.json"; attachment.lifetime = .keepAlways; add(attachment)
        if let app,app.state == .runningForeground || app.state == .runningBackground {
            let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "final-app-state"; attachment.lifetime = .keepAlways; add(attachment)
            let tree = XCTAttachment(string: app.debugDescription); tree.name = "accessibility-tree"; tree.lifetime = .keepAlways; add(tree)
        }
        app?.terminate()
        // Keep isolated databases/state for diagnosis. The summary records this temporary path.
    }
    private func launch(scenario: String = "success",appearance: String = "light",dictionaryRecommendation: Bool = false,forceMacOS26Paths: Bool = false,fundingNotice: Bool = false) {
        app.launchArguments = ["-UITestMode","-UITestDirectory",root.path,"-UITestCase",name,"-UITestScenario",scenario,"-UITestAppearance",appearance]
        if dictionaryRecommendation { app.launchArguments.append("-UITestDictionaryRecommendation") }
        if forceMacOS26Paths { app.launchArguments.append("-ForceMacOS26Paths") }
        if fundingNotice { app.launchArguments.append("-UITestFundingNotice") }
        app.launchEnvironment["DEEPSEEK_API_KEY"] = "" // Test mode also never reads environment secrets/keychain.
        #if APP_STORE
        if scenario != "proxy-consent" && scenario != "store-settings" { app.launchArguments.append("-UITestConsentAccepted") }
        #endif
        app.launch()
        XCTAssertTrue(controls.waitForExistence(timeout: 10),"测试控制窗口未出现；检查启动日志与临时目录")
        XCTAssertEqual(read("launch.json")["application_identity"] as? String,"regular")
        XCTAssertEqual(read("launch.json")["activation_policy_verified"] as? Bool,true)
    }
    /// NSPanel-based windows (menu panel, result panel) are exposed to XCUITest as Dialog, not Window,
    /// so look windows up by identifier regardless of element type.
    private func window(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func element(_ id: String,in parent: XCUIElement? = nil) -> XCUIElement {
        (parent ?? app).descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func editor(_ id: String,in parent: XCUIElement) -> XCUIElement {
        let identified = element(id,in: parent)
        guard identified.waitForExistence(timeout: 5) else { return identified }
        let text = parent.descendants(matching: .textView).matching(identifier: id).firstMatch
        if text.exists { return text }
        if identified.elementType == .textView || identified.elementType == .textField { return identified }
        let nested = identified.descendants(matching: .textView).firstMatch
        return nested.exists ? nested : identified
    }
    private func read(_ file: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(file)),let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }; return value
    }
    private func wait(_ message: String,timeout: TimeInterval = 10,_ condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in condition() },object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation],timeout: timeout),.completed,message)
    }
    private func shot(_ step: String,_ target: XCUIElement? = nil) {
        let attachment = XCTAttachment(screenshot: (target ?? app).screenshot()); attachment.name = step; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func tryEntry(_ path: String) -> Bool {
        app.activate()
        if path == "statusItem" {
            let item = element("status.menu")
            guard item.waitForExistence(timeout: 2),item.isHittable else { entryAttempts.append(["path": path,"result": "unavailable"]); return false }
            item.click()
        } else { app.typeKey("z",modifierFlags: .option) }
        let opened = field.waitForExistence(timeout: 3) && field.isHittable
        entryAttempts.append(["path": path,"result": opened ? "passed" : "did_not_open"])
        return opened
    }
    private func openPanel() {
        if field.exists && field.isHittable { return }
        if tryEntry("statusItem") || tryEntry("optionZ") { return }
        usedFallback = true
        controls.buttons["test.openMenu"].click()
        entryAttempts.append(["path": "fallback","result": "used"])
        XCTAssertTrue(field.waitForExistence(timeout: 5),"真实入口和后备入口均未能打开面板")
    }
    private func setText(_ value: String,in target: XCUIElement? = nil) {
        let input = target ?? field
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.click(); input.typeKey("a",modifierFlags: .command)
        if value.isEmpty { input.typeKey(XCUIKeyboardKey.delete,modifierFlags: []) }
        else if value.unicodeScalars.contains(where: { $0.value > 127 }) {
            do { try preserveClipboard() } catch { XCTFail("中文输入需要可用剪贴板：\(error)"); return }
            let board = NSPasteboard.general; board.clearContents()
            XCTAssertTrue(board.setString(value,forType: .string)); ownedClipboardChange()
            input.typeKey("v",modifierFlags: .command)
            wait("粘贴后输入内容不匹配") { (input.value as? String)?.unicodeScalars.map(\.value) == value.unicodeScalars.map(\.value) }
        } else { input.typeText(value) }
    }
    private func query(_ value: String,word: String) {
        setText(value)
        XCTAssertTrue(element("query.word."+word,in: panel).waitForExistence(timeout: 5),"词条未显示："+word)
    }
    private func clear() { panel.buttons["query.clear"].click(); XCTAssertTrue(panel.buttons["panel.textTranslation"].waitForExistence(timeout: 5)) }
    private func openMain() { clear(); panel.buttons["panel.action.macwindow"].click(); XCTAssertTrue(main.waitForExistence(timeout: 5)) }
    private func tab(_ id: String) { let item = element("tab."+id,in: main); XCTAssertTrue(item.waitForExistence(timeout: 5)); item.click() }
    func testUpdateNoticeIgnoreAndManualCheckResults() {
        launch(scenario: "updates");openPanel()
        XCTAssertTrue(element("updates.banner",in: panel).waitForExistence(timeout: 5))
        XCTAssertTrue(element("updates.banner",in: panel).shownText.contains("0.3.0"))
        panel.buttons["updates.ignore"].click()
        wait("忽略此版本后自动提示应消失") { !self.element("updates.banner",in: self.panel).exists }
        panel.buttons["panel.action.gearshape"].click()
        let settings = window("settings.window")
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        let check = element("settings.updates.check",in: settings)
        for _ in 0..<16 { if check.isHittable { break };settings.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -200) }
        XCTAssertTrue(check.isHittable)
        for expected in ["发现新版本 0.3.0","已是最新版本（0.2.0）","检查失败，请稍后再试"] {
            check.click()
            wait("手动检查应显示："+expected) { self.element("settings.updates.result",in: settings).shownText == expected }
        }
        shot("update-manual-results",settings)
    }
    private func requestCount() -> Int { read("transport.json")["requests"] as? Int ?? -1 }
    private func proxyRequestCount(_ path: String) -> Int { (read("transport.json")["proxy_requests_by_path"] as? [String:Int])?[path] ?? -1 }
    private func assertInitialProxyQuota() {
        wait("设置视图初始化应查询一次额度") { self.proxyRequestCount("/v1/quota") == 1 }
        XCTAssertEqual(proxyRequestCount("/v1/chat"),0,"输入／回车前不得请求翻译")
    }
    private func assertTwoCellRow(_ first: XCUIElement,_ second: XCUIElement) {
        XCTAssertTrue(first.exists);XCTAssertTrue(second.exists)
        XCTAssertEqual(first.frame.width,second.frame.width,accuracy: 1)
        XCTAssertEqual(first.frame.maxX,second.frame.minX,accuracy: 1)
        XCTAssertEqual(first.frame.minY,second.frame.minY,accuracy: 1)
        XCTAssertEqual(first.frame.height,second.frame.height,accuracy: 1)
        XCTAssertGreaterThanOrEqual(first.frame.height,40)
        XCTAssertGreaterThanOrEqual(first.frame.width,100)
    }
    private func waitForTranslation(in window: XCUIElement? = nil) {
        let output = element("query.translation",in: window ?? panel)
        wait("流式翻译未完成") { output.exists && output.shownText == self.translation && !self.element("query.loading",in: window ?? self.panel).exists }
    }
    private func preserveClipboard() throws {
        guard clipboard == nil else { return }
        let board = NSPasteboard.general
        guard board.changeCount >= 0 else { throw XCTSkip("UI 测试 Runner 无法连接剪贴板服务") }
        clipboard = (board.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type,$0) } })
        }
        lastClipboardChange = board.changeCount
    }
    private func restoreClipboard() {
        guard let clipboard,NSPasteboard.general.changeCount == lastClipboardChange else { return }
        let board = NSPasteboard.general; board.clearContents()
        let items = clipboard.map { values -> NSPasteboardItem in let item = NSPasteboardItem(); for (type,data) in values { item.setData(data,forType: type) }; return item }
        if !items.isEmpty { board.writeObjects(items) }
    }
    private func ownedClipboardChange() { lastClipboardChange = NSPasteboard.general.changeCount }

    func testMenuStatusItemRealPath() throws {
        launch()
        guard tryEntry("statusItem") else { shot("status-item-unavailable",controls); throw XCTSkip("状态项真实路径在本次 XCUITest 普通 App 身份下不可触发；未使用后备入口") }
        shot("status-item-real-open",panel)
        panel.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("Esc 未隐藏面板") { !self.field.exists || !self.field.isHittable }
    }
    func testFundingAcknowledgementIsBilingualAndOnlyShownOnce() {
        launch(scenario: "proxy-success",fundingNotice: true);openPanel()
        XCTAssertTrue(element("ai.funding.chinese",in: panel).shownText.contains("AI 功能目前由开发者自费提供"))
        XCTAssertTrue(element("ai.funding.english",in: panel).shownText.contains("AI features are currently funded by the developer"))
        assertTwoCellRow(element("ai.funding.acknowledge",in: panel),element("ai.funding.settings",in: panel))
        shot("funding-two-cell-row",panel)
        element("ai.funding.acknowledge",in: panel).click()
        wait("知道了后应隐藏资助提示") { !self.element("ai.funding",in: self.panel).exists }
        app.terminate();launch(scenario: "proxy-success",fundingNotice: true);openPanel()
        XCTAssertFalse(element("ai.funding",in: panel).exists)
    }
    func testFundingSettingsActionPersistsAndShowsFreeQuota() {
        launch(scenario: "proxy-success",fundingNotice: true);openPanel();element("ai.funding.settings",in: panel).click()
        let settings = window("settings.window")
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        wait("设置应显示免费来源及余额") { self.element("settings.ai.source",in: settings).shownText == "开发者提供的免费额度" && self.element("settings.ai.quota",in: settings).shownText.contains("59 分钟") }
        app.terminate();launch(scenario: "proxy-success",fundingNotice: true);openPanel();XCTAssertFalse(element("ai.funding",in: panel).exists)
    }
    func testNoPersonalKeyUsesFakeProxyForSentenceTranslation() {
        launch(scenario: "proxy-success");assertInitialProxyQuota();openPanel()
        for (index,sentence) in ["Please close the window.","Please open the door."].enumerated() {
            setText(sentence)
            XCTAssertEqual(proxyRequestCount("/v1/chat"),index,"编辑句子不得发出翻译请求")
            field.typeKey(XCUIKeyboardKey.return,modifierFlags: []);waitForTranslation()
            XCTAssertEqual(proxyRequestCount("/v1/chat"),index+1,"每次回车必须恰好发出一次chat")
            XCTAssertEqual(proxyRequestCount("/v1/quota"),1,"连续查询不得重复拉取额度")
        }
        XCTAssertEqual(read("transport.json")["real_network_requests"] as? Int,0)
        XCTAssertEqual(read("transport.json")["prewarm_requests"] as? Int,0)
    }
    func testGlobalFreeQuotaPauseShowsBilingualNotice() {
        launch(scenario: "proxy-global-paused");assertInitialProxyQuota();openPanel();setText("Please close the window.")
        XCTAssertEqual(proxyRequestCount("/v1/chat"),0)
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        wait("免费全局额度提示未显示") { self.element("query.status",in: self.panel).shownText.contains("今日免费额度已用完") }
        XCTAssertTrue(element("query.status",in: panel).shownText.contains("Today's free allowance"))
        XCTAssertEqual(proxyRequestCount("/v1/chat"),1,"额度拒绝不得自动重发chat")
        XCTAssertEqual(proxyRequestCount("/v1/quota"),1,"翻译失败不得额外拉取额度")
    }
    func testForcedMacOS26PathsStatusItemToggleAndPosition() {
        launch(forceMacOS26Paths: true)
        let compatibility = read("compatibility.json")
        for key in ["expanded_status_interface","modern_audio","translation_strategy"] { XCTAssertEqual(compatibility[key] as? Bool,false,key) }
        app.activate()
        let item = element("status.menu")
        XCTAssertTrue(item.waitForExistence(timeout: 5));XCTAssertTrue(item.isHittable)
        XCTAssertFalse(field.exists && field.isHittable)
        item.click()
        wait("强制 26 路径点击图标应打开面板") { self.field.exists && self.field.isHittable }
        XCTAssertEqual(panel.frame.width,360,accuracy: 1)
        XCTAssertGreaterThanOrEqual(panel.frame.minY,item.frame.maxY)
        XCTAssertLessThanOrEqual(panel.frame.minY-item.frame.maxY,48)
        XCTAssertLessThanOrEqual(abs(panel.frame.midX-item.frame.midX),panel.frame.width/2)
        shot("forced-26-status-item-open",panel)
        item.click()
        wait("强制 26 路径再次点击图标应收起面板") { !self.field.exists || !self.field.isHittable }
        usedFallback = false;entryAttempts.append(["path":"statusItem","result":"passed"])
    }
    func testMenuOptionZRealPath() throws {
        launch()
        guard tryEntry("optionZ") else { shot("option-z-unavailable",controls); throw XCTSkip("Option+Z 真实路径未打开面板；未使用后备入口") }
        shot("option-z-real-open",panel)
        app.typeKey("z",modifierFlags: .option)
        wait("第二次 Option+Z 未隐藏面板") { !self.field.exists || !self.field.isHittable }
    }
    func testMenuFeaturesEscapeFocusAndSelectAll() {
        launch(); openPanel()
        XCTAssertFalse(panel.staticTexts["功能"].exists,"空白面板不再显示单独的功能标题")
        for id in ["panel.selection","panel.pin","panel.screenshot","panel.textTranslation","panel.document","panel.liveCaption","panel.action.macwindow","panel.action.gearshape","panel.action.power"] { XCTAssertTrue(element(id,in: panel).exists,id) }
        element("panel.selection",in: panel).click(); shot("menu-features",panel)
        query("duplicates",word: "duplicate")
        panel.typeKey(XCUIKeyboardKey.escape,modifierFlags: []); wait("Esc 未关闭面板") { !self.field.exists || !self.field.isHittable }
        openPanel()
        // No click/select-all here: successful replacement verifies restored focus and full selection.
        app.typeText("went")
        XCTAssertEqual(field.value as? String,"went")
        XCTAssertTrue(element("query.word.go",in: panel).waitForExistence(timeout: 5))
        shot("reopen-focused-and-selected",panel)
    }
    func testDictionaryInflectionsPhrasesMissAndClear() {
        launch(); openPanel(); query("duplicates",word: "duplicate")
        let definition = element("query.definition.duplicate",in: panel).shownText
        XCTAssertTrue(element("query.relation.duplicate",in: panel).shownText.contains("duplicate")); shot("duplicates-lemma",panel)
        query("went",word: "go"); shot("went-go",panel)
        query("DUPLICATES",word: "duplicate"); XCTAssertEqual(element("query.definition.duplicate",in: panel).shownText,definition)
        query("give up",word: "give up"); shot("give-up-exact",panel)
        query("look forward to",word: "look forward to"); shot("look-forward-to-exact",panel)
        setText("zzzxqvnonexistentword")
        wait("缺词状态未显示") { self.element("query.status",in: self.panel).shownText == "未收录" }
        XCTAssertEqual(panel.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@","query.definition.")).count,0)
        XCTAssertEqual(requestCount(),0); shot("missing-word-no-definition",panel)
        clear(); shot("clear-restores-features",panel)
    }
    func testCandidatesKeyboardConfirmation() {
        launch(); openPanel(); setText("a")
        let candidates = panel.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@","query.candidate."))
        wait("候选未显示") { candidates.count > 0 }
        XCTAssertLessThanOrEqual(candidates.count,5)
        let chosen = element("query.candidate.0",in: panel).shownText
        field.typeKey(XCUIKeyboardKey.downArrow,modifierFlags: []); field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        wait("回车未选择候选") { self.field.value as? String == chosen }
        XCTAssertTrue(element("query.detail",in: panel).waitForExistence(timeout: 5))
        XCTAssertEqual(candidates.count,0)
        XCTAssertTrue(element("query.word."+chosen,in: panel).waitForExistence(timeout: 5)); shot("candidate-keyboard-selected",panel)
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("Esc 未恢复原输入和候选") { self.field.value as? String == "a" && candidates.count > 0 && !self.element("query.detail",in: self.panel).exists }
        shot("candidate-detail-restored",panel)
    }
    func testWordDetailPhraseAutomaticAIAndBackStack() {
        launch(); openPanel(); query("commit",word: "commit")
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        XCTAssertTrue(element("query.detail",in: panel).waitForExistence(timeout: 5))
        XCTAssertTrue(element("query.detail.oxford",in: panel).waitForExistence(timeout: 5))
        XCTAssertTrue(element("query.detail.forms",in: panel).exists)
        let english = element("query.detail.english",in: panel),synonyms = element("query.detail.synonyms",in: panel)
        XCTAssertTrue(english.waitForExistence(timeout: 5)); XCTAssertTrue(synonyms.waitForExistence(timeout: 5))
        XCTAssertLessThan(english.frame.minY,synonyms.frame.minY)
        let groups = panel.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@","query.detail.synonyms.group."))
        XCTAssertGreaterThan(groups.count,0); XCTAssertLessThanOrEqual(groups.count,3)
        for index in 0..<groups.count {
            let words = groups.element(boundBy: index).buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@","query.detail.synonym."))
            XCTAssertGreaterThan(words.count,0); XCTAssertLessThanOrEqual(words.count,5)
        }
        XCTAssertEqual(requestCount(),0,"单词讲解必须手动触发")
        let phrase = element("query.detail.phrase.0",in: panel)
        XCTAssertTrue(phrase.waitForExistence(timeout: 5))
        for _ in 0..<12 { if phrase.isHittable { break }; panel.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -250) }
        XCTAssertTrue(phrase.isHittable,"常用短语应可滚动到可点击位置")
        XCTAssertGreaterThan(phrase.frame.height,20); XCTAssertLessThanOrEqual(phrase.frame.height,32,"常用短语必须为紧凑单行")
        XCTAssertTrue(phrase.shownText.contains("commit to")); XCTAssertTrue(phrase.shownText.replacingOccurrences(of: "...",with: "…").contains("把…送交")); XCTAssertFalse(phrase.shownText.contains("托付"))
        phrase.click()
        wait("短语 AI 补充未显示") { self.element("query.detail.ai.text",in: self.panel).shownText.contains("用于描述实施犯罪") }
        XCTAssertEqual(requestCount(),1); shot("phrase-detail-auto-ai",panel)
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("未返回单词详情") { self.field.value as? String == "commit" && self.element("query.detail",in: self.panel).exists }
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("未返回原查询") { self.field.value as? String == "commit" && !self.element("query.detail",in: self.panel).exists }
        XCTAssertTrue(element("query.candidate.0",in: panel).exists); shot("detail-stack-returned",panel)
    }
    func testDetailEscapeBackThenEscapeHidesPanel() {
        launch(); openPanel(); query("commit",word: "commit")
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        XCTAssertTrue(element("query.detail",in: panel).waitForExistence(timeout: 5))
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("详情 Esc 应返回") { self.field.exists && !self.element("query.detail",in: self.panel).exists }
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("普通查询 Esc 应隐藏") { !self.field.exists || !self.field.isHittable }
    }
    func testSystemDictionarySettingsShowsFixedDisabledStates() {
        launch(scenario: "dictionary-disabled"); openPanel(); setText("")
        element("panel.action.gearshape",in: panel).click()
        let initialSettings = window("settings.window")
        let guideEnable = element("settings.dictionaryGuide",in: initialSettings)
        XCTAssertTrue(guideEnable.waitForExistence(timeout: 5))
        for _ in 0..<12 { if guideEnable.isHittable { break };initialSettings.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -200) }
        guideEnable.click()
        let guide = window("dictionary.guide.window")
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        for kind in ["bilingual","english","thesaurus"] {
            let row = element("dictionary.guide."+kind,in: guide)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            let status = element("dictionary.guide."+kind+".status",in: row)
            wait("引导状态应完成刷新") { status.exists && status.shownText == "未启用" }
            XCTAssertEqual(status.shownText,"未启用")
        }
        element("dictionary.guide.dismiss",in: guide).click()
        wait("引导应关闭") { !guide.exists || !guide.isHittable }
        openPanel(); setText(""); element("panel.action.gearshape",in: panel).click()
        let settings = window("settings.window")
        XCTAssertTrue(element("settings.dictionaries",in: settings).waitForExistence(timeout: 5))
        for kind in ["bilingual","english","thesaurus"] {
            let row = element("settings.dictionary."+kind,in: settings)
            XCTAssertTrue(row.exists); XCTAssertTrue(row.shownText.contains("未启用"))
        }
        let enable = element("settings.dictionaryGuide",in: settings),open = settings.buttons["打开词典 App"]
        assertTwoCellRow(enable,open)
        XCTAssertEqual(enable.frame.width,settings.buttons["清空翻译缓存"].frame.width,accuracy: 1)
        shot("system-dictionaries-disabled",settings)
    }
    func testOpenWordNetFallbackShowsEnglishAndSynonymsWithSources() {
        launch(scenario: "dictionary-disabled"); openPanel(); setText("commit")
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        let english = element("query.detail.english",in: panel)
        XCTAssertTrue(english.waitForExistence(timeout: 5))
        let expand = english.buttons.firstMatch
        for _ in 0..<12 { if expand.isHittable { break }; panel.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -200) }
        XCTAssertTrue(expand.isHittable); expand.click()
        let englishSource = element("query.detail.english.source",in: panel)
        for _ in 0..<12 { if englishSource.isHittable { break }; panel.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -200) }
        XCTAssertTrue(englishSource.exists); XCTAssertTrue(englishSource.shownText.contains("Open English WordNet"))
        let source = element("query.detail.synonyms.source",in: panel)
        for _ in 0..<12 { if source.isHittable { break }; panel.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -200) }
        XCTAssertTrue(source.waitForExistence(timeout: 5)); XCTAssertTrue(source.shownText.contains("Open English WordNet"))
        shot("open-wordnet-fallback",panel)
    }
    func testOpenCcedictFallbackAndCollectedEnglishLink() {
        launch(scenario: "dictionary-disabled"); openPanel(); setText("方便")
        let source = element("query.cedict.source",in: panel)
        XCTAssertTrue(source.waitForExistence(timeout: 5)); XCTAssertTrue(source.shownText.contains("CC-CEDICT"))
        XCTAssertEqual(element("query.cedict.pinyin.0",in: panel).shownText,"fāngbiàn")
        let definition = element("query.cedict.definition.0.0",in: panel)
        let link = element("query.cedict.definition.0.0.subitem.0",in: definition)
        XCTAssertEqual(link.elementType,.button)
        XCTAssertTrue(link.exists); link.click()
        let detail = element("query.detail",in: panel)
        let headword = element("query.word.convenient",in: detail)
        XCTAssertTrue(headword.waitForExistence(timeout: 5))
        XCTAssertTrue(detail.exists);XCTAssertEqual(headword.shownText,"convenient")
        element("query.detail.back",in: panel).click()
        XCTAssertTrue(source.waitForExistence(timeout: 5)); shot("open-cedict-fallback",panel)
    }
    func testDictionaryRecommendationDismissalSurvivesRelaunch() {
        launch(scenario: "dictionary-recommendation",dictionaryRecommendation: true); openPanel()
        let card = element("dictionary.recommendation",in: panel)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        element("dictionary.recommendation.dismiss",in: card).click()
        wait("推荐卡应在处理后消失") { !card.exists }
        XCTAssertFalse(card.exists)
        app.terminate(); launch(scenario: "dictionary-recommendation",dictionaryRecommendation: true); openPanel()
        XCTAssertFalse(element("dictionary.recommendation",in: panel).exists)
        shot("dictionary-recommendation-handled",panel)
    }
    func testRecommendationOnlyEmptyMenuAndGoKeepsCard() {
        launch(scenario: "dictionary-recommendation",dictionaryRecommendation: true);openPanel()
        let card = element("dictionary.recommendation",in: panel)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        element("dictionary.recommendation.enable",in: card).click()
        let guide = window("dictionary.guide.window")
        XCTAssertTrue(guide.waitForExistence(timeout: 5));element("dictionary.guide.dismiss",in: guide).click()
        openPanel();XCTAssertTrue(card.waitForExistence(timeout: 5))
        setText("commit");XCTAssertFalse(card.exists)
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: []);XCTAssertTrue(element("query.detail.back",in: panel).waitForExistence(timeout: 5));XCTAssertFalse(card.exists)
    }
    func testEnglishCopyCellAndFeedback() throws {
        launch();openPanel();query("commit",word: "commit");try preserveClipboard()
        let copy = element("query.copy",in: panel)
        XCTAssertTrue(copy.waitForExistence(timeout: 5));copy.click();ownedClipboardChange()
        wait("复制反馈未出现") { copy.shownText.contains("已复制") }
        XCTAssertTrue(NSPasteboard.general.string(forType: .string)?.hasPrefix("commit [") == true)
        wait("复制反馈应恢复") { copy.shownText == "复制" };shot("entry-copy",panel)
    }
    func testUncollectedSingleWordEnterExplainsWithFakeTransport() {
        launch(scenario: "dictionary-disabled");openPanel();setText("McGroin")
        XCTAssertTrue(element("query.miss.explain",in: panel).waitForExistence(timeout: 5))
        XCTAssertEqual(element("query.status",in: panel).shownText,"未收录")
        XCTAssertEqual(requestCount(),0)
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: []);waitForTranslation()
        XCTAssertEqual(requestCount(),1);shot("missing-single-ai",panel)
    }
    func testOxfordChineseWord() throws {
        launch(); openPanel(); setText("苹果")
        XCTAssertTrue(element("query.zh.candidate.0",in: panel).waitForExistence(timeout: 5))
        XCTAssertFalse(element("query.oxford",in: panel).exists);XCTAssertEqual(requestCount(),0)
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        let oxford = element("query.detail.oxford",in: panel)
        guard oxford.waitForExistence(timeout: 5) else { shot("oxford-unavailable",panel);throw XCTSkip("系统未启用或未提供牛津英汉汉英词典") }
        let text = oxford.descendants(matching: .staticText).allElementsBoundByIndex.map(\.shownText).joined(separator: " ")
        XCTAssertTrue(text.contains("苹果"));XCTAssertTrue(text.contains("apple"));shot("oxford-apple-detail",panel)
    }
    func testChineseCorrespondencesOpenEnglishDetailAndReturn() {
        launch(); openPanel(); setText("省略")
        let first = element("query.zh.candidate.0",in: panel)
        XCTAssertTrue(first.waitForExistence(timeout: 5)); XCTAssertTrue(first.shownText.contains("omit"))
        XCTAssertEqual(requestCount(),0); shot("chinese-correspondences",panel)
        first.click()
        XCTAssertTrue(element("query.word.omit",in: panel).waitForExistence(timeout: 5))
        XCTAssertTrue(element("query.detail.back",in: panel).exists)
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("返回后应恢复中文对应词") { self.field.value as? String == "省略" && self.element("query.zh.candidate.0",in: self.panel).exists }
    }
    func testChineseEnterShowsAutomaticWordChoiceAIAndKeepsLeafIdentifiers() {
        launch(); openPanel(); setText("省略")
        XCTAssertTrue(element("query.zh.candidate.0",in: panel).waitForExistence(timeout: 5))
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        XCTAssertTrue(element("query.detail.zh",in: panel).waitForExistence(timeout: 5))
        wait("中文选词辨析未出现") { self.element("query.detail.ai.text",in: self.panel).shownText.contains("omit") }
        XCTAssertEqual(requestCount(),1)
        let first = element("query.detail.zh.candidate.0",in: panel)
        XCTAssertTrue(first.waitForExistence(timeout: 5)); XCTAssertTrue(first.shownText.contains("omit"))
        XCTAssertTrue(element("query.detail.back",in: panel).exists); shot("chinese-detail-word-choice",panel)
        for _ in 0..<12 { if first.isHittable { break }; panel.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -200) }
        XCTAssertTrue(first.isHittable); first.click()
        XCTAssertTrue(element("query.word.omit",in: panel).waitForExistence(timeout: 5))
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        XCTAssertTrue(element("query.detail.zh",in: panel).waitForExistence(timeout: 5))
        field.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
        wait("应返回原中文查询") { self.field.value as? String == "省略" && !self.element("query.detail",in: self.panel).exists }
    }
    func testEditingShortcutsAndClipboardRestoration() throws {
        try preserveClipboard(); launch(); openPanel()
        let board = NSPasteboard.general
        board.clearContents(); XCTAssertTrue(board.setString("Clipboard fixture",forType: .string)); ownedClipboardChange()
        field.click(); field.typeKey("v",modifierFlags: .command); XCTAssertEqual(field.value as? String,"Clipboard fixture")
        field.typeKey("a",modifierFlags: .command); field.typeKey("c",modifierFlags: .command); ownedClipboardChange()
        XCTAssertEqual(board.string(forType: .string),"Clipboard fixture")
        field.typeKey("x",modifierFlags: .command); ownedClipboardChange(); XCTAssertEqual(field.value as? String,"")
        field.typeKey("z",modifierFlags: .command)
        wait("撤销未恢复输入") { self.field.value as? String == "Clipboard fixture" }; shot("edit-shortcuts-undo",panel)
    }
    func testSentenceStreamingAndCache() {
        launch(scenario: "streaming"); openPanel(); setText(sentence)
        XCTAssertEqual(requestCount(),0); XCTAssertFalse(element("query.translation",in: panel).exists); shot("typed-without-request",panel)
        field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        XCTAssertTrue(element("query.translation",in: panel).waitForExistence(timeout: 5))
        XCTAssertTrue(element("query.loading",in: panel).exists,"首段出现时应仍在流式接收")
        XCTAssertNotEqual(element("query.translation",in: panel).shownText,translation,"必须实际观察到部分译文")
        shot("streaming-first-content",panel); waitForTranslation(); XCTAssertEqual(requestCount(),1); shot("translation-complete",panel)
        clear(); setText(sentence); field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        wait("缓存提示未显示") { self.element("query.status",in: self.panel).shownText == "来自缓存" }
        XCTAssertEqual(element("query.translation",in: panel).shownText,translation); XCTAssertEqual(requestCount(),1); shot("cache-no-new-request",panel)
    }
    func testTranslationFailureAndRetry() {
        launch(scenario: "retry"); openPanel(); setText(sentence); field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        XCTAssertTrue(element("query.retry",in: panel).waitForExistence(timeout: 5)); XCTAssertFalse(element("query.status",in: panel).shownText.isEmpty)
        XCTAssertEqual(requestCount(),1); shot("translation-failure",panel)
        element("query.retry",in: panel).click(); waitForTranslation(); XCTAssertEqual(requestCount(),2); shot("retry-success",panel)
    }
    func testTranslationFirstContentTimeout() {
        launch(scenario: "timeout"); openPanel(); setText(sentence); field.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
        XCTAssertTrue(element("query.retry",in: panel).waitForExistence(timeout: 5)); XCTAssertFalse(element("query.loading",in: panel).exists)
        XCTAssertTrue(element("query.status",in: panel).shownText.contains("未收到译文")); shot("first-content-timeout",panel)
    }
    func testPinnedOutsideClickAndPersistenceAcrossRelaunch() {
        launch(); openPanel(); element("panel.pin",in: panel).click()
        controls.buttons["test.outside"].click(); XCTAssertTrue(field.exists && field.isHittable); shot("pinned-survives-outside",panel)
        app.terminate(); launch(); openPanel()
        controls.buttons["test.outside"].click(); XCTAssertTrue(field.exists && field.isHittable); shot("pinned-restored-after-relaunch",panel)
        element("panel.pin",in: panel).click(); controls.buttons["test.outside"].click()
        wait("取消置顶后外部点击未隐藏") { !self.field.exists || !self.field.isHittable }
    }
    func testTextTranslationPageAndCopy() throws {
        try preserveClipboard(); launch(); openPanel(); panel.buttons["panel.textTranslation"].click()
        let input = editor("translation.input",in: main); XCTAssertTrue(input.waitForExistence(timeout: 5)); setText(sentence,in: input)
        input.typeKey(XCUIKeyboardKey.return,modifierFlags: .command)
        wait("翻译页未完成") { self.element("translation.output",in: self.main).shownText == self.translation && !self.element("translation.stop",in: self.main).exists }
        element("translation.copy",in: main).click(); ownedClipboardChange(); XCTAssertEqual(NSPasteboard.general.string(forType: .string),translation)
        shot("text-translation-and-copy",main)
    }
    func testHistoryDebounceSearchDeleteClearAndDisable() {
        launch(); openPanel(); query("apple",word: "apple"); Thread.sleep(forTimeInterval: 1.8)
        openMain(); XCTAssertTrue(element("history.list",in: main).waitForExistence(timeout: 5))
        let sources = main.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@","history.source."))
        wait("停留后未记历史") { sources.count == 1 }; XCTAssertTrue(sources.firstMatch.shownText.contains("apple")); shot("history-after-dwell",main)
        setText("missingfixture",in: element("library.search",in: main)); wait("历史搜索未筛选") { sources.count == 0 }
        setText("apple",in: element("library.search",in: main)); wait("历史搜索未恢复结果") { sources.count == 1 }; shot("history-search",main)
        main.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@","history.delete.")).firstMatch.click()
        wait("删除历史失败") { sources.count == 0 }
        main.buttons["main.close"].click(); openPanel(); query("world",word: "world"); Thread.sleep(forTimeInterval: 1.8); openMain()
        setText("",in: element("library.search",in: main)); wait("第二条历史未出现") { sources.count == 1 }
        element("history.clear",in: main).click(); wait("清空历史失败") { sources.count == 0 }; shot("history-cleared",main)
        main.buttons["main.close"].click(); openPanel(); panel.buttons["panel.action.gearshape"].click()
        let settings = window("settings.window"); XCTAssertTrue(element("settings.history",in: settings).waitForExistence(timeout: 5))
        let historySwitch = element("settings.history",in: settings); historySwitch.click()
        wait("记录历史开关未关闭") { "\(historySwitch.value ?? "")" == "0" }; shot("history-switch-off",settings)
        settings.buttons["settings.close"].click()
        openPanel(); query("translate",word: "translate"); Thread.sleep(forTimeInterval: 1.8); openMain()
        wait("关闭历史后仍有记录") { sources.count == 0 }; shot("history-disabled",main)
    }
    func testWordbookFavoriteUnfavoriteListAndCSVExport() throws {
        launch(); openPanel(); query("apple",word: "apple"); element("query.favorite.apple",in: panel).click()
        openMain(); tab("wordbook")
        XCTAssertTrue(element("wordbook.source.apple",in: main).waitForExistence(timeout: 5)); shot("wordbook-favorite",main)
        element("wordbook.export",in: main).click()
        let csv = root.appendingPathComponent("wordbook.csv")
        wait("CSV 未导出到测试临时目录") { FileManager.default.fileExists(atPath: csv.path) }
        let value = try String(contentsOf: csv,encoding: .utf8); XCTAssertTrue(value.contains("apple")); XCTAssertGreaterThan(value.components(separatedBy: "\n").count,1)
        element("wordbook.delete.apple",in: main).click(); wait("取消收藏失败") { !self.element("wordbook.source.apple",in: self.main).exists }; shot("wordbook-unfavorited",main)
    }
    func testChatEntryMultipleTurnsAndStop() {
        launch(); openPanel(); query("apple",word: "apple"); element("query.ask.apple",in: panel).click()
        let input = element("chat.input",in: main); XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue((input.value as? String ?? "").contains("apple")); element("chat.send",in: main).click()
        wait("第一轮对话未完成") { (self.read("transport.json")["completed"] as? Int) == 1 && self.element("chat.send",in: self.main).exists }
        setText("再给一个例句",in: input); element("chat.send",in: main).click()
        wait("第二轮对话未完成") { (self.read("transport.json")["completed"] as? Int) == 2 && self.element("chat.send",in: self.main).exists }
        let turns = main.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@","chat.assistant."))
        XCTAssertEqual(turns.count,2); shot("chat-two-turns",main)
        setText("请缓慢回答",in: input); element("chat.send",in: main).click()
        wait("第三轮未开始") { self.requestCount() == 3 && turns.count == 3 && turns.element(boundBy: 2).shownText != "…" }; element("chat.stop",in: main).click()
        XCTAssertTrue(element("chat.send",in: main).waitForExistence(timeout: 5)); shot("chat-stopped",main)
        wait("停止未取消假传输") { (self.read("transport.json")["cancelled"] as? Int ?? 0) > 0 }
    }
    func testSettingsCopyAndExportPerformance() throws {
        try preserveClipboard(); launch(); openPanel(); panel.buttons["panel.action.gearshape"].click()
        let settings = window("settings.window"); XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(element("settings.key",in: settings).value as? String,"")
        let copy = element("settings.copyPerformance",in: settings)
        for _ in 0..<8 { if copy.isHittable { break }; settings.scrollViews.firstMatch.scroll(byDeltaX: 0,deltaY: -200) }
        XCTAssertTrue(copy.isHittable); copy.click(); ownedClipboardChange()
        let copied = try XCTUnwrap(NSPasteboard.general.string(forType: .string)?.data(using: .utf8))
        let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: copied) as? [String: Any]); XCTAssertEqual(value["schema_version"] as? Int,1)
        controls.buttons["test.exportPerformance"].click()
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("performance.json").path)); shot("settings-performance",settings)
    }
    func testScreenshotRealVisionSourceOnceEditAndRetranslate() {
        launch(); openPanel(); panel.buttons["panel.screenshot"].click()
        let result = window("panel.result")
        // Generous timeout: the first Vision request after a new code signature loads and compiles its models (seen at ~40 s).
        XCTAssertTrue(element("query.ocrSource",in: result).waitForExistence(timeout: 60),"真实 Vision 没有输出可编辑原文；检查 ocr.json 和截图")
        let source = editor("query.ocrSource",in: result)
        XCTAssertEqual(read("ocr.json")["used_real_vision"] as? Bool,true)
        XCTAssertEqual(source.value as? String,sentence)
        XCTAssertEqual(result.textFields["query.input"].value as? String,"")
        XCTAssertTrue(source.elementType == .textView,"识别原文应为可编辑文本视图")
        waitForTranslation(in: result); shot("ocr-source-once",result)
        let edited = "Please open the window before you leave."
        setText(edited,in: source); XCTAssertEqual(result.textFields["query.input"].value as? String,"")
        element("query.retranslateOCR",in: result).click(); waitForTranslation(in: result)
        XCTAssertEqual(source.value as? String,edited); XCTAssertEqual(requestCount(),2); shot("ocr-edited-retranslated",result)
    }
    func testEmptyPanelWordbookCellOpensWordbook() {
        launch(); openPanel()
        let cell = element("panel.wordbook",in: panel)
        XCTAssertTrue(cell.exists); cell.click()
        XCTAssertTrue(element("wordbook.export",in: main).waitForExistence(timeout: 5))
        XCTAssertTrue(element("tab.wordbook",in: main).exists)
        shot("panel-wordbook-cell",main)
    }
    func testRecentFirstRowReopensQueriedWord() {
        launch(); openPanel(); query("apple",word: "apple")
        Thread.sleep(forTimeInterval: 1.8)
        clear()
        let recent = element("panel.recent.0",in: panel)
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        XCTAssertTrue(recent.shownText.contains("apple"))
        shot("panel-recent-first-row",panel)
        recent.click()
        XCTAssertEqual(field.value as? String,"apple")
        XCTAssertTrue(element("query.word.apple",in: panel).waitForExistence(timeout: 5))
        shot("panel-recent-reopened-word",panel)
    }
    func testDocumentTranslationAndMarkdownExport() throws {
        launch(); openPanel(); element("panel.document",in: panel).click()
        XCTAssertTrue(element("tab.document",in: main).waitForExistence(timeout: 5))
        element("document.choose",in: main).click()
        XCTAssertTrue(element("document.statistics",in: main).waitForExistence(timeout: 10))
        XCTAssertEqual(requestCount(),0)
        shot("document-statistics",main)
        element("document.start",in: main).click()
        wait("文档翻译没有完成") { self.element("document.notice",in: self.main).shownText == "翻译完成" }
        XCTAssertTrue(element("document.translation.1",in: main).shownText.contains("测试文档译文"))
        shot("document-bilingual",main)
        element("document.export",in: main).click()
        let url = root.appendingPathComponent("document-bilingual.md")
        wait("Markdown 没有导出") { FileManager.default.fileExists(atPath: url.path) }
        let text = try String(contentsOf: url,encoding: .utf8)
        XCTAssertTrue(text.contains("> This is a short document.")); XCTAssertTrue(text.contains("测试文档译文")); XCTAssertTrue(text.contains("`code`"))
    }
    func testCaptionScriptSwitchPauseAndSave() throws {
        launch(); openPanel(); element("panel.liveCaption",in: panel).click()
        let caption = window("caption.window")
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        wait("测试字幕未出现") { self.element("caption.translation",in: caption).shownText.contains("测试字幕译文") }
        shot("caption-scripted",caption)
        element("caption.source.1",in: caption).click(); element("caption.engine.1",in: caption).click()
        element("caption.language.1",in: caption).click()
        wait("中文脚本未显示") { self.element("caption.original",in: caption).shownText.contains("这是一条测试字幕") }
        element("caption.pause",in: caption).click()
        XCTAssertEqual(element("caption.status",in: caption).shownText,"已暂停")
        element("caption.pause",in: caption).click()
        wait("恢复收听失败") { self.element("caption.status",in: caption).shownText.contains("收听中") }
        element("caption.end",in: caption).click()
        // Scope to the caption window: on a MacBook with a Touch Bar the alert buttons appear there too.
        let save = caption.buttons["保存记录"].firstMatch; XCTAssertTrue(save.waitForExistence(timeout: 5)); save.click()
        let url = root.appendingPathComponent("captions.md")
        wait("字幕记录没有导出") { FileManager.default.fileExists(atPath: url.path) }
        let text = try String(contentsOf: url,encoding: .utf8)
        XCTAssertTrue(text.contains("日期时间：")); XCTAssertTrue(text.contains("麦克风")); XCTAssertTrue(text.contains("测试字幕译文"))
        XCTAssertEqual(requestCount(),0)
    }
    func testTemporaryCaptionThenRefinementExportsOnlyFinalTranslation() throws {
        launch(scenario: "caption-upgrade"); openPanel(); element("panel.liveCaption",in: panel).click()
        let caption = window("caption.window")
        XCTAssertTrue(element("caption.temporary",in: caption).waitForExistence(timeout: 5))
        XCTAssertTrue(element("caption.temporary",in: caption).shownText.hasSuffix("…"))
        XCTAssertFalse(element("caption.translation",in: caption).exists,"未定稿阶段不应出现正式译文")
        shot("caption-temporary",caption)
        wait("精修译文未出现") { self.element("caption.translation",in: caption).shownText.contains("DeepSeek 精修") }
        XCTAssertFalse(element("caption.temporary",in: caption).exists); shot("caption-refined",caption)
        element("caption.end",in: caption).click()
        let save = caption.buttons["保存记录"].firstMatch; XCTAssertTrue(save.waitForExistence(timeout: 5)); save.click()
        let url = root.appendingPathComponent("captions.md")
        wait("字幕未导出") { FileManager.default.fileExists(atPath: url.path) }
        let text = try String(contentsOf: url,encoding: .utf8)
        XCTAssertTrue(text.contains("DeepSeek 精修")); XCTAssertFalse(text.contains("（苹果）"))
    }
    func testCaptionRefinementStateChangesFromWaitingToSettled() {
        launch(scenario: "caption-upgrade"); openPanel(); element("panel.liveCaption",in: panel).click()
        let caption = window("caption.window"),translation = element("caption.translation",in: caption)
        wait("苹果初译等待精修状态未出现") { translation.exists && translation.value as? String == "等待精修" && translation.shownText.contains("（苹果）") }
        shot("caption-waiting-refinement",caption)
        wait("精修定稿状态未出现") { translation.value as? String == "已定" && translation.shownText.contains("DeepSeek 精修") }
        shot("caption-settled-refinement",caption)
    }
    func testTemporaryMissingAppleShowsDownloadWhileRefinementContinues() {
        launch(scenario: "caption-missing-apple"); openPanel(); element("panel.liveCaption",in: panel).click()
        let caption = window("caption.window"), notice = element("caption.temporaryNotice",in: caption)
        XCTAssertTrue(notice.waitForExistence(timeout: 5)); XCTAssertEqual(notice.shownText,"临时译文需要苹果翻译语言包")
        XCTAssertTrue(element("caption.downloadTranslation",in: caption).exists)
        wait("苹果缺包时精修没有继续") { self.element("caption.translation",in: caption).shownText.contains("DeepSeek 精修") }
        shot("caption-download-with-refinement",caption)
    }
    func testLightAppearanceSnapshots() { appearanceSnapshots("light") }
    func testDarkAppearanceSnapshots() { appearanceSnapshots("dark") }
    #if APP_STORE
    func testAppStoreEmptyPanel() {
        launch(dictionaryRecommendation: true)
        openPanel()
        XCTAssertTrue(element("panel.pin", in: panel).exists)
        XCTAssertFalse(element("panel.selection", in: panel).exists)
        XCTAssertFalse(element("dictionary.recommendation", in: panel).exists)
    }

    func testAppStorePrivacySettings() {
        launch(scenario: "store-settings")
        openPanel()
        element("panel.action.gearshape", in: panel).click()
        let settings = window("settings.window")
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(element("settings.privacy", in: settings).exists)
        XCTAssertFalse(element("settings.dictionaries", in: settings).exists)
        XCTAssertFalse(element("settings.updates.check", in: settings).exists)
        XCTAssertFalse(settings.staticTexts["系统词典"].exists)
        XCTAssertFalse(settings.staticTexts["更新"].exists)
    }

    func testAppStoreConsentDeclineThenAgree() {
        launch(scenario: "proxy-consent")
        openPanel()
        XCTAssertFalse(element("consent.agree").exists)
        setText(sentence)
        field.typeKey(.return, modifierFlags: [])
        let decline = element("consent.decline")
        XCTAssertTrue(decline.waitForExistence(timeout: 5))
        XCTAssertEqual(requestCount(), 0)
        decline.click()
        let review = element("consent.review", in: panel)
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(element("query.status", in: panel).shownText.contains("使用 AI 前需要先同意数据说明"))
        XCTAssertEqual(requestCount(), 0)
        review.click()
        element("consent.agree").click()
        waitForTranslation()
        XCTAssertEqual(proxyRequestCount("/v1/chat"), 1)
    }

    func testCopyPrivacyPolicyKeepsDisclosureOpenAndEscapeEndsRequest() throws {
        launch(scenario: "proxy-consent")
        openPanel()
        setText(sentence)
        field.typeKey(.return, modifierFlags: [])
        let copy = element("consent.copyPolicy"), agree = element("consent.agree")
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        try preserveClipboard()
        copy.click()
        ownedClipboardChange()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "https://github.com/christo-chen/mac-translator/blob/main/PRIVACY.md")
        XCTAssertTrue(agree.isHittable)
        XCTAssertTrue(element("consent.decline").isHittable)
        XCTAssertEqual(requestCount(), 0)
        app.typeKey(.escape, modifierFlags: [])
        let review = element("consent.review", in: panel)
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(review.isEnabled)
        XCTAssertTrue(element("query.status", in: panel).shownText.contains("使用 AI 前需要先同意数据说明"))
        XCTAssertEqual(requestCount(), 0)
        review.click()
        XCTAssertTrue(agree.waitForExistence(timeout: 5))
        agree.click()
        waitForTranslation()
        XCTAssertEqual(proxyRequestCount("/v1/chat"), 1)
    }

    func testAppStoreTextServiceShowsResult() {
        launch()
        element("test.selectionService", in: controls).click()
        let result = window("panel.result")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(element("query.word.commit", in: result).waitForExistence(timeout: 5))
    }
    #endif

    private func appearanceSnapshots(_ appearance: String) {
        launch(appearance: appearance); openPanel(); shot(appearance+"-empty-panel",panel)
        query("duplicates",word: "duplicate"); shot(appearance+"-dictionary-result",panel)
    }
}

extension XCUIElement {
    /// On macOS a StaticText exposes its string as `value` and leaves `label` empty,
    /// while buttons use `label`. Read whichever one is set.
    var shownText: String {
        let label = self.label
        if !label.isEmpty { return label }
        return (value as? String) ?? ""
    }
}
#endif
