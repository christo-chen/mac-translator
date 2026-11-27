import XCTest
import PDFKit

final class DocumentInlineTests: XCTestCase {
    func testGeneratedFictionalScheduleWithWideGapsAndPipesStaysOneParagraph() async throws {
        let url = try PDFLayoutFixture.write([
            .init(text: "Model launch: May 2031 (final slot 6 Jun 2031) – end of Dec 2031",y: 700,size: 8),
            .init(text: "| 4 tests/week",x: 360,y: 700,size: 8),
            .init(text: "| approx. 5–6 phases",x: 450,y: 700,size: 8)
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let content = try await DocumentReader(ocr: { _ in XCTFail("文字 PDF 不应走 OCR"); return "" }).read(url) { _,_ in }
        XCTAssertEqual(content.paragraphs.count,1)
        XCTAssertEqual(content.paragraphs[0].source,"Model launch: May 2031 (final slot 6 Jun 2031) – end of Dec 2031 | 4 tests/week | approx. 5–6 phases")
    }
    func testIsolatedSameBaselineFragmentsAndRepeatedColumnsAreDistinguished() {
        for separator in ["|","·","–",""] {
            let fragments = [
                DocumentLayoutLine(text: "Model launch: May 2031",box: CGRect(x: 50,y: 700,width: 150,height: 12),fontSize: 12,characterWidth: 5,order: 0),
                DocumentLayoutLine(text: separator+" 4 tests/week",box: CGRect(x: 330,y: 700,width: 100,height: 12),fontSize: 12,characterWidth: 5,order: 1)
            ]
            XCTAssertEqual(DocumentLayout.paragraphs(fragments).count,1,separator)
        }
        let columns = (0..<4).flatMap { row in [
            DocumentLayoutLine(text: "Left column \(row)",box: CGRect(x: 50,y: 700-row*18,width: 150,height: 12),fontSize: 12,characterWidth: 5,order: row*2),
            DocumentLayoutLine(text: "Right column \(row)",box: CGRect(x: 330,y: 700-row*18,width: 150,height: 12),fontSize: 12,characterWidth: 5,order: row*2+1)
        ] }
        let paragraphs = DocumentLayout.paragraphs(columns)
        XCTAssertFalse(paragraphs.contains { $0.contains("Left") && $0.contains("Right") })
        XCTAssertTrue(paragraphs.first?.hasPrefix("Left") == true); XCTAssertTrue(paragraphs.last?.hasPrefix("Right") == true)
    }
}
