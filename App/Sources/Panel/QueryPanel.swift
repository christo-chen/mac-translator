import AppKit
import SwiftUI

final class FloatingQueryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var dismissed: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command,.shift,.option,.control])
        if modifiers == .command,event.charactersIgnoringModifiers?.lowercased() == "c",
           firstResponder?.tryToPerform(#selector(NSText.copy(_:)),with: self) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) { dismissed?() }
}
struct MenuPanelAnchor { let rect: CGRect; let screen: PanelScreen }
@MainActor final class QueryPanelController: NSObject,NSWindowDelegate {
    let window: FloatingQueryPanel
    let model: QueryModel
    private let preferences: PanelPreferences
    private let kind: QueryPanelKind
    private let presentation = PanelPresentation()
    private let overview: PanelOverview
    var anchor: () -> MenuPanelAnchor? = { nil }
    var ignoredOutsideWindow: () -> NSWindow? = { nil }
    var ignoresOutsideClick: (CGPoint) -> Bool = { _ in false }
    var onHide: (() -> Void)?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var lastMouse = CGPoint.zero
    private var measuredHeight: CGFloat = 260
    init(model: QueryModel,preferences: PanelPreferences,kind: QueryPanelKind,actions: PanelActions = PanelActions(),overview: PanelOverview? = nil,updates: UpdateModel? = nil) {
        self.model = model; self.preferences = preferences; self.kind = kind; self.overview = overview ?? PanelOverview()
        window = FloatingQueryPanel(contentRect: CGRect(x: 0,y: 0,width: PanelGeometry.width,height: 260),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        super.init()
        #if DEBUG
        window.setAccessibilityIdentifier(kind == .menu ? "panel.menu" : "panel.result")
        #endif
        window.level = .floating; window.isFloatingPanel = true; window.isReleasedWhenClosed = false; window.hidesOnDeactivate = false
        window.isOpaque = true; window.backgroundColor = Theme.paperNS; window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]; window.delegate = self
        window.dismissed = { [weak self] in self?.escape() }
        let content = QueryView(model: model,preferences: preferences,presentation: presentation,overview: self.overview,updates: updates ?? .disabled(),kind: kind,actions: actions,hide: { [weak self] in self?.hide() },resized: { [weak self] height in self?.resize(height) })
        #if DEBUG
        let view = FirstMouseHostingView(rootView: content.environment(\.expandedDiagnosticSections,model.expandedDiagnosticSections))
        #else
        let view = FirstMouseHostingView(rootView: content)
        #endif
        view.sizingOptions = [] // Geometry preferences own the window size; avoid competing intrinsic constraints.
        view.wantsLayer = true; view.layer?.cornerRadius = Theme.radius; view.layer?.masksToBounds = true
        window.contentView = view
        model.rendered = { [weak self] in self?.window.contentView?.layoutSubtreeIfNeeded(); self?.window.displayIfNeeded() }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown,.rightMouseDown]) { [weak self] event in
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            Task { @MainActor in self?.outsideMouseDown(at: point) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown,.rightMouseDown,.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.window === self.window && PanelInputRouting.shouldHandleEscape(keyCode: event.keyCode,in: self.window) { self.escape(); return nil }
                return event
            }
            if event.window !== self.window && event.window !== self.ignoredOutsideWindow() {
                self.outsideMouseDown(at: event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow)
            }
            return event
        }
    }
    func toggle(started: UInt64? = nil) { window.isVisible ? hide() : show(started: started) }
    func show(nearMouse: Bool = false,point: CGPoint? = nil,started: UInt64? = nil) {
        let start = started ?? Performance.now()
        lastMouse = point ?? NSEvent.mouseLocation
        position()
        overview.refresh()
        model.shown(); window.makeKeyAndOrderFront(nil); model.focusRequest += 1
        window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        Performance.shared.record(.panel,since: start)
    }
    private func position() {
        let provided = kind == .menu ? anchor() : nil
        let fallback = NSScreen.screens.first(where: { $0.frame.contains(lastMouse) }) ?? NSScreen.main
        guard let geometry = provided?.screen ?? fallback.map({ PanelScreen(frame: $0.frame,visibleFrame: $0.visibleFrame) }) else { return }
        let maxHeight = min(PanelGeometry.maximumHeight,max(80,geometry.visibleFrame.height-16))
        if presentation.maxHeight != maxHeight { presentation.maxHeight = maxHeight }
        let size = CGSize(width: PanelGeometry.width,height: min(measuredHeight,maxHeight))
        let frame = kind == .menu ? PanelGeometry.menu(size: size,anchor: provided?.rect,screen: geometry) : PanelGeometry.floating(size: size,mouse: lastMouse,screen: geometry)
        window.setFrame(frame,display: window.isVisible)
    }
    private func resize(_ height: CGFloat) {
        guard height.isFinite,height > 0,abs(measuredHeight-ceil(height))>0.5 else { return }
        measuredHeight = ceil(height)
        DispatchQueue.main.async { [weak self] in self?.position() }
    }
    func hide() {
        guard window.isVisible else { return }
        model.hide(); window.orderOut(nil); onHide?()
    }
    private func escape() { if !model.back() { hide() } }
    private func outsideClick() { if !preferences.values.pinned { hide() } }
    func outsideMouseDown(at point: CGPoint) { if !ignoresOutsideClick(point) { outsideClick() } }
    func resignKey(mouseClickPoint: CGPoint?) {
        if let point = mouseClickPoint,ignoresOutsideClick(point) { return }
        outsideClick()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { hide(); return false }
    func windowDidResignKey(_ notification: Notification) {
        let point: CGPoint?
        if let event = NSApplication.shared.currentEvent,[.leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp].contains(event.type) {
            point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
        } else { point = NSEvent.pressedMouseButtons & 3 != 0 ? NSEvent.mouseLocation : nil }
        resignKey(mouseClickPoint: point)
    }
}
