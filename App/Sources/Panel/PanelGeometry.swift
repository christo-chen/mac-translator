import Foundation
import CoreGraphics

enum PanelContentState: Equatable {
    case features, results
    static func resolve(input: String) -> Self { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .features : .results }
}
struct PanelScreen: Equatable {
    let frame: CGRect
    let visibleFrame: CGRect
}
enum PanelGeometry {
    static let width: CGFloat = 360
    static let maximumHeight: CGFloat = 600
    static let margin: CGFloat = 8
    static func validAnchor(_ rect: CGRect?, on screen: PanelScreen, visible: Bool = true, excluded: CGRect? = nil) -> Bool {
        guard visible, let rect, finite(rect), rect.width >= 4, rect.height >= 4,
              screen.frame.contains(rect), rect.maxY > screen.visibleFrame.maxY,
              rect.minY >= screen.frame.maxY - 80 else { return false }
        return excluded.map { !$0.intersects(rect) } ?? true
    }
    static func menu(size: CGSize, anchor: CGRect?, screen: PanelScreen) -> CGRect {
        let visible = screen.visibleFrame
        let sized = bounded(size, within: visible)
        let origin: CGPoint
        if validAnchor(anchor, on: screen), let anchor {
            origin = CGPoint(x: anchor.midX - sized.width / 2, y: min(visible.maxY - margin, anchor.minY - 6) - sized.height)
        } else {
            origin = CGPoint(x: visible.midX - sized.width / 2, y: visible.maxY - margin - sized.height)
        }
        return clamp(CGRect(origin: origin, size: sized), within: visible)
    }
    static func floating(size: CGSize, mouse: CGPoint, screen: PanelScreen) -> CGRect {
        let size = bounded(size, within: screen.visibleFrame)
        return clamp(CGRect(x: mouse.x + 12, y: mouse.y - 12 - size.height, width: size.width, height: size.height), within: screen.visibleFrame)
    }
    static func bounded(_ size: CGSize, within visible: CGRect) -> CGSize {
        CGSize(width: min(max(1,size.width), max(1,visible.width - 2*margin)), height: min(max(1,size.height), maximumHeight, max(1,visible.height - 2*margin)))
    }
    static func clamp(_ rect: CGRect, within visible: CGRect) -> CGRect {
        let size = bounded(rect.size, within: visible)
        return CGRect(x: max(visible.minX + margin, min(rect.minX, visible.maxX - margin - size.width)), y: max(visible.minY + margin, min(rect.minY, visible.maxY - margin - size.height)), width: size.width, height: size.height)
    }
    private static func finite(_ rect: CGRect) -> Bool { [rect.minX,rect.minY,rect.width,rect.height].allSatisfy(\.isFinite) }
}
