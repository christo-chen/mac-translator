import XCTest
import AppKit
import SwiftUI

@MainActor final class Task15LayoutTests: XCTestCase {
    private func measure(_ word: String,stress: Bool) async throws -> [String:CGRect] {
        let dictionary = try LocalDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/ecdict.sqlite").path)
        let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),wordnet: WordNetDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/wordnet.sqlite").path),keyProvider: { "" })
        model.text = word;model.changed();try await DetailTests().waitFor { !model.result.isEmpty };model.confirm()
        try await DetailTests().waitFor { model.detail?.offlineRevision == 1 }
        model.expandedDiagnosticSections = ["英英释义"]
        if stress {
            model.detail?.phrases = [DictionaryEntry(word: "a very long common phrase that must stay inside the panel width",phonetic: "",definition: "",translation: String(repeating: "很长的常用短语释义",count: 30),tags: "",exchange: "")]
            model.detail?.english = [.init(name: "noun",senses: [.init(definition: String(repeating: "Long WordNet definition with several ordinary words. ",count: 20),example: nil)])]
        }
        var frames: [String:CGRect] = [:];model.layoutMeasured = { frames = $0 }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Task15Layout-"+UUID().uuidString+".plist")
        let panel = QueryPanelController(model: model,preferences: PanelPreferences(store: PanelPreferenceFile(url: url)),kind: .menu)
        panel.window.setFrame(CGRect(x: -20000,y: -20000,width: 360,height: 600),display: false)
        for _ in 0..<200 {
            panel.window.contentView?.layoutSubtreeIfNeeded();panel.window.displayIfNeeded()
            if frames["actions."+word] != nil,frames["detail."] != nil,frames["english.sense"] != nil { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertNotNil(frames["actions."+word]);XCTAssertNotNil(frames["detail."])
        model.hide();panel.window.orderOut(nil);panel.window.contentView = nil
        return frames
    }
    func testAppleChineseOxfordContentFitsPanelWithoutChangingItsIntrinsicLayout() async throws {
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(fixtures: UITestDictionaryFixtures.bilingual),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),keyProvider: { "" })
        model.text = "苹果";model.changed();try await DetailTests().waitFor { model.oxford != nil }
        var frames: [String:CGRect] = [:];model.layoutMeasured = { frames = $0 }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Task15AppleLayout-"+UUID().uuidString+".plist")
        let panel = QueryPanelController(model: model,preferences: PanelPreferences(store: PanelPreferenceFile(url: url)),kind: .menu)
        panel.window.setFrame(CGRect(x: -20000,y: -20000,width: 360,height: 600),display: false)
        defer { model.hide();panel.window.orderOut(nil);panel.window.contentView = nil }
        for _ in 0..<200 {
            panel.window.contentView?.layoutSubtreeIfNeeded();panel.window.displayIfNeeded()
            if frames["query.oxford.content"] != nil { break };try await Task.sleep(nanoseconds: 2_000_000)
        }
        let content = try XCTUnwrap(frames["query.oxford.content"]),section = try XCTUnwrap(frames["query.oxford.section"])
        for frame in [content,section] {
            XCTAssertGreaterThan(frame.width,0);XCTAssertGreaterThan(frame.height,0)
            XCTAssertGreaterThanOrEqual(frame.minX,0);XCTAssertLessThanOrEqual(frame.maxX,PanelGeometry.width)
        }
        let raw = try XCTUnwrap(model.oxford)
        let before = NSHostingView(rootView: ChineseOxfordView(raw: raw).padding(Theme.padding).accessibilityElement(children: .combine).font(Theme.font(Theme.body)))
        let after = NSHostingView(rootView: ChineseOxfordView(raw: raw).padding(Theme.padding).accessibilityElement(children: .combine).accessibilityLabel(ChineseOxfordFormatter.entry(raw).accessibilityText).font(Theme.font(Theme.body)))
        before.layoutSubtreeIfNeeded();after.layoutSubtreeIfNeeded()
        XCTAssertEqual(before.fittingSize.width,after.fittingSize.width,accuracy: 0.5)
        XCTAssertEqual(before.fittingSize.height,after.fittingSize.height,accuracy: 0.5)
        XCTAssertEqual(section.width,before.fittingSize.width,accuracy: 0.5)
        XCTAssertEqual(section.height,before.fittingSize.height,accuracy: 0.5)
        let report: [String:Any] = ["method":"native offscreen 360pt panel, exact UI apple fixture; compare intrinsic layout before/after explicit AX label, no real AX/UI automation","content_width":content.width,"content_height":content.height,"section_width":section.width,"section_max_x":section.maxX,"intrinsic_before":[before.fittingSize.width,before.fittingSize.height],"intrinsic_after":[after.fittingSize.width,after.fittingSize.height]]
        try JSONSerialization.data(withJSONObject: report,options: [.prettyPrinted,.sortedKeys]).write(to: LocalTests.appRoot.appendingPathComponent("build/task15-ui-fix-apple-layout.json"))
        if let view = panel.window.contentView,let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds,to: bitmap)
            if let png = bitmap.representation(using: .png,properties: [:]) { try png.write(to: LocalTests.appRoot.appendingPathComponent("build/task15-ui-fix-apple.png")) }
        }
    }
    func testDetailMajorContainersFitPanelForSuitableCommitAndLongContent() async throws {
        var report: [[String:Any]] = []
        for (word,stress) in [("suitable",false),("commit",false),("appropriate",false),("suitable",true)] {
            let frames = try await measure(word,stress: stress)
            let maxX = frames.values.map(\.maxX).max() ?? 0
            report.append(["fixture":word,"synthetic_long_content":stress,"max_x":maxX,"frames":frames.mapValues { ["x":$0.minX,"width":$0.width,"max_x":$0.maxX] }])
            if stress {
                let right = frames.first { $0.key.hasPrefix("phrase.meaning.") }?.value
                XCTAssertNotNil(right);XCTAssertGreaterThanOrEqual(right?.width ?? 0,60)
            }
            let cells = (0..<4).compactMap { frames["cell.4.\($0)"]?.width }
            XCTAssertEqual(cells.count,4)
            if let first = cells.first { for width in cells { XCTAssertEqual(width,first,accuracy: 0.5) } }
            for (key,frame) in frames {
                XCTAssertLessThanOrEqual(frame.width,PanelGeometry.width+0.5,"\(word) / \(stress) / \(key)")
                XCTAssertGreaterThanOrEqual(frame.minX,-0.5,"\(word) / \(stress) / \(key)")
                XCTAssertLessThanOrEqual(frame.maxX,PanelGeometry.width+0.5,"\(word) / \(stress) / \(key)")
            }
        }
        try JSONSerialization.data(withJSONObject: report,options: [.prettyPrinted,.sortedKeys]).write(to: LocalTests.appRoot.appendingPathComponent("build/task15-layout-check.json"))
    }
}
