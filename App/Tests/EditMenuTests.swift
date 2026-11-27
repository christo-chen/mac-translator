import XCTest
import AppKit

private final class EditingCommandReceiver: NSView {
    override var acceptsFirstResponder: Bool { true }
    var actions: [String] = []
    @objc func copy(_ sender: Any?) { actions.append("copy:") }
    @objc func cut(_ sender: Any?) { actions.append("cut:") }
    @objc func paste(_ sender: Any?) { actions.append("paste:") }
    override func selectAll(_ sender: Any?) { actions.append("selectAll:") }
    @objc func undo(_ sender: Any?) { actions.append("undo:") }
    @objc func redo(_ sender: Any?) { actions.append("redo:") }
}
@MainActor final class EditMenuTests: XCTestCase {
    private let commands: [(String, UInt16, NSEvent.ModifierFlags, String)] = [
        ("v",9,.command,"paste:"),("c",8,.command,"copy:"),("x",7,.command,"cut:"),
        ("a",0,.command,"selectAll:"),("z",6,.command,"undo:"),("Z",6,[.command,.shift],"redo:")
    ]
    private func event(_ command: (String,UInt16,NSEvent.ModifierFlags,String)) throws -> NSEvent {
        let characters = command.2.contains(.shift) ? command.0.uppercased() : command.0
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown,location: .zero,modifierFlags: command.2,timestamp: 0,windowNumber: 0,context: nil,characters: characters,charactersIgnoringModifiers: characters,isARepeat: false,keyCode: command.1))
    }
    func testAllSixCommandsUseStandardKeysAndFirstResponderTargets() throws {
        let menu = StandardEditMenu.makeMainMenu()
        let edit = try XCTUnwrap(menu.items.last?.submenu)
        XCTAssertEqual(edit.items.count,6)
        for command in commands {
            let item = try XCTUnwrap(edit.items.first { $0.action == Selector(command.3) })
            XCTAssertEqual(item.keyEquivalent,command.0); XCTAssertEqual(item.keyEquivalentModifierMask,command.2)
            XCTAssertNil(item.target) // Never bind editing to AppDelegate or to a fixed input field.
        }
    }
    private func verifyCommands(in window: NSWindow) throws {
        _ = NSApplication.shared
        let receiver = EditingCommandReceiver(frame: CGRect(x: 0,y: 0,width: 100,height: 40))
        window.contentView = receiver
        XCTAssertTrue(window.makeFirstResponder(receiver))
        let menu = StandardEditMenu.makeMainMenu(), edit = try XCTUnwrap(menu.items.last?.submenu)
        // A hostless XCTest has no OS key window. Supply that window's real first responder
        // explicitly to exercise NSMenu key matching without activating or showing any UI.
        for item in edit.items { item.target = window.firstResponder }
        for command in commands {
            edit.update(); XCTAssertTrue(menu.performKeyEquivalent(with: try event(command)))
            XCTAssertEqual(receiver.actions.last,command.3)
        }
        XCTAssertEqual(receiver.actions.count,6)
        window.makeFirstResponder(nil); window.contentView = nil
    }
    func testMenuBarPanelCommandRouting() throws {
        try verifyCommands(in: NSPanel(contentRect: CGRect(x: 0,y: 0,width: 360,height: 260),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false))
    }
    func testResultFloatingPanelCommandRouting() throws {
        try verifyCommands(in: NSPanel(contentRect: CGRect(x: 0,y: 0,width: 360,height: 400),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false))
    }
    func testMainWindowCommandRouting() throws {
        try verifyCommands(in: NSWindow(contentRect: CGRect(x: 0,y: 0,width: 820,height: 650),styleMask: [.titled,.resizable],backing: .buffered,defer: false))
    }
    func testSettingsWindowCommandRouting() throws {
        try verifyCommands(in: NSWindow(contentRect: CGRect(x: 0,y: 0,width: 520,height: 520),styleMask: [.titled,.closable],backing: .buffered,defer: false))
    }
    func testTextAndSecureFieldsHaveNativeEditableUndoEnabledFieldEditors() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 300,height: 200),styleMask: .titled,backing: .buffered,defer: false)
        for field in [NSTextField(frame: CGRect(x: 0,y: 0,width: 280,height: 25)),NSSecureTextField(frame: CGRect(x: 0,y: 40,width: 280,height: 25))] {
            window.contentView?.addSubview(field); XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            XCTAssertTrue(editor.isEditable); XCTAssertTrue(editor.allowsUndo)
            for action in [#selector(NSText.copy(_:)),#selector(NSText.cut(_:)),#selector(NSText.paste(_:)),#selector(NSText.selectAll(_:))] { XCTAssertTrue(editor.responds(to: action)) }
            window.makeFirstResponder(nil)
        }
    }
    func testNativeInputEditingAndUndoWithClipboardService() throws {
        _ = NSApplication.shared
        let clipboard = SystemSelectionClipboard(), snapshot = clipboard.snapshot()
        let board = NSPasteboard.general
        guard board.changeCount >= 0 else { throw XCTSkip("当前测试进程无法连接系统剪贴板服务") }
        defer { clipboard.restore(snapshot) }
        board.clearContents()
        guard board.setString("editing fixture",forType: .string),board.string(forType: .string) == "editing fixture" else {
            throw XCTSkip("当前测试进程无法连接系统剪贴板服务，真实粘贴集成测试不能执行")
        }
        let window = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 300,height: 200),styleMask: .titled,backing: .buffered,defer: false)
        let field = NSTextField(frame: CGRect(x: 0,y: 0,width: 280,height: 25))
        window.contentView?.addSubview(field); XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let manager = try XCTUnwrap(editor.undoManager)
        manager.groupsByEvent = false // Synthetic commands have no AppKit event-loop grouping boundary.
        manager.beginUndoGrouping()
        editor.paste(nil); editor.breakUndoCoalescing(); manager.endUndoGrouping()
        XCTAssertTrue(editor.string == "editing fixture","编辑内容与测试文本不符")
        editor.breakUndoCoalescing(); editor.selectAll(nil); editor.copy(nil)
        XCTAssertTrue(board.string(forType: .string) == "editing fixture","复制内容与测试文本不符")
        manager.removeAllActions(); manager.beginUndoGrouping()
        editor.cut(nil); editor.breakUndoCoalescing(); manager.endUndoGrouping()
        XCTAssertTrue(editor.string.isEmpty,"编辑框应为空"); XCTAssertTrue(manager.canUndo)
        manager.undo(); XCTAssertTrue(editor.string == "editing fixture","编辑内容与测试文本不符")
        manager.redo(); XCTAssertTrue(editor.string.isEmpty,"编辑框应为空")
        window.makeFirstResponder(nil)
    }
}
