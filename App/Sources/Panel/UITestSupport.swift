#if DEBUG
import AppKit
import SwiftUI
import CoreText

#if !APP_STORE
actor UITestUpdateFetcher: UpdateFetching {
    private var count = 0
    func latest() async throws -> AppRelease? {
        defer { count += 1 }
        if count == 2 { return nil }
        if count >= 3 { throw UpdateFailure.response }
        return AppRelease(version: "0.3.0",url: URL(string: "https://github.com/christo-chen/mac-translator/releases/tag/v0.3.0")!)
    }
}
enum UITestDictionaryFixtures {
    static let phraseOutput = UITestAIReplies.phraseOutput
    static let chineseOutput = UITestAIReplies.chineseOutput
    // Authored examples in the system text format, never copied dictionary exports.
    static let bilingual = [
        "commit": "commit | BrE kəˈmɪt, AmE kəˈmɪt | A. transitive verb ① (fictional act) 做 ▸ the toy captain refused to commit a crime in the story 玩具船长拒绝在故事中犯罪 ② (model project) 投入 ▸ we commit a paper boat to the model fleet 我们把纸船加入模型船队",
        "crime": "crime | kraɪm | A. noun ① 虚构故事中的坏事 ▸ the paper hero solved a crime in the model city 纸片英雄解决了模型城的案件",
        "苹果": "苹果 pínɡɡuǒ noun apple",
        "省略": "省略 shěnɡlüè verb leave out▸ 省略蓝色纸片。 Leave out the blue paper tile."
    ]
    static let english = ["commit": "commit | kəˈmɪt | verb 1 begin a fictional model project: they commit to building the paper tower. 2 place a craft item in a collection: we commit the toy boat to the display."]
    static let thesaurus = ["commit": "commit verb 1 the craft team committed to the paper tower. carry out, undertake, finish, do, perform, complete. 2 the maker committed a boat to the display. entrust, give, hand over, assign, delegate, transfer."]

}

#endif
/// Small synthetic resources only. Never copies bundled corpus entries or user data.
enum UITestAIReplies {
    static let chineseOutput = "omit：省去内容，常用于正式表达。\nYou may omit this paragraph.\n你可以省略这一段。\nleave out：口语中常用。\nLeave out the details.\n省略细节。\nellipsis：指文字的省略现象。\nEllipsis avoids repetition.\n省略可避免重复。"
    static let phraseOutput = "用于描述实施犯罪，语气正式。\nHe committed a crime last year.\n他去年犯了罪。\nThey refused to commit a crime.\n他们拒绝犯罪。"
}

enum UITestOpenDictionaries {
    static func make(root: URL) throws -> (WordNetDictionary,CEDICTDictionary) {
        let wn = root.appendingPathComponent("open-wordnet.sqlite"),cc = root.appendingPathComponent("open-cedict.sqlite")
        if !FileManager.default.fileExists(atPath: wn.path) {
            let db = try SQLiteDatabase(path: wn.path)
            try db.exec("PRAGMA user_version=1; CREATE TABLE lexical_entries(id TEXT PRIMARY KEY,lemma TEXT COLLATE NOCASE,pos TEXT); CREATE INDEX lemma_index ON lexical_entries(lemma); CREATE TABLE senses(entry_id TEXT,synset_id TEXT,ordinal INTEGER); CREATE INDEX synset_members ON senses(synset_id); CREATE TABLE synsets(id TEXT PRIMARY KEY,pos TEXT,definition TEXT); CREATE TABLE examples(synset_id TEXT,text TEXT);")
            let entry = try db.prepare("INSERT INTO lexical_entries VALUES (?,?,?)"),sense = try db.prepare("INSERT INTO senses VALUES (?,?,0)")
            for (index,word) in ["commit","pledge","bind","run","go","move","good","well"].enumerated() {
                let id = "fixture-\(index)",group = index < 3 ? "pledge" : index < 6 ? "move" : "good"
                try entry.bind(1,id); try entry.bind(2,word); try entry.bind(3,"v"); try entry.execute()
                try sense.bind(1,id); try sense.bind(2,group); try sense.execute()
            }
            try db.exec("INSERT INTO synsets VALUES ('pledge','v','make a synthetic pledge'),('move','v','move in a synthetic example'),('good','a','a synthetic positive quality'); INSERT INTO examples VALUES ('pledge','They commit to the example.'),('move','They go to the example.');")
        }
        if !FileManager.default.fileExists(atPath: cc.path) {
            let db = try SQLiteDatabase(path: cc.path)
            try db.exec("PRAGMA user_version=1; CREATE TABLE entries(traditional TEXT,simplified TEXT,pinyin TEXT,glosses TEXT); CREATE INDEX simplified_index ON entries(simplified); CREATE INDEX traditional_index ON entries(traditional);")
            let statement = try db.prepare("INSERT INTO entries VALUES (?,?,?,?)")
            for (traditional,simplified,pinyin,definitions) in [("方便","方便","fang1 bian4",["convenient","suitable"]),("省略","省略","sheng3 lu:e4",["to omit","to leave out"]),("蘋果","苹果","ping2 guo3",["apple"])] {
                try statement.bind(1,traditional); try statement.bind(2,simplified); try statement.bind(3,pinyin)
                try statement.bind(4,String(decoding: JSONEncoder().encode(definitions),as: UTF8.self)); try statement.execute()
            }
        }
        return (WordNetDictionary(path: wn.path),CEDICTDictionary(path: cc.path))
    }
}

/// Compiled out of Release. An invalid test launch fails closed instead of using real data.
final class UITestEnvironment: @unchecked Sendable {
    static var current: UITestEnvironment?
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("-UITestMode") }
    let root: URL
    let scenario: String
    let testCase: String
    let appearance: String
    var realDictionaries: Bool { scenario == "real-dictionary-shots" }
    private let lock = NSLock()
    private var entries: [String] = []
    init(root: URL, scenario: String = "success", testCase: String = "unknown", appearance: String = "light") throws {
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL
        let parent = resolved.deletingLastPathComponent()
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let runnerTemporary = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.cwz.mac-translator.uitests.xctrunner/Data/tmp",isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        let shotsTemporary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers/com.cwz.mac-translator.realshots.xctrunner/Data/tmp",isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let validDirectory = parent == temporary || parent == runnerTemporary || parent == shotsTemporary
        guard validDirectory,
              resolved.lastPathComponent.hasPrefix("MacTranslatorUITest-"),
              !resolved.lastPathComponent.dropFirst("MacTranslatorUITest-".count).isEmpty else { throw AppFailure("UI 测试目录必须是系统临时目录内独立的 MacTranslatorUITest-* 文件夹") }
        self.root = resolved; self.scenario = scenario; self.testCase = testCase; self.appearance = appearance
        try FileManager.default.createDirectory(at: resolved,withIntermediateDirectories: true)
        try write(["activation_policy_verified": false,"test_case": testCase,"application_identity": "regular","production_identity": "accessory","identity_difference": "菜单栏面板测试在有 Dock 图标的普通 App 测试身份下运行，与正式版 accessory 身份不同", "network": "fake transport only; prewarm disabled","keychain": "disabled","temporary_directory": resolved.path],name: "launch.json")
        let compatibility = MacOSCompatibility.current
        try write(["expanded_status_interface":compatibility.usesExpandedStatusInterface,"modern_audio":compatibility.usesModernAudio,"translation_strategy":compatibility.usesTranslationStrategy],name: "compatibility.json")
    }
    static func fromArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) throws -> UITestEnvironment? {
        guard arguments.contains("-UITestMode") else { return nil }
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag),arguments.indices.contains(index+1) else { return nil }; return arguments[index+1]
        }
        guard let path = value("-UITestDirectory") else { throw AppFailure("UI 测试缺少 -UITestDirectory，已拒绝使用真实用户数据") }
        return try UITestEnvironment(root: URL(fileURLWithPath: path),scenario: value("-UITestScenario") ?? "success",testCase: value("-UITestCase") ?? "unknown",appearance: value("-UITestAppearance") ?? "light")
    }
    func write(_ value: [String: Any],name: String) throws {
        try JSONSerialization.data(withJSONObject: value,options: [.prettyPrinted,.sortedKeys]).write(to: root.appendingPathComponent(name),options: .atomic)
    }
    @MainActor func verifyActivationPolicy() throws {
        guard NSApplication.shared.activationPolicy() == .regular else { throw AppFailure("UI 测试未能切换为普通 App 身份，已停止启动") }
        let path = root.appendingPathComponent("launch.json")
        var value = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
        value["activation_policy_verified"] = true
        try write(value,name: "launch.json")
    }
    func entry(_ name: String) {
        lock.lock(); defer { lock.unlock() }; entries.append(name)
        try? write(["entries": entries,"used_fallback_entry": entries.contains("fallback")],name: "entries.json")
    }
    func writePerformance() throws { try Data(Performance.shared.json().utf8).write(to: root.appendingPathComponent("performance.json"),options: .atomic) }
    static let screenshotSource = "Please close the window before you leave."
    @MainActor static func screenshotImage() throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),let context = CGContext(data: nil,width: 1400,height: 260,bitsPerComponent: 8,bytesPerRow: 0,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw AppFailure("无法生成 UI 测试文字图片") }
        context.setFillColor(CGColor(gray: 1,alpha: 1)); context.fill(CGRect(x: 0,y: 0,width: 1400,height: 260))
        context.textMatrix = .identity; context.textPosition = CGPoint(x: 40,y: 120)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: screenshotSource,attributes: [.font: NSFont.systemFont(ofSize: 48),.foregroundColor: NSColor.black])),context)
        guard let image = context.makeImage() else { throw AppFailure("无法生成 UI 测试文字图片") }; return image
    }
}

/// Never creates URLSession, reads KeyStore/environment secrets, or opens a socket.
final class UITestTransport: NetworkTransport, @unchecked Sendable {
    static let output = "测试译文第一段，第二段，翻译完成。"
    private let environment: UITestEnvironment
    private let lock = NSLock()
    private var requests = 0, chunks = 0, completed = 0, cancelled = 0,proxyRequests = 0
    private var proxyRequestsByPath = ["/v1/chat":0,"/v1/quota":0,"/v1/document/start":0]
    init(environment: UITestEnvironment) { self.environment = environment; publish() }
    private func publishLocked() {
        try? environment.write(["requests": requests,"chunks": chunks,"completed": completed,"cancelled": cancelled,"proxy_requests":proxyRequests,"proxy_requests_by_path":proxyRequestsByPath,"real_network_requests": 0,"prewarm_requests": 0],name: "transport.json")
    }
    private func publish() { lock.lock(); defer { lock.unlock() }; publishLocked() }
    private func addChunk() { lock.lock(); defer { lock.unlock() }; chunks += 1; publishLocked() }
    private func finish(cancelled wasCancelled: Bool) { lock.lock(); defer { lock.unlock() }; if wasCancelled { cancelled += 1 } else { completed += 1 }; publishLocked() }
    func prewarm() {} // Explicitly disabled; the production prewarm hook cannot reach the network.
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent,Error> {
        lock.lock(); requests += 1
        if request.url?.host == "proxy.invalid" {
            proxyRequests += 1;proxyRequestsByPath[request.url?.path ?? "",default: 0] += 1
        }
        let number = requests; publishLocked(); lock.unlock()
        let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
        let messages = body?["messages"] as? [[String: String]] ?? []
        let slow = messages.last?["content"]?.contains("缓慢") == true
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if request.url?.host == "proxy.invalid" {
                        let path = request.url?.path ?? ""
                        let object: [String:Any]?
                        if path == "/v1/quota" { object = ["caption_seconds":3540,"document_count":9,"global_paused":false] }
                        else if path == "/v1/document/start" { object = ["document_token":"22222222-2222-4222-8222-222222222222","expires_at":Date().timeIntervalSince1970+7200] }
                        else if environment.scenario == "proxy-global-paused" { object = ["error":["code":"global_paused"]] }
                        else { object = nil }
                        if let object {
                            continuation.yield(.response(environment.scenario == "proxy-global-paused" && path == "/v1/chat" ? 503 : 200,"application/json"))
                            continuation.yield(.data(try JSONSerialization.data(withJSONObject: object)));finish(cancelled: false);continuation.finish();return
                        }
                    }
                    if environment.scenario == "timeout" { try await Task.sleep(nanoseconds: 60_000_000_000); return }
                    if environment.scenario == "retry" && number == 1 {
                        continuation.yield(.response(503,"application/json")); continuation.finish(); return
                    }
                    continuation.yield(.response(200,"text/event-stream"))
                    let detail = messages.first?["content"]?.contains("offlineExamples") == true
                    let chinese = messages.first?["content"]?.contains("offlineWords") == true
                    let pieces = chinese ? [UITestAIReplies.chineseOutput] : detail ? [UITestAIReplies.phraseOutput] : ["测试译文第一段，","第二段，","翻译完成。"]
                    for (index,text) in pieces.enumerated() {
                        try await Task.sleep(nanoseconds: slow && index > 0 ? 5_000_000_000 : (environment.scenario == "streaming" && index > 0 ? 2_000_000_000 : 500_000_000))
                        try Task.checkCancellation()
                        let object: [String: Any] = ["choices": [["index": 0,"delta": ["content": text],"finish_reason": NSNull()]]]
                        let data = try JSONSerialization.data(withJSONObject: object)
                        addChunk(); continuation.yield(.data(Data(("data: "+String(decoding: data,as: UTF8.self)+"\n\n").utf8)))
                    }
                    continuation.yield(.data(Data("data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)))
                    finish(cancelled: false); continuation.finish()
                } catch { finish(cancelled: true); continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor enum UITestTabIdentifiers {
    static func apply(to root: NSView) {
        let identifiers = ["tab.history","tab.wordbook","tab.translation","tab.chat"]
        func visit(_ view: NSView) {
            if let tabs = view as? NSTabView {
                for (index,item) in tabs.tabViewItems.enumerated() where index < identifiers.count {
                    (item as? NSAccessibilityProtocol)?.setAccessibilityIdentifier(identifiers[index])
                }
                let children = (tabs.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }.filter { $0.accessibilityRole() == .radioButton }
                if children.count == identifiers.count {
                    for (child,identifier) in zip(children,identifiers) { child.setAccessibilityIdentifier(identifier) }
                }
            }
            for child in view.subviews { visit(child) }
        }
        visit(root)
    }
}

struct UITestControlsView: View {
    let openPanel: () -> Void
    let screenshot: () -> Void
    let performance: () -> Void
    var body: some View {
        VStack(alignment: .leading,spacing: 12) {
            SectionLabel("UI 测试控制")
            MutedText("普通 App 测试身份；正式版为 accessory")
            Button("打开菜单面板（后备入口）",action: openPanel).accessibilityIdentifier("test.openMenu")
            Button("注入文字图片并运行 Vision",action: screenshot).accessibilityIdentifier("test.screenshot")
            Button("导出性能 JSON",action: performance).accessibilityIdentifier("test.exportPerformance")
            #if APP_STORE
            Button("用服务翻译测试选文") {
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                board.setString("commit", forType: .string)
                (NSApp.servicesProvider as? TranslationService)?.translateSelection(board, userData: nil, error: nil)
            }.accessibilityIdentifier("test.selectionService")
            #endif
            Button("面板外部点击区域") {}.accessibilityIdentifier("test.outside")
        }.font(Theme.font(Theme.control)).foregroundStyle(Theme.ink).buttonStyle(BrutalButtonStyle(bordered: true)).padding(Theme.padding).background(Theme.paper).frame(width: 340)
    }
}
@MainActor final class UITestControls {
    let window: NSWindow
    init(openPanel: @escaping () -> Void,screenshot: @escaping () -> Void,performance: @escaping () -> Void) {
        window = NSWindow(contentRect: CGRect(x: 20,y: 40,width: 380,height: 230),styleMask: [.titled,.closable],backing: .buffered,defer: false)
        window.title = "UI Test Controls"; window.setAccessibilityIdentifier("test.controls")
        window.isReleasedWhenClosed = false
        if let screen = NSScreen.main { window.setFrameOrigin(CGPoint(x: screen.visibleFrame.minX+20,y: screen.visibleFrame.minY+20)) }
        window.contentView = NSHostingView(rootView: UITestControlsView(openPanel: openPanel,screenshot: screenshot,performance: performance))
        window.makeKeyAndOrderFront(nil); NSApplication.shared.activate()
    }
}
/// UI test mode only: XCUITest types key by key, and if the user's current input source is a
/// Chinese input method (e.g. Pinyin) the keystrokes land in the IME candidate window instead
/// of the text field. Restrict this app's own text input contexts to Roman input sources, the
/// same mechanism password fields use; the system restores the user's input source afterwards.
/// Nothing outside this app is touched.
enum UITestInputGuard {
    nonisolated(unsafe) private static var tokens: [Any] = []
    static func apply() {
        MainActor.assumeIsolated {
            NSTextInputContext.current?.allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]
        }
    }
    static func install() {
        guard tokens.isEmpty else { return }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown], handler: { event in
            apply(); DispatchQueue.main.async { apply() }
            return event
        }) { tokens.append(monitor) }
        tokens.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            apply(); DispatchQueue.main.async { apply() }
        })
    }
}
#endif
