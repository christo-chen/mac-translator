import XCTest
import Foundation

final class SelectionPolicyTests: XCTestCase {
    func facts() -> SelectionObservation { var facts = SelectionObservation(); facts.dragDistance = 20; return facts }
    func testReadableSelectionDirectAndMissingRoleAllowed() {
        var value = facts(); value.selectedText = " selected text "; value.role = nil
        XCTAssertEqual(SelectionPolicy.decide(value),.selectedText("selected text"))
    }
    func testDisabledPermissionAndOwnApplicationSuppressIcon() {
        var value = facts(); value.selectedText = "selected"
        value.enabled = false; XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
        value.enabled = true; value.permissionGranted = false; XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
        value.permissionGranted = true; value.ownApplication = true; XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
    }
    func testOnlyTextAndWebRolesMayCreateCandidates() {
        for role in ["AXTextField","AXTextArea","AXStaticText","AXWebArea"] {
            var value = facts(); value.role = role; XCTAssertEqual(SelectionPolicy.decide(value),.candidate,role)
        }
    }
    func testWindowToolbarFilesIconsAndDesktopSuppressCandidates() {
        for role in ["AXWindow","AXTitleBar","AXToolbar","AXList","AXOutline","AXTable","AXBrowser","AXImage","AXButton","AXScrollArea","AXUnknown","AXDesktop"] {
            var value = facts(); value.role = role; XCTAssertEqual(SelectionPolicy.decide(value),.hidden,role)
        }
        var value = facts(); value.role = "AXStaticText"; value.fileSurface = true
        XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
        value.fileSurface = false; value.windowChrome = true; XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
        value.windowChrome = false
        for role in ["AXToolbar","AXList","AXOutline","AXTable","AXBrowser","AXImage","AXButton","AXRow"] {
            value.ancestorRoles = [role]; XCTAssertEqual(SelectionPolicy.decide(value),.hidden,role)
        }
    }
    func testUnknownOrMissingElementTypeDoesNotShowCandidate() {
        var value = facts(); value.role = nil; XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
        value.role = "not-a-known-role"; XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
    }
    func testClickJitterAndDoubleClick() {
        var value = facts(); value.role = "AXTextField"; value.selectedText = "stale selection"
        for distance in [0.0,1,3,4] { value.dragDistance = distance; XCTAssertEqual(SelectionPolicy.decide(value),.hidden) }
        value.dragDistance = 5; XCTAssertEqual(SelectionPolicy.decide(value),.selectedText("stale selection"))
        value.dragDistance = 0; value.clickCount = 2; XCTAssertEqual(SelectionPolicy.decide(value),.selectedText("stale selection"))
        value.selectedText = nil; XCTAssertEqual(SelectionPolicy.decide(value),.candidate)
    }
    func testSecureTextExcluded() {
        var value = facts(); value.selectedText = "secret fixture"; value.secure = true
        XCTAssertEqual(SelectionPolicy.decide(value),.hidden)
    }
    func testTimeoutOutsideClickTypingAndOtherDismissals() {
        XCTAssertTrue(SelectionPolicy.remainsVisible(elapsed: 2.99))
        XCTAssertFalse(SelectionPolicy.remainsVisible(elapsed: 3))
        for event: SelectionIconDismissal in [.timeout,.outsideClick,.typing,.disabled,.permissionLost,.ownApplication,.clicked] {
            XCTAssertFalse(SelectionPolicy.remainsVisible(elapsed: 1,event: event))
        }
    }
    func testUnchangedClipboardAndEmptyCopyAreSilentMisses() {
        XCTAssertNil(SelectionPolicy.copiedText(beforeChange: 1,afterChange: 1,text: "old clipboard"))
        XCTAssertNil(SelectionPolicy.copiedText(beforeChange: 1,afterChange: 2,text: nil))
        XCTAssertNil(SelectionPolicy.copiedText(beforeChange: 1,afterChange: 2,text: " \n"))
        XCTAssertEqual(SelectionPolicy.copiedText(beforeChange: 1,afterChange: 2,text: "new selection"),"new selection")
    }
}
#if !APP_STORE
@MainActor private final class FakeSelectionClipboard: SelectionClipboard {
    var changeCount = 10
    var string: String? = "original"
    var value = ClipboardSnapshot(items: [[ClipboardItemValue(type: "text",data: Data("original".utf8)),ClipboardItemValue(type: "rich",data: Data([0,1,255]))]])
    var restored = 0
    func snapshot() -> ClipboardSnapshot { value }
    func restore(_ snapshot: ClipboardSnapshot) { value = snapshot; restored += 1 }
}
@MainActor final class SelectionCopyTests: XCTestCase {
    func testNoChangeReturnsNilAndPreservesClipboard() async throws {
        let clipboard = FakeSelectionClipboard(), original = clipboard.value
        let value = try await SelectionCopy.read(clipboard: clipboard,requireChangedContents: true,sendCopy: {},wait: {})
        XCTAssertNil(value); XCTAssertEqual(clipboard.value,original); XCTAssertEqual(clipboard.restored,0)
    }
    func testSuccessfulCopyRestoresAllTypes() async throws {
        let clipboard = FakeSelectionClipboard(), original = clipboard.value
        let value = try await SelectionCopy.read(clipboard: clipboard,requireChangedContents: true,sendCopy: {
            clipboard.changeCount += 1; clipboard.string = "selected"
            clipboard.value = ClipboardSnapshot(items: [[ClipboardItemValue(type: "text",data: Data("selected".utf8))]])
        },wait: {})
        XCTAssertEqual(value,"selected"); XCTAssertEqual(clipboard.value,original); XCTAssertEqual(clipboard.restored,1)
    }
    func testSameContentsAfterCopySilentlyReturnNil() async throws {
        let clipboard = FakeSelectionClipboard(), original = clipboard.value
        let value = try await SelectionCopy.read(clipboard: clipboard,requireChangedContents: true,sendCopy: { clipboard.changeCount += 1 },wait: {})
        XCTAssertNil(value); XCTAssertEqual(clipboard.value,original); XCTAssertEqual(clipboard.restored,1)
    }
    func testNoTextStillRestoresClipboard() async throws {
        let clipboard = FakeSelectionClipboard(), original = clipboard.value
        let value = try await SelectionCopy.read(clipboard: clipboard,requireChangedContents: true,sendCopy: {
            clipboard.changeCount += 1; clipboard.string = nil; clipboard.value = ClipboardSnapshot(items: [])
        },wait: {})
        XCTAssertNil(value); XCTAssertEqual(clipboard.value,original)
    }
}
#endif
