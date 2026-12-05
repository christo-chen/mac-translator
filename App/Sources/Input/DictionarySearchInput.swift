#if !APP_STORE
import CoreGraphics
import Carbon
import Foundation

struct DictionarySearchKey: Equatable {
    let code: CGKeyCode,down: Bool
    var command = false
    var unicode = ""
    func event() throws -> CGEvent {
        guard let event = CGEvent(keyboardEventSource: nil,virtualKey: code,keyDown: down) else { throw DictionarySettingsFailure.input }
        event.flags = command ? .maskCommand : []
        if !unicode.isEmpty {
            let units = Array(unicode.utf16)
            event.keyboardSetUnicodeString(stringLength: units.count,unicodeString: units)
        }
        return event
    }
}
enum DictionarySearchInput {
    static func keys(_ search: String) -> [DictionarySearchKey] {
        var keys = [DictionarySearchKey(code: CGKeyCode(kVK_ANSI_A),down: true,command: true),DictionarySearchKey(code: CGKeyCode(kVK_ANSI_A),down: false,command: true)]
        for character in search {
            keys += [DictionarySearchKey(code: 0,down: true,unicode: String(character)),DictionarySearchKey(code: 0,down: false,unicode: String(character))]
        }
        return keys+[DictionarySearchKey(code: CGKeyCode(kVK_Return),down: true),DictionarySearchKey(code: CGKeyCode(kVK_Return),down: false)]
    }
    /// There is deliberately no global event-tap posting fallback.
    static func send(_ search: String,pid: Int32,validate: () throws -> Void,post: (CGEvent,Int32) throws -> Void) throws {
        guard pid > 0 else { throw DictionarySettingsFailure.input }
        for key in keys(search) { try validate();try post(key.event(),pid) }
    }
}
struct DictionarySearchSnapshot: Equatable,Sendable {
    let query: String,rows: [String]
    var complete = true
    func matches(_ search: String) -> Bool {
        complete && !rows.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(search) == .orderedSame && rows.allSatisfy { $0.localizedCaseInsensitiveContains(search) }
    }
    func confirms(_ search: String,after before: Self) -> Bool {
        // An unchanged full list containing one Oxford entry is not a filter.
        // Repeating a search that is already filtered is safe and idempotent.
        matches(search) && (rows != before.rows || before.matches(search))
    }
}
#endif
