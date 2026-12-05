#if !APP_STORE
import XCTest
import AppKit
import SwiftUI

private final class RecordCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var terms: [String] = []
    func add(_ term: String) { lock.lock(); defer { lock.unlock() }; terms.append(term) }
    var count: Int { lock.lock(); defer { lock.unlock() }; return terms.count }
}
private final class RecordEnabled: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    func set(_ enabled: Bool) { lock.lock(); defer { lock.unlock() }; value = enabled }
    func identifiers() -> [String] { lock.lock(); defer { lock.unlock() }; return value ? [OxfordDictionary.identifier] : [] }
}

final class OxfordRecordsTests: XCTestCase {
    static func chinese(_ index: Int,senses: Int = 3,reading: String = "rǎ") -> OxfordRecord {
        let body = (1...senses).map { "\(String(UnicodeScalar(0x245F+$0)!)) imaginary paper star \(index)-\($0) ▸ We folded a moon boat. 我们折了一艘月亮船。" }.joined(separator: " ")
        return OxfordRecord(headword: "绒略 \(reading)",rawHeadword: "绒略",definition: "绒略 \(reading) noun "+body)
    }
    func testMixedPinyinAndUnrelatedRecordsOnlyKeepTheFictionalEnglishHead() async {
        let correct = OxfordRecord(headword: "glimry",rawHeadword: "glimry¹",definition: "glimry¹ | ˈɡlɪmri | noun a painted moon boat")
        let wrong = Self.chinese(0)
        let engine = OxfordDictionary(fixtures: [:],recordsProvider: { _ in .records([wrong,correct]) })
        let value = await engine.lookup("GLIMRY")
        XCTAssertEqual(value?.records,[correct])
    }
    func testChineseHomographsKeepOrderNormalizeOnlyWhitespaceAndPreserveDifferentReadings() async {
        let first = Self.chinese(1,reading: "rá"),second = Self.chinese(2,reading: "rǎ")
        let duplicate = OxfordRecord(headword: " \t绒略\nrá ",rawHeadword: "绒略²",definition: " \n"+first.definition.replacingOccurrences(of: " ",with: " \t ")+" ")
        let otherReading = OxfordRecord(headword: "绒略 rà",rawHeadword: "绒略 3",definition: second.definition)
        let engine = OxfordDictionary(fixtures: [:],recordsProvider: { _ in .records([first,second,duplicate,otherReading]) })
        let value = await engine.lookup("绒略")
        XCTAssertEqual(value?.records,[first,second,otherReading])
        XCTAssertEqual(value?.records.map(\.pronunciation),["rá","rǎ","rà"])
        XCTAssertEqual(value?.records.first?.definition,first.definition)
    }
    func testOnlyExplicitLemmaOrQueryMatchesAnInflectedFictionalWord() async {
        let root = OxfordRecord(headword: "glimry",rawHeadword: "glimry 1",definition: "glimry 1 | ˈɡlɪmri | verb to fold a moon boat")
        let engine = OxfordDictionary(fixtures: [:],recordsProvider: { _ in .records([root]) })
        let miss = await engine.lookup("glimried"),hit = await engine.lookup("glimried",lemmas: ["glimry"])
        XCTAssertNil(miss); XCTAssertEqual(hit?.records,[root])
        XCTAssertFalse(OxfordHeadword.matches("glimrier",query: "glimry",lemmas: ["glimry"]))
    }
    func testUnavailableEmptyInvalidAndNoMatchingRecordsUseTheExactLegacyResult() async {
        let legacy = "glimry | ˈɡlɪmri | noun a painted moon boat"
        let valid = OxfordRecord(headword: "glimry",rawHeadword: "glimry",definition: "glimry | ˈɡlɪmri | noun another painted moon boat")
        let malformed = OxfordRecord(headword: "glimry",rawHeadword: "glimry",definition: " \t\n ")
        let results: [OxfordRecordsResult] = [.unavailable,.invalid,.records([]),.records([Self.chinese(1)]),.records([valid,malformed])]
        for result in results {
            let engine = OxfordDictionary(fixtures: ["glimry":legacy],recordsProvider: { _ in result })
            let actual = await engine.lookup("glimry")
            XCTAssertEqual(actual,OxfordLookup.legacy(legacy))
            let text = await engine.definition("glimry"); XCTAssertEqual(text,legacy)
        }
        let strict = OxfordDictionary(fixtures: ["glimry":Self.chinese(1).definition],recordsProvider: { _ in .invalid })
        let miss = await strict.lookup("glimry"); XCTAssertNil(miss)
    }
    func testODEAndOTEContinueUsingTheirOldTextPath() async {
        for identifier in [OxfordDictionary.englishIdentifier,OxfordDictionary.thesaurusIdentifier] {
            let engine = OxfordDictionary(identifier: identifier,fixtures: ["glimry":"an unchanged fictional entry"],recordsProvider: { _ in XCTFail("Only OCD may use records"); return .invalid })
            let result = await engine.definition("glimry")
            XCTAssertEqual(result,"an unchanged fictional entry")
        }
    }
    func testChineseAndEnglishHeadMatchingRemovesHomographNumbersButNoOtherText() {
        for suffix in [" 1","²"," 12³","\t9\n"] {
            XCTAssertTrue(OxfordHeadword.matches("绒略"+suffix,query: "绒略"))
            XCTAssertTrue(OxfordHeadword.matches("Glimry"+suffix,query: "glimry"))
        }
        for head in ["绒略甲","绒略 rǎ","绒略 1 other","glimry other"] {
            XCTAssertFalse(OxfordHeadword.matches(head,query: "绒略"))
        }
    }
    func testDetailPresentationKeepsAllSensesWhileDefaultIsFivePerPart() {
        let lookup = OxfordLookup(records: [Self.chinese(1,senses: 8),Self.chinese(2,senses: 4),Self.chinese(3,senses: 2)])
        let entries = OxfordRecordPresentation.entries(lookup,chinese: true)
        XCTAssertEqual(entries.count,1)
        XCTAssertEqual(entries[0].parts.map { $0.senses.count },[8,4,2])
        XCTAssertEqual(entries[0].parts.map { $0.visibleSenses(expanded: false).count },[5,4,2])
    }
    func testManySameReadingRecordsAreGroupedWithoutDiscardingTheirParts() {
        let lookup = OxfordLookup(records: (1...8).map { Self.chinese($0) })
        let entries = OxfordRecordPresentation.entries(lookup,chinese: true)
        XCTAssertEqual(entries.count,1); XCTAssertEqual(entries[0].parts.count,8)
        XCTAssertEqual(entries[0].headword,"绒略"); XCTAssertEqual(entries[0].pronunciation,"rǎ")
        XCTAssertEqual(entries[0].parts.flatMap(\.senses).count,24)
    }
    func testOneExampleDefaultDoesNotDiscardOriginalExamples() {
        let record = OxfordRecord(headword: "绒略 rǎ",rawHeadword: "绒略",definition: "绒略 rǎ noun ① imaginary paper star "+(1...5).map { "▸ We folded moon boat \($0). 我们折了月亮船。" }.joined(separator: " "))
        let part = OxfordRecordPresentation.entries(.init(records: [record]),chinese: true)[0].parts[0]
        XCTAssertEqual(part.visibleSenses(expanded: false)[0].examples.count,1)
        XCTAssertEqual(part.buttonTitle(expanded: false),"展开全部例句")
        XCTAssertEqual(part.visibleSenses(expanded: true)[0].examples.count,5)
    }
    func testPrewarmUsesRecordsAndAvailabilityRevisionStillInvalidatesLoadedResources() async {
        let calls = RecordCalls(),enabled = RecordEnabled()
        let status = SystemDictionaryStatus { enabled.identifiers() }
        let engine = OxfordDictionary(fixtures: [:],availability: status,recordsProvider: { term in calls.add(term); return .records([]) })
        await engine.prewarm(); XCTAssertEqual(calls.count,1)
        let loaded = await engine.loadCount; XCTAssertEqual(loaded,1)
        _ = status.refresh(); await engine.prewarm()
        let same = await engine.loadCount; XCTAssertEqual(same,1)
        enabled.set(false); XCTAssertTrue(status.refresh())
        let before = calls.count
        let unavailable = await engine.lookup("glimry")
        XCTAssertNil(unavailable); XCTAssertEqual(calls.count,before)
        enabled.set(true); XCTAssertTrue(status.refresh()); await engine.prewarm()
        let reloaded = await engine.loadCount; XCTAssertEqual(reloaded,2)
        let disabled = OxfordDictionary(disabled: true,fixtures: [:],recordsProvider: { _ in XCTFail("Disabled dictionary must not call records"); return .invalid })
        let result = await disabled.lookup("glimry"); XCTAssertNil(result)
    }
}

@MainActor final class OxfordRecordsModelTests: XCTestCase {
    func testMultipleRecordsFitTheEstablishedPanelWidthInBothLanguages() {
        for chinese in [true,false] {
            let values = (1...8).map { index -> OxfordRecord in
                if chinese { return OxfordRecordsTests.chinese(index) }
                return OxfordRecord(headword: "glimry",rawHeadword: "glimry",definition: "glimry | ˈɡlɪmri | A. noun ① imaginary paper moon boat \(index) ▸ We folded a silver paper boat. 我们折了一艘银色纸船。 ② a small painted lantern")
            }
            let view = OxfordRecordsView(entries: OxfordRecordPresentation.entries(.init(records: values),chinese: chinese),chinese: chinese)
                .padding(Theme.padding).frame(width: PanelGeometry.width)
            let host = NSHostingView(rootView: view)
            host.frame.size = CGSize(width: PanelGeometry.width,height: 600)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width,PanelGeometry.width,accuracy: 1)
            XCTAssertGreaterThan(host.fittingSize.height,100)
        }
    }
    func testPanelDetailAndBackSnapshotKeepAllRecords() async throws {
        let records = [OxfordRecordsTests.chinese(1),OxfordRecordsTests.chinese(2,reading: "rà")]
        let calls = RecordCalls()
        let engine = OxfordDictionary(fixtures: [:],recordsProvider: { term in calls.add(term); return .records(records) })
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: engine,deepSeek: DeepSeekEngine(transport: DetailTransport()),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),keyProvider: { "test-placeholder" })
        model.text = "绒略"; model.changed()
        try await DetailTests().waitFor { model.status == "未收录" }
        XCTAssertEqual(calls.count,0)
        model.confirm()
        try await DetailTests().waitFor { model.detail?.oxfordLookup?.records.count == 2 }
        XCTAssertEqual(model.detail?.oxfordLookup?.records,records)
        XCTAssertEqual(calls.count,1)
        XCTAssertTrue(model.back()); XCTAssertNil(model.detail); XCTAssertEqual(model.text,"绒略")
        try await Task.sleep(nanoseconds: 20_000_000); XCTAssertEqual(calls.count,1)
        model.hide()
    }
}
#endif
