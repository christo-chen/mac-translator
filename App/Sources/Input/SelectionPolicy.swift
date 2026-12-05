import Foundation
import AppKit

struct SelectionObservation: Equatable {
    var enabled = true
    var permissionGranted = true
    var ownApplication = false
    var dragDistance: Double = 0
    var clickCount = 1
    var selectedText: String? = nil
    var role: String? = nil
    var ancestorRoles: [String] = []
    var secure = false
    var fileSurface = false
    var windowChrome = false
}
enum SelectionIconDecision: Equatable { case hidden, selectedText(String), candidate }
enum SelectionIconDismissal: Equatable { case timeout, outsideClick, typing, disabled, permissionLost, ownApplication, clicked }
enum SelectionPolicy {
    static func selectedText(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
    static let lifetime: TimeInterval = 3
    static let minimumDrag: Double = 4 // AppKit points; a plain click or small jitter is ignored.
    static func decide(_ observation: SelectionObservation) -> SelectionIconDecision {
        guard observation.enabled, observation.permissionGranted, !observation.ownApplication, !observation.secure,
              observation.clickCount >= 2 || observation.dragDistance > minimumDrag else { return .hidden }
        if let text = observation.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return .selectedText(text) }
        guard !observation.fileSurface, !observation.windowChrome, let role = observation.role else { return .hidden }
        // SDK AX roles, including the macOS 26+ NSAccessibilityWebAreaRole.
        let allowed: Set<String> = [NSAccessibility.Role.textField.rawValue,NSAccessibility.Role.textArea.rawValue,NSAccessibility.Role.staticText.rawValue,NSAccessibility.Role.webAreaRole.rawValue]
        let blocked: Set<String> = ["AXToolbar", "AXList", "AXOutline", "AXTable", "AXBrowser", "AXImage", "AXButton", "AXMenu", "AXMenuBar", "AXRow", "AXCell"]
        guard allowed.contains(role), !observation.ancestorRoles.contains(where: blocked.contains) else { return .hidden }
        return .candidate
    }
    static func remainsVisible(elapsed: TimeInterval, event: SelectionIconDismissal? = nil) -> Bool {
        event == nil && elapsed >= 0 && elapsed < lifetime
    }
    static func copiedText(beforeChange: Int, afterChange: Int, text: String?) -> String? {
        guard beforeChange != afterChange, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
