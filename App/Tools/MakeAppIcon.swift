import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// Build-time tool: draws the app icon (black rounded square, signal-yellow viewfinder corners,
/// white monospaced "EN") into an .iconset and optional ICNS using ImageIO.
let ink = CGColor(srgbRed: 17/255, green: 17/255, blue: 17/255, alpha: 1)
let accent = CGColor(srgbRed: 1, green: 225/255, blue: 77/255, alpha: 1)
let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

func draw(size: Int) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
    let s = CGFloat(size)
    // macOS icon grid: 824/1024 body centred on the canvas, corner radius about 22.4% of the body.
    let body = s * 824 / 1024, origin = (s - body) / 2
    let rect = CGRect(x: origin, y: origin, width: body, height: body)
    context.addPath(CGPath(roundedRect: rect, cornerWidth: body * 0.224, cornerHeight: body * 0.224, transform: nil))
    context.setFillColor(ink); context.fillPath()
    // Viewfinder corners.
    let frame = body * 0.62, x0 = (s - frame) / 2, y0 = (s - frame) / 2, x1 = x0 + frame, y1 = y0 + frame
    let length = frame * 0.30, width = max(1, frame * 0.07)
    context.setStrokeColor(accent); context.setLineWidth(width); context.setLineCap(.square)
    context.move(to: CGPoint(x: x0, y: y1 - length)); context.addLine(to: CGPoint(x: x0, y: y1)); context.addLine(to: CGPoint(x: x0 + length, y: y1))
    context.move(to: CGPoint(x: x1, y: y0 + length)); context.addLine(to: CGPoint(x: x1, y: y0)); context.addLine(to: CGPoint(x: x1 - length, y: y0))
    context.strokePath()
    // "EN".
    let font = NSFont.monospacedSystemFont(ofSize: frame * 0.42, weight: .bold)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "EN", attributes: [.font: font, .foregroundColor: NSColor(cgColor: white) ?? .white]))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: (s - bounds.width) / 2 - bounds.minX, y: (s - bounds.height) / 2 - bounds.minY)
    CTLineDraw(line, context)
    return context.makeImage()
}

func write(_ image: CGImage, to url: URL) -> Bool {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination)
}

guard [2,3].contains(CommandLine.arguments.count) else { print("用法：make-app-icon <.iconset 目录> [输出.icns]"); exit(2) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var archive: CGImageDestination?
if CommandLine.arguments.count == 3 {
    let output = URL(fileURLWithPath: CommandLine.arguments[2])
    archive = CGImageDestinationCreateWithURL(output as CFURL,"com.apple.icns" as CFString,10,nil)
    guard archive != nil else { print("无法创建 ICNS 编码器");exit(1) }
}
for point in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(point)x\(point).png" : "icon_\(point)x\(point)@2x.png"
        guard let image = draw(size: point * scale), write(image, to: folder.appendingPathComponent(name)) else {
            print("生成 \(name) 失败"); exit(1)
        }
        if let archive { CGImageDestinationAddImage(archive,image,[kCGImagePropertyDPIWidth:72*scale,kCGImagePropertyDPIHeight:72*scale] as CFDictionary) }
    }
}
if let archive,!CGImageDestinationFinalize(archive) { print("ICNS 编码失败");exit(1) }
