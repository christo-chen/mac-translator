import AppKit
import CoreText

/// Test/tool-only renderer. CoreText uses an explicit bottom-left bitmap coordinate system;
/// no implicit NSGraphicsContext flipping, image orientation metadata or screen is involved.
enum OCRFixture {
    static let texts = ["Hello world", "你好世界", "Hello 世界 Swift 翻译"]
    static func image(_ text: String) throws -> CGImage {
        let width = 1200, height = 320
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,width: width,height: height,bitsPerComponent: 8,bytesPerRow: 0,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw AppFailure("无法创建 OCR 测试图片") }
        context.setFillColor(CGColor(gray: 1,alpha: 1)); context.fill(CGRect(x: 0,y: 0,width: width,height: height))
        context.textMatrix = .identity
        for (index,text) in text.components(separatedBy: "\n").enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,attributes: [.font: NSFont.systemFont(ofSize: 48),.foregroundColor: NSColor.black]))
            context.textPosition = CGPoint(x: 40,y: height-100-index*76)
            CTLineDraw(line,context)
        }
        guard let image = context.makeImage() else { throw AppFailure("无法生成 OCR 测试图片") }; return image
    }
    static func matches(_ actual: String,_ expected: String) -> Bool {
        func compact(_ value: String) -> String { value.filter { !$0.isWhitespace }.lowercased() }
        return compact(actual) == compact(expected)
    }
    static func write(_ image: CGImage,to url: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png,properties: [:]) else { throw AppFailure("无法编码 OCR 测试图片") }
        try data.write(to: url)
    }
}
