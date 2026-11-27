import XCTest
import CoreGraphics

final class OCRImageTests: XCTestCase {
    func testDeviceRGBAndDisplayP3BecomeEightBitSRGB() throws {
        for space in [CGColorSpaceCreateDeviceRGB(), try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))] {
            let context = try XCTUnwrap(CGContext(data: nil,width: 32,height: 16,bitsPerComponent: 8,bytesPerRow: 0,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            let color = try XCTUnwrap(CGColor(colorSpace: space,components: [1,0,0,1]))
            context.setFillColor(color); context.fill(CGRect(x: 0,y: 0,width: 32,height: 16))
            let image = try OCRImage.normalized(XCTUnwrap(context.makeImage()))
            XCTAssertEqual(image.width,32); XCTAssertEqual(image.height,16)
            XCTAssertEqual(image.bitsPerComponent,8); XCTAssertEqual(image.bitsPerPixel,32)
            XCTAssertEqual(image.colorSpace?.name,CGColorSpace.sRGB)
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
            let reference = try XCTUnwrap(color.converted(to: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),intent: .defaultIntent,options: nil)?.components)
            for channel in 0..<3 { XCTAssertEqual(Double(bytes[channel]),Double(min(1,max(0,reference[channel]))*255),accuracy: 3) }
            XCTAssertEqual(bytes[3],255)
        }
    }
    func testFloatingPointHDRPixelsAreConvertedBeforeRecognition() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let context = try XCTUnwrap(CGContext(data: nil,width: 8,height: 8,bitsPerComponent: 32,bytesPerRow: 0,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue))
        context.setFillColor(CGColor(colorSpace: space,components: [2,1.2,0.5,1])!); context.fill(CGRect(x: 0,y: 0,width: 8,height: 8))
        let original = try XCTUnwrap(context.makeImage()); XCTAssertEqual(original.bitsPerComponent,32)
        let image = try OCRImage.normalized(original)
        XCTAssertEqual(image.bitsPerComponent,8); XCTAssertEqual(image.colorSpace?.name,CGColorSpace.sRGB)
    }
    func testTransparentPixelsCompositeOntoWhite() throws {
        let context = try XCTUnwrap(CGContext(data: nil,width: 8,height: 8,bitsPerComponent: 8,bytesPerRow: 0,space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0,y: 0,width: 8,height: 8))
        let image = try OCRImage.normalized(XCTUnwrap(context.makeImage()))
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        XCTAssertEqual(Array(bytes.prefix(4)),[255,255,255,255])
    }
}
