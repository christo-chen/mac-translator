import Carbon
import Foundation

enum Shortcut {
    static let panel: UInt32 = UInt32(kVK_ANSI_Z)
    static let selection: UInt32 = UInt32(kVK_ANSI_X)
    static let screenshot: UInt32 = UInt32(kVK_ANSI_S)
    static let liveCaption: UInt32 = UInt32(kVK_ANSI_T)
    static let modifiers = UInt32(optionKey)
    static let labels = BuildCapabilities.shortcutSelection ? "查询面板 Option+Z · 划词 Option+X · 截图 Option+S · 同传 Option+T · 发音 Command+Shift+P" : "查询面板 Option+Z · 截图 Option+S · 同传 Option+T · 发音 Command+Shift+P"
}
final class GlobalHotKeys {
    private var references: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    var action: ((UInt32) -> Void)?
    func register() throws {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            let code = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            if code == noErr { Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue().action?(hotKey.id) }
            return code
        }, 1, &spec, context, &handler)
        guard installed == noErr else { throw AppFailure("快捷键事件监听注册失败（\(installed)）") }
        for (index, key) in [Shortcut.panel, Shortcut.selection, Shortcut.screenshot, Shortcut.liveCaption].enumerated() {
            if key == Shortcut.selection && !BuildCapabilities.shortcutSelection { continue }
            var reference: EventHotKeyRef?
            let code = RegisterEventHotKey(key, Shortcut.modifiers, EventHotKeyID(signature: 0x4D54524E, id: UInt32(index + 1)), GetApplicationEventTarget(), 0, &reference)
            guard code == noErr, let reference else { throw AppFailure("快捷键注册失败（\(code)），可能已被其他 App 占用") }
            references.append(reference)
        }
    }
    deinit { references.forEach { UnregisterEventHotKey($0) }; if let handler { RemoveEventHandler(handler) } }
}
