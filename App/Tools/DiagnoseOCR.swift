import Foundation
import AppKit
import Vision
import VisionKit
import CoreML
import CoreVideo
import Metal
import ImageIO
import UniformTypeIdentifiers

/// Reproduces OCR and CoreVideo allocation failures using synthetic text only.
/// No network, keychain, clipboard, screenshot, private API or user image is used.
@main struct DiagnoseOCR {
    @MainActor static func main() async throws {
        var results: [[String: Any]] = []
        func success(_ label: String,_ values: [String]) {
            let text = values.joined(separator: " ")
            let englishOnly = label.hasPrefix("english-fast-")
            let matches = englishOnly ? ["Hello","Swift"].allSatisfy(text.contains) : OCRFixture.matches(text,"Hello 世界 Swift 翻译")
            results.append(["trial": label,"success": true,"observations": values.count,"recognized_text": text,"recognized_lines": values,"nonempty": !text.isEmpty,"comparison": englishOnly ? "English words only; fast English cannot validate Chinese" : "full mixed text ignoring whitespace/case","matches_expected": matches,"matches_mixed_fixture": OCRFixture.matches(text,"Hello 世界 Swift 翻译")])
        }
        func failure(_ label: String,_ error: Error) {
            let value = error as NSError
            results.append(["trial": label,"success": false,"recognized_text": NSNull(),"recognized_lines": [],"matches_expected": false,"domain": value.domain,"code": value.code,"message": value.localizedDescription])
        }
        func legacy(_ image: CGImage?,data: Data? = nil,buffer: CVPixelBuffer? = nil,cpu: Bool = false,revision: Int? = nil,fast: Bool = false) throws -> [String] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = fast ? .fast : .accurate
            request.recognitionLanguages = fast ? ["en-US"] : ["zh-Hans","en-US"]
            request.automaticallyDetectsLanguage = !fast
            if let revision { request.revision = revision }
            if cpu {
                for (stage,devices) in try request.supportedComputeStageDevices {
                    if let device = devices.first(where: { if case .cpu = $0 { return true }; return false }) { request.setComputeDevice(device,for: stage) }
                }
            }
            let handler: VNImageRequestHandler
            if let buffer { handler = VNImageRequestHandler(cvPixelBuffer: buffer,options: [:]) }
            else if let data { handler = VNImageRequestHandler(data: data,options: [:]) }
            else { handler = VNImageRequestHandler(cgImage: image!,options: [:]) }
            try handler.perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }
        let original = try OCRFixture.image("Hello 世界 Swift 翻译"), standard = try OCRImage.normalized(original)
        if CommandLine.arguments.count > 1 { try OCRFixture.write(original,to: URL(fileURLWithPath: CommandLine.arguments[1])) }
        let grayContext = CGContext(data: nil,width: 1200,height: 320,bitsPerComponent: 8,bytesPerRow: 0,space: CGColorSpaceCreateDeviceGray(),bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        grayContext.draw(standard,in: CGRect(x: 0,y: 0,width: 1200,height: 320))
        let gray = grayContext.makeImage()!
        var formats: [[String: Any]] = []
        for (label,image) in [("original-coretext-srgb",original),("normalized-srgb-rgba",standard),("grayscale",gray)] {
            let pixels = Array(image.dataProvider!.data! as Data)
            let pixelBytes = image.bitsPerPixel / 8
            var nonWhite = 0
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let offset = y * image.bytesPerRow + x * pixelBytes
                    if pixels[offset..<offset+min(3,pixelBytes)].contains(where: { $0 < 240 }) { nonWhite += 1 }
                }
            }
            formats.append(["nonwhite_pixels": nonWhite,"name": label,"bits_per_component": image.bitsPerComponent,"bits_per_pixel": image.bitsPerPixel,"bytes_per_row": image.bytesPerRow,"color_space": image.colorSpace?.name as String? ?? "unknown","alpha": image.alphaInfo.rawValue])
            do { success(label,try legacy(image)) } catch { failure(label,error) }
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"),Locale.Language(identifier: "en-US")]
            request.automaticallyDetectsLanguage = true
            do { success("swift-"+label,try await request.perform(on: image).compactMap { $0.topCandidates(1).first?.string }) } catch { failure("swift-"+label,error) }
        }
        do { success("legacy-advertised-cpu",try legacy(standard,cpu: true)) } catch { failure("legacy-advertised-cpu",error) }
        var modern = RecognizeTextRequest()
        modern.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"),Locale.Language(identifier: "en-US")]
        for (stage,devices) in modern.supportedComputeStageDevices {
            if let device = devices.first(where: { if case .cpu = $0 { return true }; return false }) { modern.setComputeDevice(device,for: stage) }
        }
        do { success("swift-advertised-cpu",try await modern.perform(on: standard).compactMap { $0.topCandidates(1).first?.string }) } catch { failure("swift-advertised-cpu",error) }
        let png = NSMutableData()
        let destination = CGImageDestinationCreateWithData(png,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,standard,nil); CGImageDestinationFinalize(destination)
        do { success("encoded-png",try legacy(nil,data: png as Data)) } catch { failure("encoded-png",error) }
        for revision in VNRecognizeTextRequest.supportedRevisions {
            do { success("english-fast-revision-\(revision)-cpu",try legacy(gray,cpu: true,revision: revision,fast: true)) } catch { failure("english-fast-revision-\(revision)-cpu",error) }
        }
        var allocations: [[String: Any]] = []
        for size in [16,64,1200] {
            for kind in ["plain","iosurface","metal"] {
                let attributes: [String: Any] = kind == "iosurface" ? [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] : (kind == "metal" ? [kCVPixelBufferMetalCompatibilityKey as String: true] : [:])
                var buffer: CVPixelBuffer?
                let status = CVPixelBufferCreate(nil,size,size == 1200 ? 320 : size,kCVPixelFormatType_32BGRA,attributes as CFDictionary,&buffer)
                allocations.append(["kind": kind,"width": size,"height": size == 1200 ? 320 : size,"status": status])
                if size == 1200,kind == "plain",let buffer {
                    CVPixelBufferLockBaseAddress(buffer,[])
                    let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),width: 1200,height: 320,bitsPerComponent: 8,bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),space: CGColorSpace(name: CGColorSpace.sRGB)!,bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                    context.draw(standard,in: CGRect(x: 0,y: 0,width: 1200,height: 320)); context.flush()
                    CVPixelBufferUnlockBaseAddress(buffer,[])
                    do { success("explicit-bgra-pixel-buffer",try legacy(nil,buffer: buffer)) } catch { failure("explicit-bgra-pixel-buffer",error) }
                }
            }
        }
        do { success("swift-document",try await RecognizeDocumentsRequest().perform(on: standard).map { $0.document.text.transcript }) } catch { failure("swift-document",error) }
        if ImageAnalyzer.isSupported {
            var configuration = ImageAnalyzer.Configuration(.text); configuration.locales = ["zh-Hans","en-US"]
            do { success("visionkit",[try await ImageAnalyzer().analyze(standard,orientation: .up,configuration: configuration).transcript]) } catch { failure("visionkit",error) }
        }
        let value: [String: Any] = ["expected_text": "Hello 世界 Swift 翻译","renderer": "CoreText; 1200x320; 48pt; identity text matrix; bottom-left context; no image orientation metadata","formats": formats,"allocations": allocations,"metal_device_available": MTLCreateSystemDefaultDevice() != nil,"trials": results]
        print(String(decoding: try JSONSerialization.data(withJSONObject: value,options: [.prettyPrinted,.sortedKeys]),as: UTF8.self))
        if results.contains(where: { $0["success"] as? Bool != true || $0["matches_expected"] as? Bool != true }) { exit(1) }
    }
}
