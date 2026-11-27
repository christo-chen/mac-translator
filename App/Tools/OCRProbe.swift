import Foundation
import AppKit
import CoreText
import Vision

/// Diagnostic only (not part of the app): tries OCR configurations on rendered
/// mixed Chinese/English text and reports which ones read it correctly.
@main struct OCRProbe {
    struct Row: Codable {
        let config: String; let set: String; let text: String; let fontSize: Int
        let recognized: String?; let error: String?; let match: Bool; let ms: Double
    }
    static let texts = ["Hello 世界 Swift 翻译", "我在用 Swift 写一个翻译 App", "Open the 设置 page and click 保存", "Hello world", "你好世界"]
    static let fontSizes = [48, 96]
    static let languageSets: [[String]] = [["en-US", "zh-Hans"], ["zh-Hans", "en-US"], ["zh-Hans"]]

    /// canvas: nil = tight around the text; otherwise a large white canvas with the text near the top-left,
    /// closer to a real screenshot region.
    static func render(_ text: String, size: Int, canvas: (Int, Int)? = nil) throws -> CGImage {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: CGFloat(size)), .foregroundColor: NSColor.black]))
        let width = canvas?.0 ?? Int(CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up)) + size * 2
        let height = canvas?.1 ?? size * 3
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw AppFailure("无法创建图片") }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.textMatrix = .identity
        ctx.textPosition = canvas == nil ? CGPoint(x: size, y: size) : CGPoint(x: 40, y: height - size * 2)
        CTLineDraw(line, ctx)
        guard let image = ctx.makeImage() else { throw AppFailure("无法生成图片") }
        return image
    }
    static func compact(_ s: String) -> String { s.filter { !$0.isWhitespace }.lowercased() }

    static func legacy(_ image: CGImage, _ langs: [String], _ auto: Bool, _ corr: Bool) throws -> String {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.recognitionLanguages = langs
        r.automaticallyDetectsLanguage = auto
        r.usesLanguageCorrection = corr
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([r])
        let lines = (r.results ?? []).compactMap { o -> RecognizedLine? in
            guard let t = o.topCandidates(1).first?.string else { return nil }
            return RecognizedLine(text: t, box: o.boundingBox)
        }
        return OCRParagraphs.merge(lines)
    }
    static func modern(_ image: CGImage, _ langs: [String], _ auto: Bool, _ corr: Bool) async throws -> String {
        var r = RecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.recognitionLanguages = langs.map { Locale.Language(identifier: $0) }
        r.automaticallyDetectsLanguage = auto
        r.usesLanguageCorrection = corr
        return try await r.perform(on: image).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    static func main() async {
        var rows: [Row] = []
        var images: [(String, String, Int, CGImage)] = []
        for t in texts { for s in fontSizes {
            do { images.append(("tight", t, s, try render(t, size: s))) } catch { print("渲染失败：\(t) \(s)") }
        } }
        for t in texts { do { images.append(("wide", t, 48, try render(t, size: 48, canvas: (1600, 600)))) } catch { print("渲染失败：\(t)") } }
        for t in OCRFixture.texts { do { images.append(("unit-fixture", t, 48, try OCRFixture.image(t))) } catch { print("渲染失败：\(t)") } }
        let sets = ["tight", "wide", "unit-fixture"]
        for api in ["legacy", "modern"] {
            for langs in languageSets { for auto in [true, false] { for corr in [true, false] {
                let config = "\(api) langs=\(langs.joined(separator: ",")) auto=\(auto) correction=\(corr)"
                for (set, text, size, image) in images {
                    let start = Date()
                    var recognized: String?; var err: String?
                    do {
                        recognized = api == "legacy" ? try legacy(image, langs, auto, corr) : try await modern(image, langs, auto, corr)
                    } catch { err = "\(error)" }
                    let ms = Date().timeIntervalSince(start) * 1000
                    rows.append(Row(config: config, set: set, text: text, fontSize: size, recognized: recognized, error: err, match: recognized.map { compact($0) == compact(text) } ?? false, ms: ms))
                }
                let mine = rows.filter { $0.config == config }
                let perSet = sets.map { set in let r = mine.filter { $0.set == set }; return "\(set) \(r.filter(\.match).count)/\(r.count)" }.joined(separator: "  ")
                print("\(perSet)  |  \(config)")
            } } }
        }
        let engineConfig = "app OCREngine（当前正式代码）"
        for (set, text, size, image) in images {
            let start = Date(); var recognized: String?; var err: String?
            do { recognized = try await OCREngine().recognize(image) } catch { err = "\(error)" }
            rows.append(Row(config: engineConfig, set: set, text: text, fontSize: size, recognized: recognized, error: err, match: recognized.map { compact($0) == compact(text) } ?? false, ms: Date().timeIntervalSince(start) * 1000))
        }
        let engineRows = rows.filter { $0.config == engineConfig }
        print(String(format: "\n%2d/%2d 正确  %@", engineRows.filter(\.match).count, engineRows.count, engineConfig))
        for r in engineRows where !r.match { print("   未通过：[\(r.set)] \(r.text)（\(r.fontSize)pt）→ \(r.recognized ?? r.error ?? "")") }
        var byConfig: [String: Int] = [:]
        for r in rows where r.match { byConfig[r.config, default: 0] += 1 }
        print("\n全部图片上正确数最多的配置：")
        for (c, n) in byConfig.sorted(by: { $0.value > $1.value }).prefix(8) { print("  \(n)/\(images.count)  \(c)") }
        let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "ocr-probe.json")
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try enc.encode(rows).write(to: out); print("\n详细结果：\(out.path)") } catch { print("写入结果失败：\(error)") }
    }
}
