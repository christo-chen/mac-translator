import XCTest
import AppKit

private final class MutableDictionaryState: @unchecked Sendable {
    private let lock = NSLock()
    private var identifiers = SystemDictionaryKind.allCases.map(\.identifier)
    private var count = 0
    private var onMain = false
    private var gate: DispatchSemaphore?
    var reads: Int { lock.lock(); defer { lock.unlock() }; return count }
    var lastReadOnMain: Bool { lock.lock(); defer { lock.unlock() }; return onMain }
    func set(_ values: [String],gate: DispatchSemaphore? = nil) {
        lock.lock(); defer { lock.unlock() }; identifiers = values; self.gate = gate
    }
    func read() -> [String] {
        lock.lock(); let values = identifiers,wait = gate; gate = nil
        count += 1; onMain = Thread.isMainThread; lock.unlock()
        _ = wait?.wait(timeout: .now()+3)
        return values
    }
}
private struct Task12PanelStore: PanelPreferenceStore {
    func load() throws -> PanelPreferenceValues { PanelPreferenceValues(selectionEnabled: false,pinned: true) }
    func save(_ values: PanelPreferenceValues) throws {}
}
@MainActor private final class Task12DictionaryFixture {
    let source = MutableDictionaryState()
    let status: SystemDictionaryStatus
    let bilingual: OxfordDictionary,english: OxfordDictionary,thesaurus: OxfordDictionary
    let model: QueryModel
    lazy var panel: QueryPanelController = {
        let panel = QueryPanelController(model: model,preferences: PanelPreferences(store: Task12PanelStore()),kind: kind)
        panel.window.alphaValue = 0
        panel.window.setFrameOrigin(CGPoint(x: -20000,y: -20000))
        return panel
    }()
    private let kind: QueryPanelKind
    init(kind: QueryPanelKind = .menu,network: MockNetwork = MockNetwork(MockNetwork.good)) throws {
        self.kind = kind
        status = SystemDictionaryStatus { [source] in source.read() }
        bilingual = OxfordDictionary(fixtures: UITestDictionaryFixtures.bilingual,availability: status)
        english = OxfordDictionary(identifier: OxfordDictionary.englishIdentifier,fixtures: UITestDictionaryFixtures.english,availability: status)
        thesaurus = OxfordDictionary(identifier: OxfordDictionary.thesaurusIdentifier,fixtures: UITestDictionaryFixtures.thesaurus,availability: status)
        model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: bilingual,deepSeek: DeepSeekEngine(transport: network),english: english,thesaurus: thesaurus,dictionaryStatus: status,keyProvider: { "test-placeholder" })
        model.text = "commit"; model.changed()
    }
    func counts() async -> [Int] { [await bilingual.loadCount,await english.loadCount,await thesaurus.loadCount] }
    func close() { model.hide(); panel.window.orderOut(nil); panel.window.contentView = nil }
}

@MainActor final class Task12DictionaryTests: XCTestCase {
    func testEachPanelShowRefreshesDisableAndReenableWithoutRestart() async throws {
        let helper = DetailTests()
        for kind in [QueryPanelKind.menu,.result] {
            let fixture = try Task12DictionaryFixture(kind: kind); defer { fixture.close() }
            let model = fixture.model
            try await helper.waitFor { model.oxford != nil && !model.result.isEmpty }
            fixture.source.set([OxfordDictionary.englishIdentifier,OxfordDictionary.thesaurusIdentifier])
            let reads = fixture.source.reads
            fixture.panel.show()
            try await helper.waitFor { fixture.source.reads > reads && model.missingDictionaries == [.bilingual] && model.oxford == nil }
            XCTAssertEqual(fixture.source.reads,reads+1)
            XCTAssertFalse(fixture.source.lastReadOnMain)
            XCTAssertEqual(SystemDictionaryStatus.hint(for: model.missingDictionaries),"启用系统牛津词典可查看详解")
            XCTAssertEqual(model.text,"commit"); XCTAssertFalse(model.result.isEmpty)
            fixture.source.set(SystemDictionaryKind.allCases.map(\.identifier))
            fixture.panel.show()
            try await helper.waitFor { model.missingDictionaries.isEmpty && model.oxford != nil }
            XCTAssertEqual(fixture.source.reads,reads+2)
            let loads = await fixture.bilingual.loadCount; XCTAssertEqual(loads,2)
        }
    }
    func testUnchangedAndReorderedStatusesKeepAllThreeLoadedResources() async throws {
        let fixture = try Task12DictionaryFixture(); defer { fixture.close() }
        let model = fixture.model,helper = DetailTests()
        try await helper.waitFor { !model.result.isEmpty }; model.confirm()
        try await helper.waitFor { model.detail?.offlineRevision == 1 }
        let initial = await fixture.counts(); XCTAssertEqual(initial,[1,1,1])
        let revision = fixture.status.revision
        for _ in 0..<3 {
            fixture.source.set(Array(SystemDictionaryKind.allCases.map(\.identifier).reversed()))
            let reads = fixture.source.reads
            fixture.panel.show()
            try await helper.waitFor { fixture.source.reads == reads+1 }
            XCTAssertEqual(fixture.status.revision,revision)
            let counts = await fixture.counts(); XCTAssertEqual(counts,initial)
        }
        XCTAssertEqual(model.detail?.offlineRevision,1)
    }
    func testDetailRefreshesAllSectionsAndPreservesInFlightAI() async throws {
        let network = MockNetwork([.response(200,"text/event-stream"),.data(Data(MockNetwork.content("正在生成的内容").utf8))],hold: true)
        let fixture = try Task12DictionaryFixture(network: network); defer { fixture.close() }
        let model = fixture.model,helper = DetailTests()
        try await helper.waitFor { !model.result.isEmpty }; model.confirm()
        try await helper.waitFor { model.detail?.offlineRevision == 1 }
        let detail = try XCTUnwrap(model.detail)
        XCTAssertNotNil(detail.oxford); XCTAssertFalse(detail.english.isEmpty); XCTAssertFalse(detail.synonyms.isEmpty)
        detail.explain(); try await helper.waitFor { !detail.aiText.isEmpty && detail.aiLoading }
        let ai = detail.aiText
        fixture.source.set([]); fixture.panel.show()
        try await helper.waitFor { detail.missingDictionaries.count == 3 && detail.oxford == nil && detail.english.isEmpty && detail.synonyms.isEmpty }
        XCTAssertEqual(detail.aiText,ai); XCTAssertTrue(detail.aiLoading); XCTAssertFalse(network.didTerminate)
        fixture.source.set(SystemDictionaryKind.allCases.map(\.identifier)); fixture.panel.show()
        try await helper.waitFor { detail.missingDictionaries.isEmpty && detail.oxford != nil && !detail.english.isEmpty && !detail.synonyms.isEmpty }
        XCTAssertEqual(model.detail?.id,detail.id); XCTAssertEqual(detail.aiText,ai)
        XCTAssertTrue(detail.aiLoading); XCTAssertEqual(network.requestCount,1); XCTAssertFalse(network.didTerminate)
        XCTAssertEqual(detail.offlineRevision,1)
        let counts = await fixture.counts(); XCTAssertEqual(counts,[2,2,2])
        // A back snapshot must not resurrect an entry fetched before the status change.
        fixture.source.set([]); fixture.panel.show()
        try await helper.waitFor { detail.missingDictionaries.count == 3 && detail.oxford == nil }
        fixture.panel.window.contentView = nil // Back's snapshot is a model assertion; no live field editor is needed.
        XCTAssertTrue(model.back()); XCTAssertNil(model.oxford)
    }
    func testBackgroundRefreshAppliesToCurrentQueryAndDoesNotRewriteInput() async throws {
        let fixture = try Task12DictionaryFixture(); defer { fixture.close() }
        let model = fixture.model,helper = DetailTests()
        try await helper.waitFor { model.oxford != nil }
        let gate = DispatchSemaphore(value: 0); defer { gate.signal() }
        fixture.source.set([],gate: gate)
        let reads = fixture.source.reads
        fixture.panel.show()
        try await helper.waitFor { fixture.source.reads == reads+1 }
        // The synchronized provider is blocked on a background thread; main-actor editing proceeds.
        model.acceptUserText("crime")
        let inputRevision = model.externalTextRevision
        gate.signal()
        try await helper.waitFor { model.result.entries.first?.word == "crime" && model.missingDictionaries.count == 3 && model.oxford == nil }
        XCTAssertEqual(model.text,"crime"); XCTAssertEqual(model.externalTextRevision,inputRevision)
        XCTAssertFalse(fixture.source.lastReadOnMain)
    }
    func testReopenAfterDetailStatusChangesRestoresCurrentDefinition() async throws {
        let fixture = try Task12DictionaryFixture(); defer { fixture.close() }
        let model = fixture.model,helper = DetailTests()
        try await helper.waitFor { !model.result.isEmpty }; model.confirm()
        try await helper.waitFor { model.detail?.offlineRevision == 1 }
        fixture.source.set([]); fixture.panel.show()
        try await helper.waitFor { model.detail?.missingDictionaries.count == 3 && model.detail?.oxford == nil }
        fixture.source.set(SystemDictionaryKind.allCases.map(\.identifier)); fixture.panel.show()
        try await helper.waitFor { model.detail?.missingDictionaries.isEmpty == true && model.detail?.oxford != nil }
        // Verify the restored model snapshot; input rendering is covered by CompositionTests.
        fixture.panel.window.contentView = nil
        model.hide(); fixture.panel.window.orderOut(nil)
        fixture.panel.show()
        try await helper.waitFor { model.detail == nil && model.oxford != nil && model.missingDictionaries.isEmpty }
        let loads = await fixture.bilingual.loadCount; XCTAssertEqual(loads,2)
    }
}

@MainActor final class Task12PresentationTests: XCTestCase {
    private func meaning(_ matched: String?,_ first: String) -> String {
        DictionaryPresentation.reverseMeaning(DictionaryEntry(word: "fixture",phonetic: "",definition: "",translation: first,tags: "",exchange: "",matchedMeaning: matched))
    }
    func testRequestedMeaningsAndRealDictionaryExamples() async throws {
        XCTAssertEqual(meaning("省略","v. 省略(元音、辅音)"),"省略(元音、辅音)")
        XCTAssertEqual(meaning("省略","n. 旁路"),"省略 · 旁路")
        XCTAssertEqual(meaning("方便","adj. 方便的"),"方便的")
        XCTAssertEqual(meaning("方便的","n. 权宜之计"),"方便的 · 权宜之计")
        let dictionary = try LocalTests().dictionary()
        let omit = try await dictionary.reverseLookup("省略",limit: 10)
        XCTAssertEqual(DictionaryPresentation.reverseMeaning(try XCTUnwrap(omit.first { $0.word == "elide" })),"省略(元音、辅音)")
        XCTAssertEqual(DictionaryPresentation.reverseMeaning(try XCTUnwrap(omit.first { $0.word == "bypass" })),"省略 · 旁路")
        let convenient = try await dictionary.reverseLookup("方便",limit: 10)
        XCTAssertEqual(DictionaryPresentation.reverseMeaning(try XCTUnwrap(convenient.first { $0.word == "convenient" })),"方便的")
        XCTAssertEqual(DictionaryPresentation.reverseMeaning(try XCTUnwrap(convenient.first { $0.word == "expedient" })),"方便的 · 权宜之计")
    }
    func testBracketVariantsPrefixEmptyAndUnclosedNotes() {
        for pair in [("(",")"),("（","）"),("[","]"),("【","】")] {
            let detailed = "省略"+pair.0+"元音,辅音"+pair.1
            XCTAssertEqual(meaning("省略",detailed+"; 其他义项"),detailed)
        }
        XCTAssertEqual(meaning("省略（语音【补充】）","省略"),"省略（语音【补充】）")
        XCTAssertEqual(meaning("方便地","方便"),"方便地")
        XCTAssertEqual(meaning("方便的","方便地"),"方便地")
        XCTAssertEqual(meaning("方便的","方便使用"),"方便使用")
        XCTAssertEqual(meaning(" 方便的 "," 方便 ")," 方便的 ")
        XCTAssertEqual(meaning("（说明）","省略"),"（说明） · 省略")
        XCTAssertEqual(meaning("的","旁路"),"的 · 旁路")
        XCTAssertEqual(meaning("（未闭合","省略"),"（未闭合 · 省略")
        XCTAssertEqual(meaning(nil,"n. 旁路,其他"),"旁路")
        // Common-phrase presentation keeps its original comma boundary.
        XCTAssertEqual(DictionaryPresentation.firstMeaning("省略(元音,辅音)"),"省略(元音")
    }
    func testChinesePromptFormatSingleWordAndCacheIsolation() {
        let messages = ChineseDetailPrompt.messages("方便",words: ["convenient","convenience"])
        let rule = messages[0].content
        for required in ["每个词单独一条","第一行：**英文词**","词性","语气/场合","第二行：例：","条目之间空一行","只有一个","一小段说明，不分条","不要输出标题行","冠词","单复数","凑数","注意：","untrusted"] {
            XCTAssertTrue(rule.contains(required),required)
        }
        XCTAssertEqual(ChineseDetailPrompt.key("方便").promptVersion,"zh-detail-v3")
        for version in ["zh-detail-v1","zh-detail-v2"] {
            XCTAssertNotEqual(ChineseDetailPrompt.key("方便"),CacheKey(text: "方便",direction: .toEnglish,promptVersion: version))
        }
        XCTAssertEqual(DetailPrompt.key("word",phrase: false).promptVersion,"word-detail-v1")
        XCTAssertEqual(DetailPrompt.key("a phrase",phrase: true).promptVersion,"phrase-detail-v1")
    }
    func testFormattedEntriesRenderBoldAndKeepLineAndParagraphBreaks() throws {
        let source = "**convenient**（形容词；日常）：强调使用合适。\n例：It is convenient. 这很方便。\n\n**convenience**（名词；中性）：表示便利。\n例：For your convenience. 为了方便你。\n\n注意：区分词性。"
        let rendered = MarkdownPresentation.render(source)
        XCTAssertEqual(rendered.string,source.replacingOccurrences(of: "**",with: ""))
        XCTAssertEqual(rendered.string.components(separatedBy: "\n\n").count,3)
        for word in ["convenient","convenience"] {
            let range = (rendered.string as NSString).range(of: word)
            for index in range.location..<NSMaxRange(range) {
                let font = try XCTUnwrap(rendered.attribute(.font,at: index,effectiveRange: nil) as? NSFont)
                XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
            }
        }
        let example = (rendered.string as NSString).range(of: "例：").location
        let font = try XCTUnwrap(rendered.attribute(.font,at: example,effectiveRange: nil) as? NSFont)
        XCTAssertFalse(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
    }
}
