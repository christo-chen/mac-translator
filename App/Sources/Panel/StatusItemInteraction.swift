import AppKit

/// Both entry paths toggle the same pre-created panel and reuse its outside-click/pin rules.
@MainActor final class StatusItemInteraction: NSObject {
    private let compatibility: MacOSCompatibility
    private let isVisible: () -> Bool
    private let toggle: () -> Void
    private let ended: () -> Void
    private weak var item: NSStatusItem?
    private weak var legacyButton: NSButton?
    private var expandedDelegate: AnyObject?
    init(compatibility: MacOSCompatibility = .current,isVisible: @escaping () -> Bool,toggle: @escaping () -> Void,ended: @escaping () -> Void) {
        self.compatibility = compatibility;self.isVisible = isVisible;self.toggle = toggle;self.ended = ended
    }
    func install(on item: NSStatusItem) {
        self.item = item
        if #available(macOS 27,*),compatibility.usesExpandedStatusInterface {
            let delegate = ExpandedStatusItemDelegate(isVisible: isVisible,toggle: toggle,ended: ended)
            expandedDelegate = delegate;item.expandedInterfaceDelegate = delegate
        } else if let button = item.button { installButtonAction(on: button) }
    }
    func installButtonAction(on button: NSButton) {
        legacyButton = button
        button.target = self;button.action = #selector(buttonClicked(_:));button.sendAction(on: .leftMouseUp)
    }
    func ignoresOutsideClick(at point: CGPoint) -> Bool {
        guard !compatibility.usesExpandedStatusInterface,let button = legacyButton,!button.isHidden,
              let window = button.window,window.isVisible else { return false }
        return window.convertToScreen(button.convert(button.bounds,to: nil)).contains(point)
    }
    @objc private func buttonClicked(_ sender: Any?) { toggle() }
    func cancelExpandedSession() {
        if #available(macOS 27,*),compatibility.usesExpandedStatusInterface { item?.expandedInterfaceSession?.cancel() }
    }
}

@available(macOS 27,*)
@MainActor private final class ExpandedStatusItemDelegate: NSObject,@preconcurrency NSStatusItemExpandedInterfaceDelegate {
    let isVisible: () -> Bool
    let toggle: () -> Void
    let ended: () -> Void
    init(isVisible: @escaping () -> Bool,toggle: @escaping () -> Void,ended: @escaping () -> Void) { self.isVisible = isVisible;self.toggle = toggle;self.ended = ended }
    func statusItem(_ statusItem: NSStatusItem,didBegin expandedInterfaceSession: NSStatusItemExpandedInterfaceSession) {
        let wasVisible = isVisible();toggle()
        if wasVisible { expandedInterfaceSession.cancel() }
    }
    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem,animated: Bool) { ended() }
}
