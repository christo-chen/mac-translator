import AppKit
import ApplicationServices
import Carbon

@MainActor final class SelectionReader {
    static let privacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    private var reading = false
    func read(pid: pid_t?) async throws -> String {
        guard let text = try await readIfSelected(pid: pid, candidate: false) else { throw AppFailure("未读到选中文字。请重新选择文本后按 Option+X。") }
        return text
    }
    // Only called by explicit Option+X or an icon click. Passive inspection lives in SelectionAccessibility.
    func readIfSelected(pid: pid_t?, candidate: Bool) async throws -> String? {
        guard AXIsProcessTrusted() else { throw AppFailure("需要辅助功能权限，才能读取选中文字。请在系统设置中允许 Mac Translator。") }
        guard !reading else { return nil }; reading = true; defer { reading = false }
        let started = Performance.now()
        if let text = await SelectionAccessibility.selectedText(pid: pid), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Performance.shared.record(.selection,since: started); return text
        }
        // Finish this short clipboard transaction even if the caller is cancelled, so restoration always runs.
        let copied = try await Task { @MainActor in
            try await SelectionCopy.read(clipboard: SystemSelectionClipboard(), requireChangedContents: candidate) {
                guard let down = CGEvent(keyboardEventSource: nil,virtualKey: CGKeyCode(kVK_ANSI_C),keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil,virtualKey: CGKeyCode(kVK_ANSI_C),keyDown: false) else { throw AppFailure("无法模拟复制") }
                down.flags = .maskCommand; up.flags = .maskCommand
                if let pid { down.postToPid(pid); up.postToPid(pid) } else { down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap) }
            }
        }.value
        if copied != nil { Performance.shared.record(.selection,since: started) }
        return copied
    }
}
