import XCTest
import AppKit

@MainActor final class Task11PresentationTests: XCTestCase {
    func testRealReverseRankingAndMatchingMeaning() async throws {
        let dictionary = try LocalTests().dictionary()
        let normalized = TextRouter.normalize("\u{F96D}略")
        XCTAssertEqual(Array(normalized.utf8),Array("省略".utf8))
        let canonical = try await dictionary.reverseLookup(normalized); XCTAssertEqual(canonical.first?.word,"omit")
        let omit = try await dictionary.reverseLookup("省略",limit: 10)
        XCTAssertEqual(Set(omit.prefix(4).map(\.word)),["omit","omission","elide","ellipsis"])
        XCTAssertGreaterThan(try XCTUnwrap(omit.firstIndex { $0.word == "bypass" }),3)
        let hit = try await dictionary.reverseLookup("打")
        XCTAssertTrue(Set(hit.prefix(5).map(\.word)).isSuperset(of: ["hit","beat","strike"]))
        let development = try await dictionary.reverseLookup("发展")
        XCTAssertEqual(Set(development.prefix(2).map(\.word)),["develop","development"])
        let convenience = try await dictionary.reverseLookup("方便")
        XCTAssertTrue(convenience.prefix(2).contains { $0.word == "convenient" })
        XCTAssertEqual(DictionaryPresentation.reverseMeaning(try XCTUnwrap(omit.first { $0.word == "bypass" })),"省略 · 旁路")
        XCTAssertEqual(DictionaryPresentation.reverseMeaning(try XCTUnwrap(hit.first { $0.word == "strike" })),"打 · 罢工")
        XCTAssertEqual(DictionaryPresentation.reverseMeaning(try XCTUnwrap(convenience.first { $0.word == "convenient" })),"方便的")
    }
    func testMarkdownStylesListsNewlinesAndIncompleteStream() throws {
        let unfinished = MarkdownPresentation.render("**apple")
        XCTAssertEqual(unfinished.string,"**apple")
        let rendered = MarkdownPresentation.render("# 标题\n**apple** *quiet* `code`\n- item\n1. numbered")
        XCTAssertEqual(rendered.string,"标题\napple quiet code\n• item\n1. numbered")
        let apple = (rendered.string as NSString).range(of: "apple").location
        XCTAssertTrue(NSFontManager.shared.traits(of: try XCTUnwrap(rendered.attribute(.font,at: apple,effectiveRange: nil) as? NSFont)).contains(.boldFontMask))
        let italic = (rendered.string as NSString).range(of: "quiet").location
        XCTAssertTrue(NSFontManager.shared.traits(of: try XCTUnwrap(rendered.attribute(.font,at: italic,effectiveRange: nil) as? NSFont)).contains(.italicFontMask))
        for index in 0..."**apple**".count { XCTAssertFalse(MarkdownPresentation.render(String("**apple**".prefix(index))).string.contains("�")) }
        XCTAssertEqual(MarkdownPresentation.render("普通中文\n下一行").string,"普通中文\n下一行")
    }
    func testChinesePromptNoPaddingAndIndependentVersion() {
        let prompt = ChineseDetailPrompt.messages("苹果",words: ["apple"])[0].content
        for requirement in ["不要输出标题","只有一个","冠词","单复数","untrusted"] { XCTAssertTrue(prompt.contains(requirement)) }
        let key = ChineseDetailPrompt.key("苹果")
        XCTAssertEqual(key.promptVersion,"zh-detail-v3")
        XCTAssertNotEqual(key,CacheKey(text: "苹果",direction: .toEnglish,promptVersion: "zh-detail-v1"))
        XCTAssertEqual(DetailPrompt.key("word",phrase: false).promptVersion,"word-detail-v1")
        XCTAssertEqual(DetailPrompt.key("a phrase",phrase: true).promptVersion,"phrase-detail-v1")
    }
}

#if !APP_STORE
@MainActor final class DictionaryStatusTests: XCTestCase {
    func testDisabledVersusEnabledButMissingAndRefresh() async throws {
        let enabled = SystemDictionaryStatus { SystemDictionaryKind.allCases.map(\.identifier) }
        let disabled = SystemDictionaryStatus { [] }
        let missingWord = OxfordDictionary(fixtures: [:],availability: enabled)
        let enabledState = await missingWord.isEnabled(); XCTAssertTrue(enabledState)
        let missing = await missingWord.definition("unknown"); XCTAssertNil(missing)
        let unavailable = OxfordDictionary(availability: disabled)
        let disabledState = await unavailable.isEnabled(),definition = await unavailable.definition("commit"); XCTAssertFalse(disabledState); XCTAssertNil(definition)
        XCTAssertNil(SystemDictionaryStatus.hint(for: []))
        XCTAssertEqual(SystemDictionaryStatus.hint(for: SystemDictionaryKind.allCases),"启用系统牛津词典可查看详解")
        let model = SettingsModel(cache: nil,dictionaryStatus: disabled); model.refreshDictionaries()
        XCTAssertEqual(model.dictionaries.count,3); XCTAssertTrue(model.dictionaries.values.allSatisfy { !$0 })
        let revision = disabled.revision; XCTAssertFalse(disabled.refresh()); XCTAssertEqual(disabled.revision,revision)
    }
}
#endif
