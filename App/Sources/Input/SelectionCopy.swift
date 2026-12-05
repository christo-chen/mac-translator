import AppKit

struct ClipboardItemValue: Equatable {
    let type: String
    let data: Data
}
struct ClipboardSnapshot: Equatable {
    var items: [[ClipboardItemValue]]
}
@MainActor protocol SelectionClipboard {
    var changeCount: Int { get }
    var string: String? { get }
    func snapshot() -> ClipboardSnapshot
    func restore(_ snapshot: ClipboardSnapshot)
}
@MainActor struct SystemSelectionClipboard: SelectionClipboard {
    let pasteboard = NSPasteboard.general
    var changeCount: Int { pasteboard.changeCount }
    var string: String? { pasteboard.string(forType: .string) }
    func snapshot() -> ClipboardSnapshot {
        ClipboardSnapshot(items: (pasteboard.pasteboardItems ?? []).map { item in
            item.types.sorted { $0.rawValue < $1.rawValue }.compactMap { type in item.data(forType: type).map { ClipboardItemValue(type: type.rawValue,data: $0) } }
        })
    }
    func restore(_ snapshot: ClipboardSnapshot) {
        pasteboard.clearContents()
        let items = snapshot.items.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem(); for value in values { item.setData(value.data,forType: NSPasteboard.PasteboardType(value.type)) }; return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
#if !APP_STORE
@MainActor enum SelectionCopy {
    static func read(clipboard: SelectionClipboard, requireChangedContents: Bool, sendCopy: () throws -> Void, wait: () async -> Void = { try? await Task.sleep(nanoseconds: 25_000_000) }) async throws -> String? {
        let original = clipboard.snapshot(), before = clipboard.changeCount
        var copiedChange: Int?
        defer { if let copiedChange, clipboard.changeCount == copiedChange { clipboard.restore(original) } }
        try sendCopy()
        for _ in 0..<20 {
            await wait()
            let after = clipboard.changeCount
            if after != before {
                copiedChange = after
                if requireChangedContents && clipboard.snapshot() == original { return nil }
                return SelectionPolicy.copiedText(beforeChange: before,afterChange: after,text: clipboard.string)
            }
        }
        return nil // No copy occurred: clipboard is already unchanged, and the icon silently closes.
    }
}
#endif
