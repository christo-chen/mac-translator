import AppKit
import ScreenCaptureKit

enum ScreenCoordinates {
    static func captureRect(_ rect: CGRect, primaryFrame: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryFrame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
    static func selection(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x,end.x), y: min(start.y,end.y), width: abs(end.x-start.x), height: abs(end.y-start.y))
    }
}
final class SelectionOverlayWindow: NSWindow { override var canBecomeKey: Bool { true } }
@MainActor final class ScreenshotSelection {
    static let privacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    private var windows: [NSWindow] = []
    private var startPoint: CGPoint?
    private var selected = CGRect.zero
    private var keyMonitor: Any?
    private var completion: ((CGRect?) -> Void)?
    func select(_ completion: @escaping (CGRect?) -> Void) {
        finish(nil); self.completion = completion
        for screen in NSScreen.screens {
            let window = SelectionOverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver; window.backgroundColor = .clear; window.isOpaque = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; window.isReleasedWhenClosed = false
            let view = SelectionOverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.owner = self; window.contentView = view; windows.append(window)
            window.makeKeyAndOrderFront(nil)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.finish(nil); return nil }; return event
        }
        NSCursor.crosshair.push()
    }
    func begin() { startPoint = NSEvent.mouseLocation; update() }
    func update() {
        guard let startPoint else { return }
        selected = ScreenCoordinates.selection(from: startPoint, to: NSEvent.mouseLocation)
        for window in windows { window.contentView?.needsDisplay = true }
    }
    func end() { update(); finish(selected.width >= 6 && selected.height >= 6 ? selected : nil) }
    func selection(in window: NSWindow) -> CGRect { selected.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY) }
    private func finish(_ rect: CGRect?) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }; keyMonitor = nil
        if !windows.isEmpty { NSCursor.pop() }
        windows.forEach { $0.orderOut(nil) }; windows = []; startPoint = nil; selected = .zero
        let callback = completion; completion = nil; callback?(rect)
    }
    func capture(_ appKitRect: CGRect) async throws -> CGImage {
        guard let primary = NSScreen.screens.first else { throw AppFailure("没有可用屏幕") }
        let config = SCScreenshotConfiguration()
        config.showsCursor = false; config.dynamicRange = .sdr; config.fileURL = nil
        let rect = ScreenCoordinates.captureRect(appKitRect, primaryFrame: primary.frame)
        let output = try await SCScreenshotManager.captureScreenshot(rect: rect, configuration: config)
        guard let image = output.sdrImage else { throw AppFailure("截图未返回图片") }
        return image
    }
}
@MainActor final class SelectionOverlayView: NSView {
    weak var owner: ScreenshotSelection?
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) { owner?.begin() }
    override func mouseDragged(with event: NSEvent) { owner?.update() }
    override func mouseUp(with event: NSEvent) { owner?.end() }
    override func draw(_ dirtyRect: NSRect) {
        Theme.inkLight.withAlphaComponent(Theme.captureDimOpacity).setFill(); bounds.fill()
        if let window, let rect = owner?.selection(in: window), !rect.isEmpty {
            NSColor.clear.setFill(); rect.fill(using: .copy)
            Theme.paperLight.setStroke(); let path = NSBezierPath(rect: rect); path.lineWidth = Theme.border; path.stroke()
        }
        let text = "拖动选择翻译区域 · Esc 取消"
        text.draw(at: NSPoint(x: 30, y: bounds.height - 60), withAttributes: [.font: NSFont.systemFont(ofSize: Theme.captureHint, weight: .medium), .foregroundColor: Theme.paperLight])
    }
}
