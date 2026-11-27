import Foundation
import Vision
import CoreGraphics

struct RecognizedLine: Equatable, Sendable {
    let text: String
    let box: CGRect // Vision normalized coordinates, origin at bottom-left.
}
enum OCRParagraphs {
    static func merge(_ lines: [RecognizedLine]) -> String {
        let useful = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // Form rows first; a tolerance comparator directly in sort is not transitive.
        let ordered = useful.sorted { a, b in a.box.midY == b.box.midY ? a.box.minX < b.box.minX : a.box.midY > b.box.midY }
        var rows: [[RecognizedLine]] = []
        for line in ordered {
            if let index = rows.firstIndex(where: { row in
                let reference = row[0]
                return abs(reference.box.midY - line.box.midY) <= min(reference.box.height, line.box.height) * 0.45
            }) { rows[index].append(line) } else { rows.append([line]) }
        }
        var output = "", previous: CGRect?
        for row in rows {
            let parts = row.sorted { $0.box.minX < $1.box.minX }
            let box = parts.dropFirst().reduce(parts[0].box) { $0.union($1.box) }
            var text = ""
            for part in parts {
                let value = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { text += separator(text, value) }; text += value
            }
            if let previous {
                let gap = previous.minY - box.maxY
                output += gap > max(previous.height, box.height) * 1.0 ? "\n\n" : separator(output, text)
            }
            output += text; previous = box
        }
        return output
    }
    private static func separator(_ left: String, _ right: String) -> String {
        guard let a = left.last, let b = right.first else { return "" }
        return TextRouter.hasChinese(String(a)) && TextRouter.hasChinese(String(b)) ? "" : " "
    }
}
/// Canonical CPU bitmap input for both ScreenCaptureKit images and rendered test images.
/// Normalizes display profiles and floating-point/HDR input to one testable pixel format.
enum OCRImage {
    static func normalized(_ image: CGImage) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,width: image.width,height: image.height,bitsPerComponent: 8,bytesPerRow: 0,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw AppFailure("无法创建 8 位 sRGB 识别图片") }
        let rect = CGRect(x: 0,y: 0,width: image.width,height: image.height)
        context.setFillColor(CGColor(gray: 1,alpha: 1)); context.fill(rect)
        context.draw(image,in: rect)
        guard let result = context.makeImage() else { throw AppFailure("无法转换识别图片") }
        return result
    }
}
actor OCREngine: TranslationEngine {
    /// Chosen from App/scripts/probe-ocr.sh (18 rendered images: tight, wide-canvas, unit fixture):
    /// - Only the Swift `RecognizeTextRequest` with Chinese first and automatic language detection OFF
    ///   reads mixed Chinese/English lines correctly on every image; the older VNRecognizeTextRequest
    ///   returns nothing for a mixed line on a wide canvas.
    /// - That setting slightly misreads pure English ("world" -> "worla"), so when the first pass finds
    ///   no Chinese at all, the text is re-read with the English-only model and that result is used.
    func recognize(_ image: CGImage) async throws -> String {
        OCRParagraphs.merge(try await recognizeLines(image))
    }
    func recognizeLines(_ image: CGImage) async throws -> [RecognizedLine] {
        let image = try OCRImage.normalized(image)
        let mixed = try await chineseFirstPass(image)
        if mixed.contains(where: { TextRouter.hasChinese($0.text) }) { return mixed }
        let english = try englishPass(image)
        return OCRParagraphs.merge(english).isEmpty ? mixed : english
    }
    private func chineseFirstPass(_ image: CGImage) async throws -> [RecognizedLine] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
        request.automaticallyDetectsLanguage = false
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: image)
        let lines = observations.compactMap { observation -> RecognizedLine? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return RecognizedLine(text: text, box: observation.boundingBox.cgRect)
        }
        return lines
    }
    private func englishPass(_ image: CGImage) throws -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { observation -> RecognizedLine? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return RecognizedLine(text: text, box: observation.boundingBox)
        }
        return lines
    }
    func events(for request: EngineRequest) -> AsyncThrowingStream<EngineEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let image = request.image else { throw AppFailure("缺少待识别图片") }
                    let value = try await self.recognize(image)
                    continuation.yield(.recognized(value)); continuation.yield(.finished); continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
