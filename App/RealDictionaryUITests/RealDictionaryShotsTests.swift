import XCTest
import AppKit

/// Separate target: explicit screenshot / metadata attachments, no AX-tree or text dumps.
@MainActor final class RealDictionaryShotsTests: XCTestCase {
    private var app: XCUIApplication!
    private var root: URL!
    private var images: [[String:Any]] = [],results: [[String:Any]] = []
    private var activeWord = "",activeStage = "configuration",journal = 0
    private var diagnostics: [[String:Any]] = []
    private enum Timeout { static let launch: TimeInterval = 20,input: TimeInterval = 12,oxford: TimeInterval = 10,layout: TimeInterval = 3 }
    private var clipboard: [[NSPasteboard.PasteboardType:Data]]?
    private var clipboardChange: Int?
    private func element(_ id: String,in parent: XCUIElement? = nil) -> XCUIElement {
        (parent ?? app).descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private var panel: XCUIElement { element("panel.menu") }
    private func wait(_ condition: @escaping () -> Bool,seconds: TimeInterval = 12) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in condition() },object: nil)],timeout: seconds) == .completed
    }
    private func trace(_ event: String,element: String = "",seconds: TimeInterval? = nil,error: Error? = nil,file: StaticString = #fileID,line: UInt = #line) {
        var value: [String:Any] = ["event":event,"word":activeWord,"stage":activeStage,"element":element,"file":String(describing: file),"line":line]
        if let seconds { value["timeout_seconds"] = seconds }
        if let error { let error = error as NSError;value["error_domain"] = error.domain;value["error_code"] = error.code }
        diagnostics.append(value)
        if let data = try? JSONSerialization.data(withJSONObject: value,options: .sortedKeys) { print("REAL_SHOTS_DIAGNOSTIC "+String(decoding: data,as: UTF8.self)) }
    }
    private func stage(_ name: String,element: String = "",file: StaticString = #fileID,line: UInt = #line) {
        activeStage = name;trace("begin",element: element,file: file,line: line)
        do { try saveIndex() } catch { trace("index_attachment_failed",error: error,file: file,line: line) }
    }
    private func require(_ id: String,seconds: TimeInterval,_ condition: @escaping () -> Bool,file: StaticString = #filePath,line: UInt = #line) throws {
        guard wait(condition,seconds: seconds) else {
            trace("timeout",element: id,seconds: seconds,file: file,line: line)
            XCTFail("shot_timeout word=\(activeWord) stage=\(activeStage) element=\(id) timeout=\(seconds)s",file: file,line: line)
            throw ShotError.timeout
        }
    }
    private func attach(_ data: Data,name: String,type: String) {
        let attachment = XCTAttachment(data: data,uniformTypeIdentifier: type)
        attachment.name = name;attachment.lifetime = .keepAlways;add(attachment)
    }
    private func saveIndex() throws {
        journal += 1
        let data = try JSONSerialization.data(withJSONObject: ["screenshots":images,"results":results,"identity":"regular; production is accessory","active_word":activeWord,"active_stage":activeStage,"diagnostics":diagnostics],options: [.prettyPrinted,.sortedKeys])
        attach(data,name: String(format: "real-shots-index-%06d.json",journal),type: "public.json")
    }
    private func shot(_ ordinal: Int,_ word: String,_ name: String,_ expanded: Bool) throws {
        stage(name,element: "panel.menu")
        let safe = String(word.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0) ? String($0) : "_" }.joined().prefix(60))
        let filename = String(format: "%02d-",ordinal)+safe+"-"+name+".png"
        // The sandboxed Runner never writes into the checkout. Only explicit PNG/JSON
        // attachments are exported by the terminal driver after the test finishes.
        attach(panel.screenshot().pngRepresentation,name: "real-shot-"+filename,type: "public.png")
        images.append(["filename":filename,"word":word,"step":name,"expanded":expanded]);try saveIndex()
    }
    private var oxford: XCUIElement { element("query.detail.oxford",in: panel) }
    private func position(_ scroll: XCUIElement) -> DictionaryShotPosition {
        let viewport = scroll.frame
        // Containers can be clipped to the viewport. Track visible text positions as
        // well, by index only; never read labels/values or dump the accessibility tree.
        var frames: [Int:CGRect] = [:]
        for (index,item) in scroll.staticTexts.allElementsBoundByIndex.enumerated() {
            let frame = item.frame
            if !frame.isEmpty,frame.intersects(viewport) { frames[index] = frame }
        }
        return DictionaryShotPosition(section: oxford.exists ? oxford.frame : .zero,content: frames)
    }
    private func move(_ scroll: XCUIElement,delta: CGFloat,from before: DictionaryShotPosition) -> DictionaryShotPosition {
        scroll.scroll(byDeltaX: 0,deltaY: delta)
        _ = wait({ !self.position(scroll).matches(before) },seconds: 0.6)
        return position(scroll)
    }
    private func rewind(_ scroll: XCUIElement) -> Bool {
        var tracker = DictionaryShotScroll(),before = position(scroll)
        for _ in 0..<DictionaryShotScroll.pageLimit {
            let after = move(scroll,delta: max(40,scroll.frame.height-40),from: before)
            if tracker.observe(before: before,after: after) { return true }
            before = after
        }
        trace("rewind_limit_reached",element: "panel.menu/ScrollView");return false
    }
    private func alignOxford(_ scroll: XCUIElement) -> Bool {
        guard rewind(scroll) else { return false }
        var tracker = DictionaryShotScroll(),before = position(scroll)
        for _ in 0..<DictionaryShotScroll.pageLimit {
            let frame = oxford.frame,viewport = scroll.frame
            if !frame.isEmpty,frame.intersects(viewport),frame.minY <= viewport.minY+4 { return true }
            let distance = DictionaryShotScroll.distance(section: frame,viewport: viewport)
            let after = move(scroll,delta: -distance,from: before)
            if tracker.observe(before: before,after: after) {
                // A short section near the document end may be unable to align at top.
                return !oxford.frame.isEmpty && oxford.frame.intersects(scroll.frame)
            }
            before = after
        }
        trace("alignment_limit_reached",element: "query.detail.oxford");return false
    }
    private func captureOxford(_ ordinal: Int,_ word: String,expanded: Bool) throws -> Bool {
        let scroll = panel.scrollViews.firstMatch
        stage(expanded ? "expanded_scroll" : "oxford_scroll",element: "query.detail.oxford")
        try require("panel.menu/ScrollView+query.detail.oxford",seconds: Timeout.layout) { scroll.exists && self.oxford.exists }
        guard alignOxford(scroll) else { trace("alignment_incomplete",element: "query.detail.oxford");return false }
        var tracker = DictionaryShotScroll(),before = position(scroll),captured = 0,needsShot = true
        for _ in 0..<DictionaryShotScroll.pageLimit {
            if needsShot,!oxford.frame.isEmpty,oxford.frame.intersects(scroll.frame) {
                captured += 1
                try shot(ordinal,word,(expanded ? "expanded-" : "oxford-")+String(format: "%03d",captured),expanded)
            }
            let after = move(scroll,delta: -max(40,scroll.frame.height-40),from: before)
            // Two consecutive no-motion attempts, including content positions, are
            // required. The clipped section frame alone cannot establish the bottom.
            if tracker.observe(before: before,after: after) { return captured > 0 }
            needsShot = !before.matches(after);before = after
        }
        trace("page_limit_reached",element: "query.detail.oxford");return false
    }
    private func expand(_ kind: String) throws -> Bool {
        let id = "query.detail.oxford."+kind+".toggle",button = panel.buttons["query.detail.oxford."+kind+".toggle"].firstMatch
        guard button.exists else { return false }
        stage("expand_"+kind,element: id)
        let scroll = panel.scrollViews.firstMatch
        guard rewind(scroll) else { throw ShotError.scroll }
        var tracker = DictionaryShotScroll(),before = position(scroll)
        for _ in 0..<DictionaryShotScroll.pageLimit {
            if button.isHittable {
                button.click()
                try require(id+"/expanded",seconds: Timeout.layout) { button.label.contains("−") }
                return true
            }
            let distance = DictionaryShotScroll.distance(section: button.frame,viewport: scroll.frame)
            let after = move(scroll,delta: -(abs(distance)<4 ? 80 : distance),from: before)
            if tracker.observe(before: before,after: after) { break }
            before = after
        }
        trace("button_unavailable",element: id);throw ShotError.scroll
    }
    private func setWord(_ word: String) throws {
        stage("input",element: "query.input")
        let input = panel.textFields["query.input"].firstMatch
        try require("query.input",seconds: Timeout.input) { input.exists && input.isHittable }
        input.click();input.typeKey("a",modifierFlags: .command)
        if word.unicodeScalars.allSatisfy({ $0.isASCII }) { input.typeText(word) }
        else {
            let board = NSPasteboard.general
            if clipboard == nil { clipboard = (board.pasteboardItems ?? []).map { item in Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type,$0) } }) } }
            board.clearContents();guard board.setString(word,forType: .string) else { throw ShotError.clipboard };clipboardChange = board.changeCount
            input.typeKey("v",modifierFlags: .command)
        }
        try require("query.input/value_matches_word",seconds: Timeout.input) { (input.value as? String)?.precomposedStringWithCanonicalMapping == word.precomposedStringWithCanonicalMapping }
        stage("submit",element: "query.input")
        input.typeKey(XCUIKeyboardKey.return,modifierFlags: [])
    }
    enum ShotError: Error { case clipboard,timeout,scroll }
    func testRealDictionaryScreenshots() throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["RUN_REAL_DICTIONARY_SHOTS"] == "1","Run only through real-dictionary-shots.sh")
        guard let text = environment["REAL_DICTIONARY_SHOTS_CONFIGURATION"],let data = text.data(using: .utf8),
              let config = try JSONSerialization.jsonObject(with: data) as? [String:Any],let words = config["words"] as? [String],!words.isEmpty else { trace("configuration_invalid");XCTFail("shot_configuration_invalid");return }
        results = words.map { ["word":$0,"success":false,"reason":"not_run","fallback":false] }
        stage("runner_setup")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacTranslatorUITest-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true)
        app = XCUIApplication(bundleIdentifier: "com.cwz.mac-translator")
        app.launchArguments = ["-UITestMode","-UITestDirectory",root.path,"-UITestCase","real-dictionary-shots","-UITestScenario","real-dictionary-shots"]
        app.launchEnvironment["DEEPSEEK_API_KEY"] = ""
        defer {
            if let clipboard,NSPasteboard.general.changeCount == clipboardChange {
                let board = NSPasteboard.general;board.clearContents()
                let items = clipboard.map { values -> NSPasteboardItem in let item = NSPasteboardItem();for (type,data) in values { item.setData(data,forType: type) };return item };board.writeObjects(items)
            }
            app.terminate()
        }
        stage("app_launch")
        app.launch()
        stage("controls_wait",element: "test.openMenu")
        let openMenu = element("test.controls").buttons["test.openMenu"].firstMatch
        try require("test.controls/test.openMenu",seconds: Timeout.launch) { openMenu.exists && openMenu.isHittable }
        for (index,word) in words.enumerated() {
            activeWord = word;stage("open_panel",element: "panel.menu")
            var success = false,reason = "navigation_failed",fallback = false
            do {
                // An NSPanel's container may not itself be hittable. The input is the
                // readiness signal, scoped exactly as in the regular desktop UI tests.
                let input = panel.textFields["query.input"].firstMatch
                if !input.exists || !input.isHittable { openMenu.click() }
                try require("panel.menu/query.input",seconds: Timeout.input) { input.exists && input.isHittable }
                if element("query.detail").exists {
                    app.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
                    try require("query.detail/absent_before_query",seconds: Timeout.layout) { !self.element("query.detail").exists }
                }
                try setWord(word)
                stage("detail_wait",element: "query.detail")
                try require("query.detail",seconds: Timeout.input) { self.element("query.detail").exists }
                stage("oxford_wait",element: "query.detail.oxford")
                let hasOxford = oxford.waitForExistence(timeout: Timeout.oxford)
                if !hasOxford { trace("oxford_absent",element: "query.detail.oxford",seconds: Timeout.oxford) }
                do {
                    try shot(index+1,word,"detail-first",false)
                    fallback = !hasOxford
                    if fallback { success = true;reason = "oxford_absent" }
                    else if try captureOxford(index+1,word,expanded: false) {
                        var expanded = false
                        for kind in ["phrasal","idioms"] { if try expand(kind) { expanded = true } }
                        success = expanded ? try captureOxford(index+1,word,expanded: true) : true
                        reason = success ? "completed" : "expanded_scroll_incomplete"
                    } else { reason = "oxford_scroll_incomplete" }
                    stage("return",element: "query.detail")
                    app.typeKey(XCUIKeyboardKey.escape,modifierFlags: [])
                    try require("query.detail/absent",seconds: Timeout.layout) { !self.element("query.detail").exists }
                }
            } catch { success = false;reason = "capture_failed_at_"+activeStage;trace("failure",error: error) }
            results[index] = ["word":word,"success":success,"reason":reason,"fallback":fallback,"stage":activeStage];try saveIndex()
        }
        XCTAssertTrue(results.allSatisfy { $0["success"] as? Bool == true },"one_or_more_words_incomplete")
    }
}
