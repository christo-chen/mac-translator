import XCTest
import AppKit
import PDFKit

final class DocumentTests: XCTestCase {
    func testPDFReflowHyphenAndRepeatedEdges() throws {
        let result = try DocumentText.content(name: "book.pdf",pages: (1...3).map { "Repeated header\n\nA trans-\nlation of text.\n\n\($0)" },reflow: true)
        XCTAssertEqual(result.paragraphs.map(\.source),Array(repeating: "A translation of text.",count: 3))
        XCTAssertEqual(DocumentText.removeFurniture(["Body","Body"]),["Body","Body"])
    }
    func testMarkdownStructureAndCodePreserved() throws {
        let value = try DocumentText.content(name: "a.md",pages: ["# Heading\n\n- list `let x = 1`\n\n```swift\nprint(1)\n```"],markdown: true)
        XCTAssertEqual(value.paragraphs.count,3); XCTAssertTrue(value.paragraphs[2].verbatim)
        let envelope = DocumentEnvelope([value.paragraphs[1].source],token: "test")
        XCTAssertFalse(envelope.text.contains("let x = 1"))
        XCTAssertEqual(envelope.parse(envelope.text),["- list `let x = 1`"])
        XCTAssertTrue(DocumentText.export(value).contains("```swift\nprint(1)\n```"))
    }
    func testLongSentencesPackAndNoTextLoss() throws {
        let source = String(repeating: "A sentence. ",count: 500)
        let pieces = DocumentText.splitLong(source)
        XCTAssertEqual(pieces.joined(),source); XCTAssertTrue(pieces.allSatisfy { $0.count <= 1400 })
        XCTAssertEqual(DocumentText.splitLong(String(repeating: "x",count: 1350)).count,1)
        let content = try DocumentText.content(name: "a",pages: [String(repeating: "a",count: 3500)])
        XCTAssertEqual(content.paragraphs.map(\.source).joined().count,3500)
        for ids in DocumentText.packs(content.paragraphs) { XCTAssertLessThanOrEqual(DocumentEnvelope(ids.map { id in content.paragraphs.first { $0.id == id }!.source }).text.count,1500) }
    }
    func testEnvelopeRejectsExtraMissingReorderedAndDuplicateMarkers() {
        let e = DocumentEnvelope(["one","two"],token: "test")
        XCTAssertEqual(e.parse(e.text),["one","two"])
        XCTAssertNil(e.parse("extra"+e.text)); XCTAssertNil(e.parse(e.text+"extra"))
        XCTAssertNil(e.parse(e.text.replacingOccurrences(of: e.marker(1),with: "")))
        XCTAssertNil(e.parse(e.text.replacingOccurrences(of: e.marker(1),with: e.marker(0))))
        XCTAssertNil(e.parse(e.text+e.marker(2)))
    }
    func testRepeatedAndNestedInlineCodeRestoredIndividually() {
        let source = "Use `x`, then `x`, and ``a`b``."
        let envelope = DocumentEnvelope([source],token: "fixture")
        XCTAssertEqual(envelope.parse(envelope.text),[source])
        XCTAssertEqual(envelope.parseSingle(envelope.singleMessages(direction: .toChinese).last!.content),source)
        XCTAssertNil(envelope.parseSingle("lost code placeholders"))
    }
    func testInlineCodeRemainsAtomicAndEncodedRequestsStayWithinLimit() throws {
        let source = "Explain `"+String(repeating: "x",count: 2000)+"` and "+String(repeating: "`a` ",count: 100)
        let parts = DocumentText.splitLong(source)
        XCTAssertEqual(parts.joined(),source)
        XCTAssertTrue(parts.contains { $0.contains("`"+String(repeating: "x",count: 2000)+"`") })
        for part in parts { XCTAssertLessThanOrEqual(DocumentEnvelope([part]).text.count,1500) }
    }
    func testPageAndCharacterLimitsAndEmptyDocument() {
        XCTAssertThrowsError(try DocumentText.validate(pages: 201,characters: 0))
        XCTAssertThrowsError(try DocumentText.content(name: "x",pages: [String(repeating: "x",count: 300001)]))
        XCTAssertNoThrow(try DocumentText.validate(pages: 200,characters: 300000))
        XCTAssertThrowsError(try DocumentText.content(name: "empty",pages: [" \n\n"]))
    }
    func testExportBilingualAndMissingPlaceholders() throws {
        var content = try DocumentText.content(name: "x.txt",pages: ["first\n\nsecond","last"])
        content.paragraphs[0].translation = "第一段"
        let output = DocumentText.export(content)
        XCTAssertTrue(output.hasPrefix("x.txt\n\n## 第 1 页")); XCTAssertTrue(output.contains("> first\n\n第一段"))
        XCTAssertTrue(output.contains("> second\n\n（未翻译）")); XCTAssertTrue(output.contains("## 第 2 页"))
    }
    func testTextMarkdownAndDOCXReaders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let reader = DocumentReader(ocr: { _ in XCTFail("unexpected OCR"); return "" })
        for ext in ["txt","md","docx"] {
            let url = root.appendingPathComponent("file."+ext)
            if ext == "docx" {
                let text = NSAttributedString(string: "Office document text")
                try text.data(from: NSRange(location: 0,length: text.length),documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: url)
            } else { try "# Hello\n\nText paragraph".write(to: url,atomically: true,encoding: .utf8) }
            let value = try await reader.read(url) { _,_ in }
            XCTAssertEqual(value.pageCount,1); XCTAssertFalse(value.paragraphs.isEmpty)
            XCTAssertTrue(value.paragraphs.map(\.source).joined().contains(ext == "docx" ? "Office document text" : "Hello"))
        }
        let encoded = root.appendingPathComponent("encoded.txt")
        try "UTF16 中文".data(using: .utf16)!.write(to: encoded)
        let value = try await reader.read(encoded) { _,_ in }; XCTAssertTrue(value.paragraphs[0].source.contains("中文"))
    }
    func testGeneratedPDFTextAndScannedPageUsesFakeOCR() async throws {
        let data = NSMutableData()
        var box = CGRect(x: 0,y: 0,width: 400,height: 300)
        let consumer = CGDataConsumer(data: data)!, context = CGContext(consumer: consumer,mediaBox: &box,nil)!
        context.beginPDFPage(nil); context.textPosition = CGPoint(x: 30,y: 200)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Text PDF page",attributes: [.font: NSFont.systemFont(ofSize: 24)])),context)
        context.endPDFPage(); context.beginPDFPage(nil)
        let bitmap = CGContext(data: nil,width: 100,height: 100,bitsPerComponent: 8,bytesPerRow: 0,space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.setFillColor(CGColor(gray: 0.4,alpha: 1)); bitmap.fill(CGRect(x: 0,y: 0,width: 100,height: 100))
        context.draw(bitmap.makeImage()!,in: CGRect(x: 20,y: 20,width: 100,height: 100)); context.endPDFPage(); context.closePDF()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pdf")
        try (data as Data).write(to: url); defer { try? FileManager.default.removeItem(at: url) }
        let counter = DocumentTestCounter()
        let reader = DocumentReader(ocr: { image in await counter.add(); XCTAssertGreaterThanOrEqual(image.width,800); return "Scanned text" })
        let value = try await reader.read(url) { _,_ in }
        XCTAssertEqual(value.pageCount,2); XCTAssertTrue(value.paragraphs.contains { $0.source.contains("Text PDF page") }); XCTAssertTrue(value.paragraphs.contains { $0.source == "Scanned text" })
        let calls = await counter.count; XCTAssertEqual(calls,1)
    }
    func testImageReaderAndIsolatedRoot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,pixelsWide: 20,pixelsHigh: 20,bitsPerSample: 8,samplesPerPixel: 4,hasAlpha: true,isPlanar: false,colorSpaceName: .deviceRGB,bytesPerRow: 0,bitsPerPixel: 0)!
        let url = root.appendingPathComponent("image.png"); try bitmap.representation(using: .png,properties: [:])!.write(to: url)
        let content = try await DocumentReader(allowedRoot: root,ocr: { _ in "Image text" }).read(url) { _,_ in }
        XCTAssertEqual(content.paragraphs[0].source,"Image text")
        do { _ = try await DocumentReader(allowedRoot: root.appendingPathComponent("other"),ocr: { _ in "" }).read(url) { _,_ in }; XCTFail("outside test root accepted") } catch {}
    }
    func testPDFPageLimitRejectsBeforeOCRAndTextLimitRejectsWholeFile() async throws {
        let pdf = PDFDocument()
        let image = NSImage(size: NSSize(width: 10,height: 10))
        image.addRepresentation(NSBitmapImageRep(bitmapDataPlanes: nil,pixelsWide: 10,pixelsHigh: 10,bitsPerSample: 8,samplesPerPixel: 4,hasAlpha: true,isPlanar: false,colorSpaceName: .deviceRGB,bytesPerRow: 0,bitsPerPixel: 0)!)
        for i in 0..<201 { pdf.insert(PDFPage(image: image)!,at: i) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("large.pdf"); XCTAssertTrue(pdf.write(to: url))
        let reader = DocumentReader(ocr: { _ in XCTFail("oversized PDF must not call OCR"); return "" })
        do { _ = try await reader.read(url) { _,_ in }; XCTFail("201 pages accepted") } catch { XCTAssertTrue(error.localizedDescription.contains("200")) }
        let text = root.appendingPathComponent("large.txt"); try String(repeating: "a",count: 300001).write(to: text,atomically: true,encoding: .utf8)
        do { _ = try await reader.read(text) { _,_ in }; XCTFail("oversized text accepted") } catch { XCTAssertTrue(error.localizedDescription.contains("30 万")) }
    }
    func testReaderCancellation() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".txt")
        try "text".write(to: url,atomically: true,encoding: .utf8); defer { try? FileManager.default.removeItem(at: url) }
        let task = Task { try await DocumentReader(ocr: { _ in "" }).read(url) { _,_ in try? await Task.sleep(nanoseconds: 100_000_000) } }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled read returned content") } catch is CancellationError {} catch { XCTFail("unexpected error") }
    }
}
actor DocumentTestCounter { var count = 0; func add() { count += 1 } }

actor DocumentTestRequests {
    var active = 0, maximum = 0, calls = 0
    var malformed = false, failSingle = false
    func configure(malformed: Bool,failSingle: Bool = false) { self.malformed = malformed; self.failSingle = failSingle }
    func response(_ messages: [ChatMessage]) async throws -> String {
        active += 1; maximum = max(maximum,active); calls += 1
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: 50_000_000)
        let text = messages.last!.content
        if malformed && text.components(separatedBy: "⟪P_").count > 3 { return "malformed" }
        if failSingle && text.contains("FAIL") { throw AppFailure("模拟单段失败") }
        return text
    }
}
@MainActor final class DocumentFlowTests: XCTestCase {
    func wait(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<600 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }; XCTFail("document flow timed out")
    }
    func make(_ server: DocumentTestRequests,cache: TranslationCache? = nil) -> DocumentTranslationModel { DocumentTranslationModel(cache: cache,request: { try await server.response($0) }) }
    func testConcurrencyProgressAndCacheRestart() async throws {
        let server = DocumentTestRequests(), cache = try TranslationCache(path: testDatabasePath()), model = make(server,cache: cache)
        let content = try DocumentText.content(name: "x",pages: [(0..<8).map { String(repeating: "x",count: 900)+"\($0)" }.joined(separator: "\n\n")])
        model.install(content); model.start(); try await wait { !model.running }
        XCTAssertEqual(model.completed,8); let maximum = await server.maximum; XCTAssertEqual(maximum,2)
        let calls = await server.calls
        model.install(content); model.start(); try await wait { !model.running }
        let after = await server.calls; XCTAssertEqual(calls,after)
    }
    func testExistingDeepSeekAdapterWithMockNetworkAndPlainFallback() async throws {
        let transport = MockNetwork(MockNetwork.good)
        let request = FeatureTranslation.request(engine: DeepSeekEngine(transport: transport),keyProvider: { "test-placeholder" })
        let model = DocumentTranslationModel(cache: nil,request: request)
        model.install(try DocumentText.content(name: "x",pages: ["one\n\ntwo"]))
        XCTAssertEqual(transport.requestCount,0)
        model.start(); try await wait { !model.running }
        XCTAssertEqual(transport.requestCount,3); XCTAssertEqual(model.completed,2)
        XCTAssertEqual(model.document!.paragraphs.map(\.translation),["苹果很好","苹果很好"])
    }
    func testWholeDocumentDirectionUsedForEveryParagraph() async throws {
        let server = DocumentTestRequests(), cache = try TranslationCache(path: testDatabasePath()), model = make(server,cache: cache)
        let content = try DocumentText.content(name: "mixed",pages: [String(repeating: "英文段落",count: 400)+"\n\n"+String(repeating: "english ",count: 80)])
        model.install(content); model.start(); try await wait { !model.running }
        for p in content.paragraphs {
            let value = try await cache.get(DocumentText.cacheKey(p,direction: .toEnglish))
            let wrong = try await cache.get(DocumentText.cacheKey(p,direction: .toChinese))
            XCTAssertNotNil(value); XCTAssertNil(wrong)
        }
    }
    func testPauseFinishesInflightThenResume() async throws {
        let server = DocumentTestRequests(), model = make(server)
        model.install(try DocumentText.content(name: "x",pages: [(0..<6).map { String(repeating: "x",count: 900)+"\($0)" }.joined(separator: "\n\n")]))
        model.start(); try await Task.sleep(nanoseconds: 15_000_000); model.pause(); try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(model.completed,2); XCTAssertTrue(model.paused); model.resume(); try await wait { !model.running }; XCTAssertEqual(model.completed,6)
    }
    func testPauseDoesNotDispatchFallbackRequestsUntilResume() async throws {
        let server = DocumentTestRequests(); await server.configure(malformed: true)
        let model = make(server); model.install(try DocumentText.content(name: "x",pages: ["one\n\ntwo"]))
        model.start(); try await Task.sleep(nanoseconds: 15_000_000); model.pause()
        try await Task.sleep(nanoseconds: 100_000_000)
        let pausedCalls = await server.calls; XCTAssertEqual(pausedCalls,1); XCTAssertEqual(model.completed,0)
        model.resume(); try await wait { !model.running }
        let completedCalls = await server.calls; XCTAssertEqual(completedCalls,3); XCTAssertEqual(model.completed,2)
    }
    func testCancelDoesNotPublishLateResponse() async throws {
        let server = DocumentTestRequests(), model = make(server)
        model.install(try DocumentText.content(name: "x",pages: ["one\n\ntwo"]))
        model.start(); model.cancel(); try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(model.completed,0); XCTAssertFalse(model.running); XCTAssertFalse(model.document!.paragraphs.contains { $0.working })
    }
    func testMalformedBatchFallsBackAndSingleFailureRetries() async throws {
        let server = DocumentTestRequests(); await server.configure(malformed: true)
        let model = make(server); model.install(try DocumentText.content(name: "x",pages: ["one\n\ntwo"]))
        model.start(); try await wait { !model.running }; XCTAssertEqual(model.completed,2)
        let calls = await server.calls; XCTAssertEqual(calls,3)
        await server.configure(malformed: false,failSingle: true)
        model.install(try DocumentText.content(name: "x",pages: ["FAIL"]))
        model.start(); try await wait { !model.running }; XCTAssertNotNil(model.document!.paragraphs[0].error)
        await server.configure(malformed: false)
        model.retry(model.document!.paragraphs[0].id); try await wait { !model.running }; XCTAssertEqual(model.completed,1)
    }
    func testFallbackFailureDoesNotBlockOtherParagraphAndCancelRestartUsesCompletedCache() async throws {
        let server = DocumentTestRequests(); await server.configure(malformed: true,failSingle: true)
        let cache = try TranslationCache(path: testDatabasePath()), model = make(server,cache: cache)
        let content = try DocumentText.content(name: "x",pages: ["FAIL\n\nSuccessful paragraph"])
        model.install(content); model.start(); try await wait { !model.running }
        XCTAssertNotNil(model.document!.paragraphs[0].error); XCTAssertEqual(model.document!.paragraphs[1].translation,"Successful paragraph")
        await server.configure(malformed: false)
        let before = await server.calls; model.cancel(); model.install(content); model.start(); try await wait { !model.running }
        let after = await server.calls; XCTAssertEqual(after-before,1); XCTAssertEqual(model.completed,2)
    }
}
