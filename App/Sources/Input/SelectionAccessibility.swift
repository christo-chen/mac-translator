#if !APP_STORE
import AppKit
import ApplicationServices

struct AXSelectionResult {
    let observation: SelectionObservation
    let pid: pid_t
}
enum SelectionAccessibility {
    private static let chromiumBrowsers: Set<String> = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
    /// Chromium browsers and Electron apps only build their accessibility tree after an assistive
    /// app asks for it. Without this, neither the selected text nor the web-content role can be
    /// read there, so the automatic selection icon never appears. Setting the flags is harmless
    /// for apps that do not support them (the call just returns an error).
    static func prepare(pid: pid_t, bundleIdentifier: String?) {
        Task.detached {
            let app = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(app, 0.25)
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            if let bundleIdentifier, chromiumBrowsers.contains(bundleIdentifier) {
                _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }
    }
    static func selectedText(pid: pid_t?) async -> String? {
        await Task.detached {
            let app = pid.map { AXUIElementCreateApplication($0) } ?? AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(app, 0.25)
            guard let focused = element(app, kAXFocusedUIElementAttribute as CFString) else { return nil }
            return text(focused, kAXSelectedTextAttribute as CFString)
        }.value
    }
    static func inspect(pid: pid_t, axPoint: CGPoint, facts: SelectionObservation) async -> AXSelectionResult {
        await Task.detached {
            var facts = facts
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.25)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(axPoint.x), Float(axPoint.y), &hit) == .success, let hit else {
                // Selection may still be readable from the application's focused element.
                let app = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(app, 0.25)
                if let focused = element(app, kAXFocusedUIElementAttribute as CFString) {
                    facts.selectedText = text(focused, kAXSelectedTextAttribute as CFString)
                    facts.secure = text(focused,kAXSubroleAttribute as CFString) == (kAXSecureTextFieldSubrole as String)
                }
                return AXSelectionResult(observation: facts, pid: pid)
            }
            AXUIElementSetMessagingTimeout(hit,0.25)
            var hitPID: pid_t = pid; AXUIElementGetPid(hit, &hitPID)
            facts.ownApplication = hitPID == ProcessInfo.processInfo.processIdentifier
            facts.role = text(hit, kAXRoleAttribute as CFString)
            var lineage: [AXUIElement] = []
            var current: AXUIElement? = hit
            for _ in 0..<8 {
                guard let item = current else { break }; lineage.append(item)
                if let role = text(item, kAXRoleAttribute as CFString), lineage.count > 1 { facts.ancestorRoles.append(role) }
                if text(item, kAXSubroleAttribute as CFString) == (kAXSecureTextFieldSubrole as String) { facts.secure = true }
                if text(item, kAXFilenameAttribute as CFString) != nil { facts.fileSurface = true }
                if facts.selectedText?.isEmpty != false { facts.selectedText = text(item, kAXSelectedTextAttribute as CFString) }
                current = element(item, kAXParentAttribute as CFString)
            }
            if let window = element(hit, kAXWindowAttribute as CFString) {
                if let title = element(window, kAXTitleUIElementAttribute as CFString), lineage.contains(where: { CFEqual($0,title) }) { facts.windowChrome = true }
                // Conservative fallback for custom title bars without an AX title element.
                var position: CFTypeRef?, size: CFTypeRef?
                if AXUIElementCopyAttributeValue(window,kAXPositionAttribute as CFString,&position) == .success,
                   AXUIElementCopyAttributeValue(window,kAXSizeAttribute as CFString,&size) == .success,
                   let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() {
                    var origin = CGPoint.zero, dimensions = CGSize.zero
                    if AXValueGetValue(unsafeBitCast(position,to: AXValue.self),.cgPoint,&origin), AXValueGetValue(unsafeBitCast(size,to: AXValue.self),.cgSize,&dimensions), axPoint.y < origin.y + 28 { facts.windowChrome = true }
                }
            }
            let app = AXUIElementCreateApplication(hitPID); AXUIElementSetMessagingTimeout(app, 0.25)
            if facts.selectedText?.isEmpty != false, SelectionPolicy.decide(facts) == .candidate, let focused = element(app, kAXFocusedUIElementAttribute as CFString) {
                facts.selectedText = text(focused, kAXSelectedTextAttribute as CFString)
                if text(focused, kAXSubroleAttribute as CFString) == (kAXSecureTextFieldSubrole as String) { facts.secure = true }
            }
            return AXSelectionResult(observation: facts, pid: hitPID)
        }.value
    }
    private static func text(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,attribute,&value) == .success else { return nil }; return value as? String
    }
    private static func element(_ object: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(object,attribute,&value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value,to: AXUIElement.self)
    }
}
#endif
