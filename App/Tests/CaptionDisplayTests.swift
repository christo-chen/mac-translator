import XCTest
import AppKit
import SwiftUI

final class CaptionDisplayTests: XCTestCase {
    func actualLines(_ text: String,width: CGFloat,size: CGFloat) -> Int {
        let storage = NSTextStorage(string: text,attributes: [.font:NSFont.systemFont(ofSize: size)])
        let manager = NSLayoutManager(),container = NSTextContainer(size: CGSize(width: width,height: 100_000))
        container.lineFragmentPadding = 0; manager.addTextContainer(container); storage.addLayoutManager(manager)
        let glyphs = manager.glyphRange(for: container); var count = 0
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _,_,_,_,_ in count += 1 }
        return count
    }
    func testLongOriginalAndProvisionalUseAtMostTwoLinesAndKeepTail() {
        for width: CGFloat in [120,380,800] {
            for ending in [" LATEST END"," 最新一句结束👨‍👩‍👧‍👦"] {
                let text = String(repeating: "Earlier spoken words and earlier translation. ",count: 100)+ending
                let slice = CaptionTextLayout.slice(text,width: width,size: 18)
                XCTAssertTrue(slice.text.hasPrefix("…")); XCTAssertTrue(slice.text.hasSuffix(ending.trimmingCharacters(in: .whitespaces)))
                XCTAssertLessThanOrEqual(actualLines(slice.text,width: width,size: 18),2)
                XCTAssertEqual(String(slice.text.dropFirst()),(text as NSString).substring(with: slice.range))
                XCTAssertLessThan(slice.range.location,text.utf16.count)
            }
        }
        XCTAssertEqual(CaptionTextLayout.tail("short",width: 400,size: 18),"short")
        XCTAssertEqual(CaptionTextLayout.tail("invisible",width: 0,size: 18),"")
    }
    func testLeadingEllipsisReservesWidthAndNeverSplitsUnicodeCluster() {
        let text = String(repeating: "家庭👨‍👩‍👧‍👦 café á ",count: 40)+"END👨‍👩‍👧‍👦"
        let slice = CaptionTextLayout.slice(text,width: 130,size: 18)
        XCTAssertLessThanOrEqual(actualLines(slice.text,width: 130,size: 18),2)
        XCTAssertTrue(slice.text.hasSuffix("END👨‍👩‍👧‍👦")); XCTAssertFalse(slice.text.contains("�"))
        XCTAssertEqual((text as NSString).rangeOfComposedCharacterSequence(at: slice.range.location).location,slice.range.location)
    }
    func testMixedWaitingAndSettledTranslationColorsUseSourceRanges() {
        let text = "already settled\nwaiting for refinement"
        let split = "already settled\n".utf16.count
        let spans = [(range:NSRange(location: 0,length: split-1),mutable:false),(range:NSRange(location: split,length: text.utf16.count-split),mutable:true)]
        let styled = CaptionTextLayout.styled(range: NSRange(location: 0,length: text.utf16.count),displayed: text,size: 18,color: Theme.inkNS,spans: spans)
        XCTAssertEqual(styled.attribute(.foregroundColor,at: 0,effectiveRange: nil) as? NSColor,Theme.inkNS)
        XCTAssertEqual(styled.attribute(.foregroundColor,at: split,effectiveRange: nil) as? NSColor,Theme.mutedNS)
        let suffix = "…refinement",range = NSRange(location: text.utf16.count-"refinement".utf16.count,length: "refinement".utf16.count)
        let tail = CaptionTextLayout.styled(range: range,displayed: suffix,size: 18,color: Theme.inkNS,spans: spans)
        XCTAssertEqual(tail.attribute(.foregroundColor,at: 0,effectiveRange: nil) as? NSColor,Theme.mutedNS)
        XCTAssertEqual(tail.attribute(.foregroundColor,at: 2,effectiveRange: nil) as? NSColor,Theme.mutedNS)
    }
}

final class PhrasePresentationTests: XCTestCase {
    func testFirstMeaningDelimitersAndPartOfSpeechPrefixes() {
        for separator in [";","；",",","，","\n","\r\n","\\n"] {
            XCTAssertEqual(DictionaryPresentation.firstMeaning("  vt. 把…送交"+separator+"其他义项  "),"把…送交")
        }
        XCTAssertEqual(DictionaryPresentation.firstMeaning("n. 犯罪"),"犯罪")
        XCTAssertEqual(DictionaryPresentation.firstMeaning("phr. 一起工作，其他"),"一起工作")
        XCTAssertEqual(DictionaryPresentation.firstMeaning("动词： 承诺；别的"),"承诺")
        XCTAssertEqual(DictionaryPresentation.firstMeaning("  只有这一项  "),"只有这一项")
        XCTAssertEqual(DictionaryPresentation.firstMeaning(""),"")
    }
    func testActualCommitToDefinitionShowsOnlyItsFirstMeaning() async throws {
        let dictionary = try LocalTests().dictionary(),result = try await dictionary.lookup("commit to")
        let entry = try XCTUnwrap(result.entries.first)
        XCTAssertTrue(entry.displayDefinition.contains("送交"))
        XCTAssertEqual(DictionaryPresentation.firstMeaning(entry.displayDefinition).replacingOccurrences(of: "...",with: "…"),"把…送交")
        XCTAssertFalse(DictionaryPresentation.firstMeaning(entry.displayDefinition).contains("托付"))
    }
    @MainActor func testEightActualPhraseRowsFitOneScreenWithSingleLineHeight() async throws {
        let dictionary = try LocalTests().dictionary(),entries = try await dictionary.commonPhrases("commit")
        XCTAssertEqual(entries.count,8)
        let host = NSHostingView(rootView: CommonPhraseRows(entries: entries,open: { _ in }).frame(width: 328).fixedSize(horizontal: false,vertical: true))
        host.frame = CGRect(x: 0,y: 0,width: 328,height: 600); host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize.height,247,accuracy: 1)
        XCTAssertEqual(host.fittingSize.width,328,accuracy: 1)
    }
}
