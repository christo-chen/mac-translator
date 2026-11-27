import XCTest
import AppKit
import PDFKit
import CoreText

struct PDFLayoutFixture {
    struct Row {
        let text: String
        var x: CGFloat = 50
        let y: CGFloat
        var size: CGFloat = 12
        var width: CGFloat?
    }
    static func write(_ rows: [Row]) throws -> URL {
        let data = NSMutableData(); var box = CGRect(x: 0,y: 0,width: 600,height: 800)
        let context = CGContext(consumer: CGDataConsumer(data: data)!,mediaBox: &box,nil)!
        context.beginPDFPage(nil)
        for row in rows {
            let text = NSAttributedString(string: row.text,attributes: [.font: NSFont(name: "Helvetica",size: row.size)!,.foregroundColor: NSColor.black])
            let line = CTLineCreateWithAttributedString(text)
            let drawn = row.width.flatMap { CTLineCreateJustifiedLine(line,1,Double($0)) } ?? line
            context.textMatrix = .identity; context.textPosition = CGPoint(x: row.x,y: row.y); CTLineDraw(drawn,context)
        }
        context.endPDFPage(); context.closePDF()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DocumentLayout-"+UUID().uuidString+".pdf")
        try (data as Data).write(to: url); return url
    }
    static let email = ["fixture","example.invalid"].joined(separator: "@")
    static let phone = ["000","000","0000"].joined(separator: "-")
    static let full = "A complete line contains enough ordinary words to exercise paragraph layout."
}
final class DocumentLayoutTests: XCTestCase {
    func read(_ rows: [PDFLayoutFixture.Row]) async throws -> DocumentContent {
        let url = try PDFLayoutFixture.write(rows); defer { try? FileManager.default.removeItem(at: url) }
        return try await DocumentReader(ocr: { _ in XCTFail("文字 PDF 不应走 OCR"); return "" }).read(url) { _,_ in }
    }
    func testLetterSeparatesContactDateAddressSalutationBodyAndSignature() async throws {
        var rows: [PDFLayoutFixture.Row] = [
            .init(text: "Alex Example",y: 750,size: 18),.init(text: PDFLayoutFixture.email,y: 730),.init(text: PDFLayoutFixture.phone,y: 714),
            .init(text: "12 March 2032",y: 688),.init(text: "Recruitment Team",y: 660),.init(text: "Example Company",y: 644),.init(text: "1 Main Street",y: 628),
            .init(text: "Dear Hiring Manager,",y: 600)
        ]
        for paragraph in 0..<3 {
            let y = CGFloat(566-paragraph*78)
            rows += [.init(text: "Paragraph \(paragraph+1) "+PDFLayoutFixture.full,y: y,width: 440),.init(text: PDFLayoutFixture.full,y: y-18,width: 440),.init(text: "This is the final sentence.",y: y-36)]
        }
        rows += [.init(text: "Kind regards,",y: 314),.init(text: "Alex Example",y: 298)]
        let content = try await read(rows), paragraphs = content.paragraphs.map(\.source)
        XCTAssertEqual(paragraphs.count,12,paragraphs.joined(separator: "\n---\n"))
        for value in [PDFLayoutFixture.email,"12 March 2032","Recruitment Team","Example Company","1 Main Street","Dear Hiring Manager,"] { XCTAssertTrue(paragraphs.contains(value),value) }
        for i in 1...3 { XCTAssertTrue(paragraphs.contains { $0.hasPrefix("Paragraph \(i)") && $0.contains("final sentence.") }) }
        XCTAssertEqual(paragraphs.last,"Kind regards, Alex Example")
    }
    func testFirstLineIndentStartsNewParagraphWithoutBlankLine() async throws {
        let content = try await read([
            .init(text: "First "+PDFLayoutFixture.full,y: 700,width: 440),.init(text: PDFLayoutFixture.full,y: 682,width: 440),
            .init(text: "Indented "+PDFLayoutFixture.full,x: 80,y: 664,width: 410),.init(text: PDFLayoutFixture.full,y: 646,width: 440)
        ])
        XCTAssertEqual(content.paragraphs.count,2); XCTAssertTrue(content.paragraphs[1].source.hasPrefix("Indented"))
    }
    func testLargeVerticalGapStartsParagraph() async throws {
        let content = try await read([.init(text: PDFLayoutFixture.full,y: 700,width: 440),.init(text: PDFLayoutFixture.full,y: 682,width: 440),.init(text: PDFLayoutFixture.full,y: 642,width: 440),.init(text: PDFLayoutFixture.full,y: 624,width: 440)])
        XCTAssertEqual(content.paragraphs.count,2)
    }
    func testJustifiedLongParagraphIsNotSplitAtPunctuation() async throws {
        let content = try await read((0..<5).map { .init(text: PDFLayoutFixture.full,y: CGFloat(700-$0*18),width: 440) })
        XCTAssertEqual(content.paragraphs.count,1)
    }
    func testLargerHeadingAndReturnToBody() async throws {
        let content = try await read([.init(text: "A larger heading",y: 730,size: 24)]+(0..<4).map { .init(text: PDFLayoutFixture.full,y: CGFloat(690-$0*18),width: 440) })
        XCTAssertEqual(content.paragraphs.count,2); XCTAssertEqual(content.paragraphs[0].source,"A larger heading")
    }
    func testCommaAndHyphenShortLinesStayInParagraph() async throws {
        let comma = try await read([.init(text: "For the reader,",y: 700)]+(0..<4).map { .init(text: PDFLayoutFixture.full,y: CGFloat(682-$0*18),width: 440) })
        XCTAssertEqual(comma.paragraphs.count,1)
        let hyphen = try await read([.init(text: "A trans-",y: 700),.init(text: "lation can preserve all these words and continue across the original line.",y: 682,width: 440),.init(text: PDFLayoutFixture.full,y: 664,width: 440)])
        XCTAssertEqual(hyphen.paragraphs.count,1); XCTAssertTrue(hyphen.paragraphs[0].source.hasPrefix("A translation"))
    }
    func testTwoColumnsNeverMergeAndReadLeftBeforeRight() async throws {
        var rows: [PDFLayoutFixture.Row] = []
        for i in 0..<3 {
            rows.append(.init(text: "Left \(i) ordinary column text.",y: CGFloat(700-i*18),width: 200))
            rows.append(.init(text: "Right \(i) ordinary column text.",x: 340,y: CGFloat(700-i*18),width: 200))
        }
        let content = try await read(rows), paragraphs = content.paragraphs.map(\.source)
        XCTAssertEqual(paragraphs.count,2,paragraphs.joined(separator: "\n---\n"))
        XCTAssertTrue(paragraphs[0].contains("Left 0")); XCTAssertFalse(paragraphs[0].contains("Right"))
        XCTAssertTrue(paragraphs[1].contains("Right 0")); XCTAssertFalse(paragraphs[1].contains("Left"))
    }
    func testScannedPageUsesInjectedOCRBoxesForSpacing() async throws {
        let url = try PDFLayoutFixture.write([]); defer { try? FileManager.default.removeItem(at: url) }
        let fake: [RecognizedLine] = [
            .init(text: PDFLayoutFixture.full,box: CGRect(x: 0.1,y: 0.8,width: 0.8,height: 0.02)),
            .init(text: PDFLayoutFixture.full,box: CGRect(x: 0.1,y: 0.7775,width: 0.8,height: 0.02)),
            .init(text: PDFLayoutFixture.full,box: CGRect(x: 0.1,y: 0.7275,width: 0.8,height: 0.02)),
            .init(text: PDFLayoutFixture.full,box: CGRect(x: 0.1,y: 0.705,width: 0.8,height: 0.02))
        ]
        let count = DocumentTestCounter()
        let reader = DocumentReader(ocrLines: { _ in await count.add(); return fake })
        let content = try await reader.read(url) { _,_ in }
        XCTAssertEqual(content.paragraphs.count,2); let calls = await count.count; XCTAssertEqual(calls,1)
    }
    func testGeometryFurnitureRemovalAndUnpositionedConservativeFallback() {
        let pages = (1...3).map { number -> [DocumentLayoutLine]? in [
            .init(text: "Header",box: CGRect(x: 50,y: 750,width: 100,height: 12),fontSize: 12,characterWidth: 6),
            .init(text: "Body",box: CGRect(x: 50,y: 500,width: 400,height: 12),fontSize: 12,characterWidth: 6),
            .init(text: "\(number)",box: CGRect(x: 50,y: 30,width: 20,height: 12),fontSize: 12,characterWidth: 6)
        ] }
        XCTAssertEqual(DocumentLayout.removeFurniture(pages).compactMap { $0?.map(\.text) },Array(repeating: ["Body"],count: 3))
        let unpositioned = [DocumentLayoutLine(text: "First",box: .zero,fontSize: 0,characterWidth: 0),DocumentLayoutLine(text: "Second",box: .zero,fontSize: 0,characterWidth: 0,order: 1)]
        XCTAssertEqual(DocumentLayout.paragraphs(unpositioned),["First","Second"])
    }
    func testResumePDFKeepsHangingBulletLinesAndSeparatesInlineBullets() async throws {
        let rows: [PDFLayoutFixture.Row] = [
            .init(text: "Alex Example",y: 760,size: 24),
            .init(text: PDFLayoutFixture.email+" | "+PDFLayoutFixture.phone,y: 736,size: 10),
            .init(text: "EXPERIENCE",y: 706,size: 16),
            .init(text: "Materials: Paper, cord, lanterns",y: 682),
            .init(text: "• Assembled a paper lantern with colored panels and careful",x: 58,y: 658),
            .init(text: "folds.",x: 76,y: 640),
            .init(text: "• Painted a model bridge while keeping every cardboard beam",x: 58,y: 622),
            .init(text: "well aligned.",x: 76,y: 604),
            .init(text: "• Tested a tiny clockwork boat inside a fictional canal",x: 58,y: 586),
            .init(text: "and stored the model inside a paper case.",x: 76,y: 568),
            .init(text: "Paper folding • Lantern painting: colored panels • Model assembly: joins pieces",y: 532,width: 470)
        ]
        let content = try await read(rows),paragraphs = content.paragraphs.map(\.source)
        XCTAssertEqual(paragraphs.count,10,paragraphs.joined(separator: "\n---\n"))
        XCTAssertEqual(paragraphs[0],"Alex Example"); XCTAssertTrue(paragraphs[1].hasPrefix(PDFLayoutFixture.email))
        XCTAssertEqual(paragraphs[2],"EXPERIENCE"); XCTAssertEqual(paragraphs[3],"Materials: Paper, cord, lanterns")
        XCTAssertTrue(paragraphs[4].hasPrefix("• Assembled")); XCTAssertTrue(paragraphs[4].hasSuffix("folds."))
        XCTAssertTrue(paragraphs[5].hasPrefix("• Painted")); XCTAssertTrue(paragraphs[5].hasSuffix("well aligned."))
        XCTAssertTrue(paragraphs[6].hasPrefix("• Tested")); XCTAssertTrue(paragraphs[6].hasSuffix("and stored the model inside a paper case."))
        XCTAssertEqual(Array(paragraphs.suffix(3)),["Paper folding","• Lantern painting: colored panels","• Model assembly: joins pieces"])
    }
    func testAllBulletAndNumberMarkersStartNewParagraphs() {
        let markers = ["•","◦","▪","‣","·","–","-","*","1.","2)","a)"]
        let lines = markers.enumerated().map { index,marker in DocumentLayoutLine(text: marker+" A complete item",box: CGRect(x: 50,y: 700-index*18,width: 400,height: 12),fontSize: 12,characterWidth: 6,order: index) }
        XCTAssertEqual(DocumentLayout.paragraphs(lines),markers.map { $0+" A complete item" })
    }
    func testHangingIndentEndsAtBodyOriginOrLargeGapAndScannedLinesShareRules() {
        let raw: [(String,CGFloat,CGFloat)] = [("• A bullet starts here",50,700),("wrapped continuation",68,682),("Body returns to the margin.",50,664),("• Another bullet",50,646),("continued",68,628),("New paragraph after a gap.",68,574)]
        let lines = raw.map { DocumentLayoutLine(text: $0.0,box: CGRect(x: $0.1,y: $0.2,width: 400,height: 12),fontSize: 12,characterWidth: 6) }
        XCTAssertEqual(DocumentLayout.paragraphs(lines),["• A bullet starts here wrapped continuation","Body returns to the margin.","• Another bullet continued","New paragraph after a gap."])
        let recognized = raw.map { RecognizedLine(text: $0.0,box: CGRect(x: $0.1/600,y: $0.2/800,width: 400.0/600,height: 12.0/800)) }
        XCTAssertEqual(DocumentLayout.paragraphs(DocumentLayout.ocrLines(recognized,size: CGSize(width: 600,height: 800))),DocumentLayout.paragraphs(lines))
    }
}
