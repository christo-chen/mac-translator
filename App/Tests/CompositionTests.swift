import XCTest
import AppKit

@MainActor final class CompositionTests: XCTestCase {
    func testMarkedTextSurvivesRefreshAndCommandsThenCommitsExactlyOnce() async throws {
        _ = NSApplication.shared
        let model = try DetailTests().query(),view = SearchField(model: model,hide: { XCTFail("组字不应隐藏") })
        let coordinator = view.makeCoordinator(),field = NSTextField(frame: CGRect(x: 0,y: 0,width: 300,height: 30))
        let window = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 360,height: 80),styleMask: .titled,backing: .buffered,defer: false)
        window.contentView?.addSubview(field); field.delegate = coordinator
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        defer { window.makeFirstResponder(nil); model.hide() }
        editor.setMarkedText("zhejiushizheyangde",selectedRange: NSRange(location: 17,length: 0),replacementRange: NSRange(location: NSNotFound,length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(PanelInputRouting.shouldHandleEscape(keyCode: 53,in: window))
        let notice = Notification(name: NSControl.textDidChangeNotification,object: field)
        coordinator.controlTextDidChange(notice)
        let revision = model.queryRevision
        model.status = "模拟查询结果返回"; coordinator.applyExternal(to: field)
        XCTAssertTrue(editor.hasMarkedText()); XCTAssertEqual(editor.string,"zhejiushizheyangde")
        XCTAssertEqual(model.text,""); XCTAssertEqual(model.queryRevision,revision); XCTAssertTrue(model.candidates.isEmpty)
        for command in ["cancelOperation:","insertNewline:","moveUp:","moveDown:","insertText:"] { XCTAssertFalse(coordinator.control(field,textView: editor,doCommandBy: Selector(command))) }
        editor.insertText("这就是这样的",replacementRange: editor.markedRange())
        coordinator.controlTextDidChange(notice); coordinator.controlTextDidChange(notice)
        XCTAssertEqual(model.text,"这就是这样的"); XCTAssertEqual(model.queryRevision,revision+1)
        XCTAssertTrue(PanelInputRouting.shouldHandleEscape(keyCode: 53,in: window))
        coordinator.applyExternal(to: field); XCTAssertEqual(editor.string,"这就是这样的")
    }
    func testExternalReplacementEndsCompositionEvenWhenTextEqualsOldCommittedValue() throws {
        _ = NSApplication.shared
        let model = try DetailTests().query(),view = SearchField(model: model,hide: {})
        let coordinator = view.makeCoordinator(),field = NSTextField(frame: CGRect(x: 0,y: 0,width: 300,height: 30))
        let window = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 360,height: 80),styleMask: .titled,backing: .buffered,defer: false)
        window.contentView?.addSubview(field); field.delegate = coordinator; XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        defer { window.makeFirstResponder(nil); model.hide() }
        editor.setMarkedText("shili",selectedRange: NSRange(location: 5,length: 0),replacementRange: NSRange(location: NSNotFound,length: 0))
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,object: field))
        model.receive("苹果"); coordinator.applyExternal(to: field)
        XCTAssertFalse(editor.hasMarkedText()); XCTAssertEqual(editor.string,"苹果"); XCTAssertEqual(field.stringValue,"苹果")
        editor.setMarkedText("shi",selectedRange: NSRange(location: 3,length: 0),replacementRange: NSRange(location: NSNotFound,length: 0))
        model.text = "苹果"; coordinator.applyExternal(to: field)
        XCTAssertFalse(editor.hasMarkedText()); XCTAssertEqual(editor.string,"苹果")
    }
}
