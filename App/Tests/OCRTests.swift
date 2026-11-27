import XCTest
import AppKit

final class OCRTests: XCTestCase {
    @MainActor static func image(_ text: String) throws -> CGImage {
        try OCRFixture.image(text)
    }
    func testEnglishImageRecognition() async throws {
        let image = try await Self.image("Hello world")
        let text = try await OCREngine().recognize(image)
        XCTAssertTrue(text.lowercased().contains("hello world"), text)
        XCTAssertTrue(OCRFixture.matches(text,"Hello world"),text)
    }
    func testChineseImageRecognition() async throws {
        let image = try await Self.image("你好世界")
        let text = try await OCREngine().recognize(image)
        XCTAssertEqual(text.replacingOccurrences(of: " ", with: ""), "你好世界")
        XCTAssertTrue(OCRFixture.matches(text,"你好世界"),text)
    }
    func testMixedImageRecognition() async throws {
        let image = try await Self.image("Hello 世界 Swift 翻译")
        let text = try await OCREngine().recognize(image)
        XCTAssertTrue(text.contains("Hello"), text); XCTAssertTrue(text.contains("世界"), text)
        XCTAssertTrue(text.contains("Swift"), text); XCTAssertTrue(text.contains("翻译"), text)
        XCTAssertTrue(OCRFixture.matches(text,"Hello 世界 Swift 翻译"),text)
    }
    func testBlankImage() async throws {
        let image = try await Self.image("")
        let text = try await OCREngine().recognize(image)
        XCTAssertEqual(text, "")
    }
    func testReadingOrderRowsAndParagraphs() {
        let lines = [RecognizedLine(text: "second", box: CGRect(x: 0.1,y: 0.65,width: 0.4,height: 0.1)), RecognizedLine(text: "world", box: CGRect(x: 0.5,y: 0.8,width: 0.3,height: 0.1)), RecognizedLine(text: "Hello", box: CGRect(x: 0.1,y: 0.81,width: 0.3,height: 0.1)), RecognizedLine(text: "paragraph", box: CGRect(x: 0.1,y: 0.3,width: 0.6,height: 0.1))]
        XCTAssertEqual(OCRParagraphs.merge(lines), "Hello world second\n\nparagraph")
        XCTAssertEqual(OCRParagraphs.merge([RecognizedLine(text: "你好", box: CGRect(x: 0,y: 0.8,width: 0.3,height: 0.1)), RecognizedLine(text: "世界", box: CGRect(x: 0,y: 0.65,width: 0.3,height: 0.1))]), "你好世界")
    }
    func testMultiScreenCoordinates() {
        let primary = CGRect(x: 0,y: 0,width: 1920,height: 1080)
        XCTAssertEqual(ScreenCoordinates.captureRect(CGRect(x: -500,y: 100,width: 400,height: 300), primaryFrame: primary), CGRect(x: -500,y: 680,width: 400,height: 300))
        XCTAssertEqual(ScreenCoordinates.captureRect(CGRect(x: 0,y: 1200,width: 400,height: 200), primaryFrame: primary).minY, -320)
        XCTAssertEqual(ScreenCoordinates.selection(from: CGPoint(x: 200,y: 300), to: CGPoint(x: -100,y: 100)), CGRect(x: -100,y: 100,width: 300,height: 200))
    }
}
