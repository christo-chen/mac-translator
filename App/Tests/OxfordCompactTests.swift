#if !APP_STORE
import XCTest
import SwiftUI
import AppKit

final class OxfordCompactTests: XCTestCase {
    static func circle(_ value: Int) -> String {
        String(UnicodeScalar(value <= 20 ? 0x245F+value : value <= 35 ? 0x3251+value-21 : 0x32B1+value-36)!)
    }
    static func english(count: Int = 8,forms: String = "present participle plimming past tense plam past participle plum") -> OxfordLookup {
        let body = (1...count).map { "\(circle($0)) (an imaginary folding action) 绒跑 rǒnɡ pǎo «paper boat» ‹lantern› ▸ The moon boat glides. 纸船漂着 piāozhe。 ▸ A paper star turns. 纸星转动。" }.joined(separator: " ")
        return .init(records: [.init(headword: "plim",rawHeadword: "plim",definition: "plim | plɪm | A. verb \(forms) "+body)])
    }
    func testAllFiftyCircledNumbersAreBoundariesIncludingTwentyOneThirtyFiveAndThirtySix() {
        let lookup = Self.english(count: 50)
        let part = OxfordRecordPresentation.entries(lookup,chinese: false)[0].parts[0]
        XCTAssertEqual(part.senses.count,50)
        for number in [20,21,35,36,50] {
            XCTAssertEqual(part.senses[number-1].number,Self.circle(number))
            XCTAssertFalse(part.senses[number-2].examples.last!.contains(Self.circle(number)))
        }
        let chinese = OxfordRecord(headword: "绒略 rǎ",rawHeadword: "绒略",definition: "绒略 rǎ noun "+(1...50).map { "\(Self.circle($0)) an imaginary paper boat ▸ A boat turns. 纸船转动。" }.joined(separator: " "))
        XCTAssertEqual(OxfordRecordPresentation.entries(.init(records: [chinese]),chinese: true)[0].parts[0].senses.count,50)
    }
    func testEnglishMeaningMovesNotesAndRemovesOnlyMeaningPinyinPreservingExamplesAndOriginal() {
        let lookup = Self.english()
        let sense = OxfordRecordPresentation.entries(lookup,chinese: false)[0].parts[0].senses[0]
        XCTAssertEqual(sense.primary,"绒跑")
        XCTAssertEqual(sense.annotations,"(an imaginary folding action) «paper boat» ‹lantern›")
        XCTAssertTrue(sense.styled)
        XCTAssertEqual(sense.examples,["The moon boat glides. 纸船漂着 piāozhe。","A paper star turns. 纸星转动。"])
        XCTAssertTrue(lookup.firstDefinition!.contains("rǒnɡ pǎo"))
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("纸的 de"),"纸的")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("纸船 paper"),"纸船 paper")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒西 xī'ān"),"绒西")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒跑 pǎoŋ"),"绒跑 pǎoŋ")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒跑 pǎo-boat"),"绒跑 pǎo-boat")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒跑 rónɡpǎo"),"绒跑")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒放纸 rónɡfànɡzhǐ"),"绒放纸")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒花 huār"),"绒花")
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒跑 rónɡpǎo".decomposedStringWithCanonicalMapping),"绒跑")
    }
    func testUnbalancedAnnotationsAndUnknownRomanTextArePreserved() {
        let raw = "plim | plɪm | A. noun ① (unfinished 绒跑 rǎ ▸ A boat turns. 纸船转动。"
        let sense = OxfordRecordPresentation.entries(.legacy(raw),chinese: false)[0].parts[0].senses[0]
        XCTAssertEqual(sense.primary,"(unfinished 绒跑 rǎ"); XCTAssertFalse(sense.styled)
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("纸船 strange āword"),"纸船 strange āword")
        let note = "plim | plɪm | noun ① 拿（纸片）来 ná ▸ A boat turns. 纸船转动。"
        let kept = OxfordRecordPresentation.entries(.legacy(note),chinese: false)[0].parts[0].senses[0]
        XCTAssertEqual(kept.primary,"拿（纸片）来");XCTAssertEqual(kept.annotations,"")
    }
    func testIdenticalFormsAcrossPartsAppearOnlyOnceInPronunciationHeader() {
        let raw = "plim | plɪm | A. verb present participle plimming past tense plam past participle plum ① 绒跑 rǎ B. transitive verb present participle plimming past tense plam past participle plum ① 绒折 rǎ"
        let entry = OxfordRecordPresentation.entries(.legacy(raw),chinese: false)[0]
        XCTAssertEqual(entry.forms,"plimming · plam · plum")
        XCTAssertEqual(entry.parts.map(\.forms),["",""])
        XCTAssertEqual(entry.parts.map { $0.senses.count },[1,1])
    }
    func testDifferentFormsStayBelowTheirOwnPartAndUnknownFormsNeverDisappear() {
        let raw = "plim | plɪm | A. verb present participle plimming past tense plam ① 绒跑 rǎ B. noun plural plims ① 绒片 rǎ"
        let entry = OxfordRecordPresentation.entries(.legacy(raw),chinese: false)[0]
        XCTAssertEqual(entry.forms,"");XCTAssertEqual(entry.parts.map(\.forms),["plimming · plam","plims"])
        XCTAssertNil(OxfordRecordPresentation.compressedForms("present participle plimming unknown. This remains text."))
        XCTAssertEqual(OxfordRecordPresentation.compressedForms("past tense plimmed past participle plimmed"),"plimmed")
    }
    func testGlobalFormsBeforePartsSharedLabelsAndUnletteredPartAreRecognized() {
        let raw = "plim | plɪm | present participle plimming past tense, past participle plimmed A. transitive verb ① 绒跑 rónɡpǎo"
        let entry = OxfordRecordPresentation.entries(.legacy(raw),chinese: false)[0]
        XCTAssertNil(entry.fallbackRaw);XCTAssertEqual(entry.forms,"plimming · plimmed")
        XCTAssertEqual(entry.parts[0].senses[0].primary,"绒跑")
        let unlettered = "plim | plɪm | past tense plam, plimmed past participle plum verb ① 绒跑 rónɡpǎo"
        let second = OxfordRecordPresentation.entries(.legacy(unlettered),chinese: false)[0]
        XCTAssertNil(second.fallbackRaw);XCTAssertEqual(second.forms,"plam · plimmed · plum")
        XCTAssertEqual(second.parts[0].name,"动词");XCTAssertEqual(second.parts[0].senses.count,1)
    }
    func testFiveSenseDefaultCountsHiddenSensesAndExpansionContainsAllExamples() {
        let part = OxfordRecordPresentation.entries(Self.english(),chinese: false)[0].parts[0]
        XCTAssertEqual(part.visibleSenses(expanded: false).count,5)
        XCTAssertTrue(part.visibleSenses(expanded: false).allSatisfy { $0.examples.count == 1 })
        XCTAssertEqual(part.hiddenSenseCount,3)
        XCTAssertEqual(part.buttonTitle(expanded: false),"展开其余 3 条")
        XCTAssertEqual(part.buttonTitle(expanded: true),"收起")
        XCTAssertEqual(part.visibleSenses(expanded: true).count,8)
        XCTAssertTrue(part.visibleSenses(expanded: true).allSatisfy { $0.examples.count == 2 })
    }
    func testOnlyHiddenExamplesUsesTheExamplesButtonAndNoHiddenContentHasNoButton() {
        let part = OxfordRecordPresentation.entries(Self.english(count: 3),chinese: false)[0].parts[0]
        XCTAssertEqual(part.buttonTitle(expanded: false),"展开全部例句")
        let raw = "plim | plɪm | noun ① 绒跑 rǎ ▸ One paper boat. 一艘纸船。"
        XCTAssertNil(OxfordRecordPresentation.entries(.legacy(raw),chinese: false)[0].parts[0].buttonTitle(expanded: false))
    }
    func testReadingsAndSameReadingRecordsKeepIndependentPartIdentityAndPinyin() {
        let first = OxfordRecordsTests.chinese(1,senses: 8,reading: "rá"),second = OxfordRecordsTests.chinese(2,senses: 7,reading: "rǎ"),third = OxfordRecordsTests.chinese(3,senses: 2,reading: "rá")
        let entries = OxfordRecordPresentation.entries(.init(records: [first,second,third]),chinese: true)
        XCTAssertEqual(entries.map(\.pronunciation),["rá","rǎ"])
        XCTAssertEqual(entries[0].parts.map { $0.senses.count },[8,2]);XCTAssertEqual(entries[1].parts[0].senses.count,7)
        XCTAssertEqual(entries[0].parts[0].buttonTitle(expanded: false),"展开其余 3 条")
        XCTAssertEqual(entries[1].parts[0].buttonTitle(expanded: false),"展开其余 2 条")
        XCTAssertEqual(Set(entries.flatMap { $0.parts.map(\.id) }).count,3)
        let named = OxfordRecord(headword: "绒Q róng",rawHeadword: "绒Q",definition: "绒Q róng noun an imaginary paper label")
        XCTAssertEqual(OxfordRecordPresentation.entries(.init(records: [named]),chinese: true)[0].headword,"绒Q")
    }
    func testUnknownRecordRetainsTheWholeOriginalText() {
        for chinese in [false,true] {
            let raw = "绒略 rǎ unrecognized-format [leave every symbol] ㉑ original fictional material"
            let entry = OxfordRecordPresentation.entries(.legacy(raw),chinese: chinese)[0]
            XCTAssertEqual(entry.fallbackRaw,raw);XCTAssertTrue(entry.parts.isEmpty)
        }
    }
}

private final class CompactCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var words: [String] = []
    func add(_ word: String) { lock.lock(); defer { lock.unlock() }; words.append(word) }
    var count: Int { lock.lock(); defer { lock.unlock() }; return words.count }
}
@MainActor final class OxfordCompactModelTests: XCTestCase {
    func testCommonCompressedFormsFitOneHeaderLineWithoutEllipsis() async throws {
        let entries = OxfordRecordPresentation.entries(OxfordCompactTests.english(),chinese: false)
        var frames: [String:CGRect] = [:]
        let view = OxfordRecordsView(entries: entries,chinese: false).padding(Theme.padding).frame(width: 360)
            .onPreferenceChange(ResultFramesKey.self) { frames = $0 }
        let host = NSHostingView(rootView: view);host.frame = CGRect(x: 0,y: 0,width: 360,height: 600)
        let window = NSWindow(contentRect: host.frame,styleMask: .borderless,backing: .buffered,defer: false)
        window.contentView = host;defer { window.contentView = nil }
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded();if frames["oxford.forms.r0"] != nil { break };try await Task.sleep(nanoseconds: 5_000_000)
        }
        let frame = try XCTUnwrap(frames["oxford.forms.r0"])
        let intrinsic = (entries[0].forms as NSString).size(withAttributes: [.font:NSFont.monospacedSystemFont(ofSize: Theme.caption,weight: .regular)])
        XCTAssertGreaterThanOrEqual(frame.width,intrinsic.width-1)
        XCTAssertLessThan(frame.height,intrinsic.height*1.5)
        XCTAssertLessThanOrEqual(host.fittingSize.width,360.5)
    }
    func testTypingShowRefreshAndBackNeverQueryOCDWhileExplicitMissingConfirmationQueriesOnce() async throws {
        let calls = CompactCalls(),records = [OxfordRecordsTests.chinese(1)]
        let engine = OxfordDictionary(fixtures: [:],recordsProvider: { term in calls.add(term);return .records(records) })
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: engine,deepSeek: DeepSeekEngine(transport: DetailTransport()),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),keyProvider: { "" })
        await engine.prewarm();let warm = calls.count;XCTAssertEqual(warm,1)
        model.text = "commit";model.changed();model.shown()
        try await DetailTests().waitFor { !model.result.isEmpty };model.dictionaryAvailabilityChanged()
        model.text = "绒略";model.changed()
        try await DetailTests().waitFor { model.status == "未收录" }
        XCTAssertTrue(model.chineseCandidates.isEmpty);XCTAssertTrue(model.cedictEntries.isEmpty);XCTAssertEqual(calls.count,warm)
        model.confirm();model.confirm()
        try await DetailTests().waitFor { model.detail?.oxfordLookup != nil }
        XCTAssertEqual(calls.count,warm+1)
        XCTAssertEqual(model.detail?.oxfordPresentation.first?.parts[0].visibleSenses(expanded: false).count,3)
        XCTAssertTrue(model.back());XCTAssertNil(model.detail);XCTAssertEqual(model.text,"绒略")
        model.dictionaryAvailabilityChanged();try await Task.sleep(nanoseconds: 25_000_000)
        XCTAssertEqual(calls.count,warm+1);model.hide()
    }
    func testLateConfirmationCannotOpenDetailAfterEditingOrHiding() async throws {
        for hide in [false,true] {
            let gate = DispatchSemaphore(value: 0),calls = CompactCalls(),network = DetailTransport()
            let engine = OxfordDictionary(fixtures: [:],recordsProvider: { term in
                calls.add(term);_ = gate.wait(timeout: .now()+2)
                return .records([OxfordRecordsTests.chinese(1)])
            })
            let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: engine,deepSeek: DeepSeekEngine(transport: network),keyProvider: { "test-placeholder" })
            model.text = "绒略";model.changed();try await DetailTests().waitFor { model.status == "未收录" }
            model.confirm();try await DetailTests().waitFor { calls.count == 1 }
            if hide { model.hide() } else { model.acceptUserText("commit") }
            gate.signal();try await Task.sleep(nanoseconds: 30_000_000)
            XCTAssertNil(model.detail);XCTAssertEqual(network.count,0)
            if !hide { XCTAssertEqual(model.text,"commit") }
            model.hide()
        }
    }
    func testAutomaticSelectionAndScreenshotMissesUseTranslationWithoutOCD() async throws {
        let calls = CompactCalls(),network = DetailTransport()
        let engine = OxfordDictionary(fixtures: [:],recordsProvider: { term in calls.add(term);return .invalid })
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: engine,deepSeek: DeepSeekEngine(transport: network),keyProvider: { "test-placeholder" })
        model.receive("龘龘龘甲");try await DetailTests().waitFor { !model.translation.isEmpty && !model.isLoading }
        model.receiveOCR("龘龘龘乙");try await DetailTests().waitFor { network.count == 2 && !model.isLoading }
        XCTAssertEqual(calls.count,0);XCTAssertNil(model.detail);model.hide()
    }
    func testReturningToDetailChangesPresentationIdentityAndFreshExpansionStartsCollapsed() async throws {
        let model = try DetailTests().query()
        try await DetailTests().ready(model,"commit");model.confirm()
        try await DetailTests().waitFor { model.detail?.offlineRevision ?? 0 > 0 }
        let detail = try XCTUnwrap(model.detail),revision = detail.presentationRevision
        let expansion = OxfordDetailExpansion();expansion.toggle("r0.p0");XCTAssertTrue(expansion.values.contains("r0.p0"))
        model.openDetail("crime");try await DetailTests().waitFor { model.detail?.term == "crime" }
        XCTAssertTrue(model.back());XCTAssertEqual(model.detail?.id,detail.id)
        XCTAssertGreaterThan(detail.presentationRevision,revision)
        XCTAssertTrue(OxfordDetailExpansion().values.isEmpty);model.hide()
    }
    func testOrdinaryPanelsHaveNoOxfordSectionAndRecommendationLogicIsRetained() throws {
        let root = LocalTests.appRoot
        let english = try String(contentsOf: root.appendingPathComponent("Sources/Panel/QueryView.swift"),encoding: .utf8)
        let chinese = try String(contentsOf: root.appendingPathComponent("Sources/Panel/ChineseQueryView.swift"),encoding: .utf8)
        XCTAssertFalse(english.contains("ExpandRow(\"牛津词典详解\")"))
        let results = try XCTUnwrap(chinese.range(of: "struct ChineseQueryResults:"))
        XCTAssertFalse(chinese[results.lowerBound...].contains("OxfordRecordsView"))
        XCTAssertTrue(english.contains("DictionaryRecommendationPolicy.shouldShow"))
    }
}
#endif
