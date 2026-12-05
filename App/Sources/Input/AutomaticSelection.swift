#if !APP_STORE
import AppKit
import ApplicationServices
import Combine

private final class SelectionIconPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
private final class SelectionIconButton: NSButton {
    private var hovered = false
    private var area: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds,options: [.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner: self,userInfo: nil)
        addTrackingArea(next); area = next
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let inverse = hovered && !isHighlighted
        (inverse ? Theme.inkNS : Theme.accentNS).setFill(); bounds.fill()
        Theme.inkNS.setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: Theme.border/2,dy: Theme.border/2)); border.lineWidth = Theme.border; border.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: Theme.body,weight: .bold),.foregroundColor: inverse ? Theme.paperNS : Theme.inkLight]
        let size = title.size(withAttributes: attributes)
        title.draw(at: CGPoint(x: (bounds.width-size.width)/2,y: (bounds.height-size.height)/2),withAttributes: attributes)
    }
}
@MainActor final class AutomaticSelection: NSObject {
    private struct Context { let pid: pid_t; let point: CGPoint; let text: String?; let candidate: Bool }
    private let preferences: PanelPreferences
    private let reader: SelectionReader
    private let deliver: (String,CGPoint) -> Void
    private let permissionLost: () -> Void
    private let icon: SelectionIconPanel
    private var context: Context?
    private var appeared: TimeInterval = 0
    private var start: CGPoint?
    private var maxDrag: Double = 0
    private var generation = UUID()
    private var inspection: Task<Void,Never>?
    private var timeout: Task<Void,Never>?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var subscription: AnyCancellable?
    private var activation: NSObjectProtocol?
    init(preferences: PanelPreferences, reader: SelectionReader, deliver: @escaping (String,CGPoint) -> Void, permissionLost: @escaping () -> Void) {
        self.preferences = preferences; self.reader = reader; self.deliver = deliver; self.permissionLost = permissionLost
        icon = SelectionIconPanel(contentRect: CGRect(x: 0,y: 0,width: Theme.selectionSize,height: Theme.selectionSize),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        super.init()
        icon.isReleasedWhenClosed = false; icon.isFloatingPanel = true; icon.level = .popUpMenu
        icon.hidesOnDeactivate = false; icon.backgroundColor = Theme.accentNS; icon.isOpaque = true; icon.hasShadow = false
        icon.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        let button = SelectionIconButton(title: "译",target: self,action: #selector(clicked))
        button.frame = CGRect(x: 0,y: 0,width: Theme.selectionSize,height: Theme.selectionSize); button.bezelStyle = .regularSquare
        button.font = .monospacedSystemFont(ofSize: Theme.body,weight: .bold); button.toolTip = "翻译选中文字"
        button.wantsLayer = true; button.layer?.cornerRadius = Theme.radius; button.layer?.masksToBounds = true
        icon.contentView = button
        subscription = preferences.$values.sink { [weak self] values in Task { @MainActor in self?.update(enabled: values.selectionEnabled) } }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,object: nil,queue: .main) { [weak self] _ in Task { @MainActor in self?.dismiss(); self?.prepareFrontmost() } }
    }
    private var prepared = Set<pid_t>()
    /// Ask the frontmost app (once per process) to expose its accessibility tree; see
    /// SelectionAccessibility.prepare. Done on activation so the tree is ready before the user selects.
    private func prepareFrontmost() {
        guard preferences.values.selectionEnabled, AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !prepared.contains(app.processIdentifier) else { return }
        prepared.insert(app.processIdentifier)
        SelectionAccessibility.prepare(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier)
    }
    private func update(enabled: Bool) {
        if !enabled { stop(); return }
        guard AXIsProcessTrusted() else { stop(); preferences.setSelection(false,permissionGranted: false); permissionLost(); return }
        prepareFrontmost()
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown,.leftMouseDragged,.leftMouseUp,.rightMouseDown,.keyDown]) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown,.rightMouseDown,.keyDown]) { [weak self] event in
            if event.window !== self?.icon { self?.dismiss(event.type == .keyDown ? .typing : .ownApplication) }; return event
        }
    }
    private func stop() {
        dismiss(.disabled); start = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
    }
    func dismiss(_ event: SelectionIconDismissal = .outsideClick) {
        guard !SelectionPolicy.remainsVisible(elapsed: ProcessInfo.processInfo.systemUptime-appeared,event: event) else { return }
        generation = UUID(); inspection?.cancel(); timeout?.cancel(); context = nil; icon.orderOut(nil)
    }
    private func point(_ event: NSEvent) -> CGPoint {
        if let location = event.cgEvent?.location, let primary = NSScreen.screens.first { return CGPoint(x: location.x,y: primary.frame.maxY-location.y) }
        return NSEvent.mouseLocation
    }
    private func handle(_ event: NSEvent) {
        guard preferences.values.selectionEnabled else { return }
        guard AXIsProcessTrusted() else { update(enabled: true); return }
        let location = point(event)
        switch event.type {
        case .leftMouseDown: dismiss(); start = location; maxDrag = 0
        case .leftMouseDragged:
            if let start { maxDrag = max(maxDrag,hypot(location.x-start.x,location.y-start.y)) }
        case .leftMouseUp:
            guard let start else { return }; self.start = nil
            maxDrag = max(maxDrag,hypot(location.x-start.x,location.y-start.y))
            inspect(at: location,drag: maxDrag,clicks: event.clickCount)
        case .rightMouseDown: dismiss(.outsideClick); start = nil
        case .keyDown: dismiss(.typing); start = nil
        default: break
        }
    }
    private func inspect(at point: CGPoint, drag: Double, clicks: Int) {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              drag > SelectionPolicy.minimumDrag || clicks >= 2, let primary = NSScreen.screens.first else { return }
        var facts = SelectionObservation(); facts.dragDistance = drag; facts.clickCount = clicks
        facts.fileSurface = app.bundleIdentifier == "com.apple.finder"
        let ticket = generation, pid = app.processIdentifier
        prepareFrontmost()
        inspection = Task {
            do { try await Task.sleep(nanoseconds: 80_000_000) } catch { return }
            let result = await SelectionAccessibility.inspect(pid: pid,axPoint: CGPoint(x: point.x,y: primary.frame.maxY-point.y),facts: facts)
            guard !Task.isCancelled, ticket == generation, preferences.values.selectionEnabled else { return }
            guard AXIsProcessTrusted() else { update(enabled: true); return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == result.pid else { return }
            switch SelectionPolicy.decide(result.observation) {
            case .hidden: return
            case .selectedText(let text): show(Context(pid: result.pid,point: point,text: text,candidate: false))
            case .candidate: show(Context(pid: result.pid,point: point,text: nil,candidate: true))
            }
        }
    }
    private func show(_ value: Context) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(value.point) }) ?? NSScreen.main else { return }
        context = value; appeared = ProcessInfo.processInfo.systemUptime
        let frame = PanelGeometry.floating(size: CGSize(width: Theme.selectionSize,height: Theme.selectionSize),mouse: value.point,screen: PanelScreen(frame: screen.frame,visibleFrame: screen.visibleFrame))
        icon.setFrame(frame,display: true); icon.orderFrontRegardless()
        timeout?.cancel(); let ticket = generation
        timeout = Task {
            do { try await Task.sleep(nanoseconds: UInt64(SelectionPolicy.lifetime*1e9)) } catch { return }
            if ticket == generation && !SelectionPolicy.remainsVisible(elapsed: ProcessInfo.processInfo.systemUptime-appeared) { dismiss(.timeout) }
        }
    }
    @objc private func clicked() {
        guard let value = context,SelectionPolicy.remainsVisible(elapsed: ProcessInfo.processInfo.systemUptime-appeared) else { dismiss(.timeout); return }; dismiss(.clicked)
        Task {
            guard AXIsProcessTrusted() else { update(enabled: true); return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == value.pid else { return }
            if let text = value.text { deliver(text,value.point); return }
            do {
                if let text = try await reader.readIfSelected(pid: value.pid,candidate: value.candidate) { deliver(text,value.point) }
                // Missing text or unchanged clipboard is intentionally silent.
            } catch { if !AXIsProcessTrusted() { update(enabled: true) } }
        }
    }
}
#endif
