import XCTest
import AppKit
import SwiftUI

@MainActor final class Task15LayoutTests: XCTestCase {
    private func measure(_ word: String,stress: Bool) async throws -> [String:CGRect] {
        let dictionary = try LocalDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/ecdict.sqlite").path)
        #if !APP_STORE
        let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),wordnet: WordNetDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/wordnet.sqlite").path),keyProvider: { "" })
        #else
        let model = QueryModel(dictionary: dictionary,wordnet: WordNetDictionary(path: LocalTests.appRoot.appendingPathComponent("Resources/wordnet.sqlite").path),keyProvider: { "" })
        #endif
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
    #if !APP_STORE
    func testChineseOxfordIsAbsentFromPanelAndDetailFitsWidth() async throws {
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(fixtures: UITestDictionaryFixtures.bilingual),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),keyProvider: { "" })
        model.text = "苹果";model.changed();try await DetailTests().waitFor { !model.chineseCandidates.isEmpty }
        var frames: [String:CGRect] = [:];model.layoutMeasured = { frames = $0 }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Task19ChineseLayout-"+UUID().uuidString+".plist")
        let panel = QueryPanelController(model: model,preferences: PanelPreferences(store: PanelPreferenceFile(url: url)),kind: .menu)
        panel.window.setFrame(CGRect(x: -20000,y: -20000,width: 360,height: 600),display: false)
        defer { model.hide();panel.window.orderOut(nil);panel.window.contentView = nil }
        panel.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNil(frames["query.oxford.content"]); XCTAssertNil(frames["query.oxford.section"])
        model.confirm();try await DetailTests().waitFor { model.detail?.oxfordLookup != nil }
        for _ in 0..<200 {
            panel.window.contentView?.layoutSubtreeIfNeeded();panel.window.displayIfNeeded()
            if frames["detail.oxford"] != nil { break };try await Task.sleep(nanoseconds: 2_000_000)
        }
        let section = try XCTUnwrap(frames["detail.oxford"])
        XCTAssertGreaterThan(section.width,0);XCTAssertGreaterThan(section.height,0)
        XCTAssertGreaterThanOrEqual(section.minX,0);XCTAssertLessThanOrEqual(section.maxX,PanelGeometry.width)
    }
    #endif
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
