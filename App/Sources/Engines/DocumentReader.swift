import AppKit
import PDFKit
import ImageIO

struct DocumentReader {
    var ocr: @Sendable (CGImage) async throws -> String
    var ocrLines: (@Sendable (CGImage) async throws -> [RecognizedLine])?
    var allowedRoot: URL?
    init(allowedRoot: URL? = nil,ocr: (@Sendable (CGImage) async throws -> String)? = nil,ocrLines: (@Sendable (CGImage) async throws -> [RecognizedLine])? = nil) {
        self.allowedRoot = allowedRoot
        if let ocr { self.ocr = ocr } else { self.ocr = { try await OCREngine().recognize($0) } }
        if let ocrLines { self.ocrLines = ocrLines }
        else if ocr == nil { self.ocrLines = { try await OCREngine().recognizeLines($0) } }
        else { self.ocrLines = nil }
    }
    func read(_ url: URL, progress: @escaping @Sendable (Int,Int) async -> Void) async throws -> DocumentContent {
        if let allowedRoot {
            guard url.resolvingSymlinksInPath().path.hasPrefix(allowedRoot.resolvingSymlinksInPath().path+"/") else { throw AppFailure("测试模式只读取隔离目录中的文档") }
        }
        let ext = url.pathExtension.lowercased()
        var pages: [String] = [], layouts: [[DocumentLayoutLine]?] = [], count = 0
        func append(_ text: String,lines: [DocumentLayoutLine]? = nil) throws { count += text.count; try DocumentText.validate(pages: pages.count+1,characters: count); pages.append(text); layouts.append(lines) }
        try Task.checkCancellation()
        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url) else { throw AppFailure("无法打开 PDF（文件可能已损坏）") }
            guard !pdf.isLocked else { throw AppFailure("PDF 已加密，请先解锁后再选择文件") }
            try DocumentText.validate(pages: pdf.pageCount,characters: 0)
            for index in 0..<pdf.pageCount {
                try Task.checkCancellation(); await progress(index+1,pdf.pageCount)
                guard let page = pdf.page(at: index) else { throw AppFailure("无法读取第 \(index+1) 页") }
                var text = page.string ?? ""
                var lines = DocumentLayout.pdfLines(page)
                if text.filter({ !$0.isWhitespace }).count < 3 {
                    let bounds = page.bounds(for: .mediaBox)
                    guard bounds.width > 0,bounds.height > 0,bounds.width*2 <= 16000,bounds.height*2 <= 16000 else { throw AppFailure("PDF 页面尺寸过大或无效，无法识别") }
                    let image = page.thumbnail(of: NSSize(width: bounds.width*2,height: bounds.height*2),for: .mediaBox)
                    var rect = CGRect(origin: .zero,size: image.size)
                    guard let bitmap = image.cgImage(forProposedRect: &rect,context: nil,hints: nil) else { throw AppFailure("无法渲染扫描页") }
                    if let ocrLines {
                        let recognized = try await ocrLines(bitmap)
                        lines = DocumentLayout.ocrLines(recognized,size: bounds.size)
                        text = recognized.map(\.text).joined(separator: "\n")
                    } else { text = try await ocr(bitmap); lines = [] }
                }
                try Task.checkCancellation(); try append(text,lines: lines)
            }
        } else if ["png","jpg","jpeg","heic","tiff"].contains(ext) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL,nil) else { throw AppFailure("无法打开图片") }
            let total = CGImageSourceGetCount(source); try DocumentText.validate(pages: total,characters: 0)
            for index in 0..<total {
                try Task.checkCancellation(); await progress(index+1,total)
                guard let image = CGImageSourceCreateImageAtIndex(source,index,nil) else { throw AppFailure("无法读取图片") }
                try append(try await ocr(image))
            }
        } else if ext == "docx" {
            await progress(1,1)
            let value = try NSAttributedString(url: url,options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],documentAttributes: nil)
            try append(value.string)
        } else if ["txt","md"].contains(ext) {
            await progress(1,1)
            let data = try Data(contentsOf: url)
            var encoding = String.Encoding.utf8
            let text: String
            if let utf8 = String(data: data,encoding: .utf8) { text = utf8 }
            else { text = try String(contentsOf: url,usedEncoding: &encoding) }
            try append(text)
        } else { throw AppFailure("不支持此格式，请选择 PDF、图片、DOCX、TXT 或 Markdown") }
        try Task.checkCancellation()
        return try DocumentText.content(name: url.lastPathComponent,pages: pages,markdown: ext == "md",reflow: ext == "pdf",layoutPages: ext == "pdf" ? layouts : nil)
    }
}
