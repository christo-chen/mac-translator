import XCTest
import Foundation

final class PanelTests: XCTestCase {
    let screen = PanelScreen(frame: CGRect(x: 0,y: 0,width: 1440,height: 900),visibleFrame: CGRect(x: 0,y: 0,width: 1440,height: 875))
    func testEmptyInputFeaturesAndClearRestoresFeatures() {
        XCTAssertEqual(PanelContentState.resolve(input: ""),.features)
        XCTAssertEqual(PanelContentState.resolve(input: " apple "),.results)
        XCTAssertEqual(PanelContentState.resolve(input: " \n"),.features)
    }
    func testValidIconPlacesPanelBelow() {
        let icon = CGRect(x: 1000,y: 878,width: 24,height: 22)
        let frame = PanelGeometry.menu(size: CGSize(width: 360,height: 200),anchor: icon,screen: screen)
        XCTAssertEqual(frame.midX,icon.midX); XCTAssertLessThanOrEqual(frame.maxY,icon.minY-6)
        XCTAssertTrue(screen.visibleFrame.contains(frame)); XCTAssertEqual(frame.width,360)
    }
    func testInvalidIconUsesTopCenter() {
        for icon in [nil,CGRect.zero,CGRect(x: -1000,y: 878,width: 24,height: 22),CGRect(x: 100,y: 200,width: 24,height: 22)] {
            let frame = PanelGeometry.menu(size: CGSize(width: 360,height: 200),anchor: icon,screen: screen)
            XCTAssertEqual(frame.midX,screen.visibleFrame.midX); XCTAssertEqual(frame.maxY,screen.visibleFrame.maxY-8)
        }
    }
    func testHiddenNotchAndNonfiniteAnchorRejected() {
        let icon = CGRect(x: 710,y: 878,width: 24,height: 22)
        XCTAssertFalse(PanelGeometry.validAnchor(icon,on: screen,visible: false))
        XCTAssertFalse(PanelGeometry.validAnchor(icon,on: screen,excluded: CGRect(x: 680,y: 875,width: 80,height: 25)))
        XCTAssertFalse(PanelGeometry.validAnchor(CGRect(x: CGFloat.infinity,y: 878,width: 24,height: 22),on: screen))
        XCTAssertFalse(PanelGeometry.validAnchor(CGRect(x: 710,y: 878,width: 1,height: 22),on: screen))
    }
    func testFloatingFitsScreenEdgesAndNegativeCoordinates() {
        for geometry in [screen,PanelScreen(frame: CGRect(x: -1920,y: 300,width: 1920,height: 1080),visibleFrame: CGRect(x: -1920,y: 340,width: 1920,height: 1010))] {
            for point in [CGPoint(x: geometry.frame.minX,y: geometry.frame.minY),CGPoint(x: geometry.frame.maxX,y: geometry.frame.maxY),CGPoint(x: geometry.frame.midX,y: geometry.frame.midY)] {
                let frame = PanelGeometry.floating(size: CGSize(width: 360,height: 400),mouse: point,screen: geometry)
                XCTAssertTrue(geometry.visibleFrame.contains(frame)); XCTAssertEqual(frame.width,360)
            }
        }
    }
    func testHeightAndOversizedContentClamped() {
        let small = PanelScreen(frame: CGRect(x: 0,y: 0,width: 320,height: 400),visibleFrame: CGRect(x: 0,y: 25,width: 320,height: 350))
        let frame = PanelGeometry.floating(size: CGSize(width: 360,height: 5000),mouse: CGPoint(x: 319,y: 399),screen: small)
        XCTAssertEqual(frame.height,334); XCTAssertEqual(frame.width,304); XCTAssertTrue(small.visibleFrame.contains(frame))
        XCTAssertEqual(PanelGeometry.menu(size: CGSize(width: 360,height: 5000),anchor: nil,screen: screen).height,600)
    }
}

private final class FailingPanelPreferenceStore: PanelPreferenceStore {
    func load() throws -> PanelPreferenceValues { PanelPreferenceValues(selectionEnabled: true,pinned: true) }
    func save(_ values: PanelPreferenceValues) throws { throw AppFailure("fixture") }
}
@MainActor final class PanelPreferenceTests: XCTestCase {
    func testDefaultAndSavedFlagsRestoreFromDisk() throws {
        let file = PanelPreferenceFile(url: URL(fileURLWithPath: try testDatabasePath()).deletingLastPathComponent().appendingPathComponent("panel.plist"))
        let first = PanelPreferences(store: file)
        XCTAssertEqual(first.values,PanelPreferenceValues())
        first.setPinned(true); XCTAssertTrue(first.setSelection(true,permissionGranted: true))
        let restored = PanelPreferences(store: file)
        XCTAssertTrue(restored.values.pinned); XCTAssertTrue(restored.values.selectionEnabled)
        restored.setPinned(false); restored.setSelection(false,permissionGranted: true)
        XCTAssertEqual(PanelPreferences(store: file).values,PanelPreferenceValues())
    }
    func testDeniedPermissionTurnsOffAndPersists() throws {
        let file = PanelPreferenceFile(url: URL(fileURLWithPath: try testDatabasePath()).deletingLastPathComponent().appendingPathComponent("panel.plist"))
        let settings = PanelPreferences(store: file)
        settings.setPinned(true)
        XCTAssertFalse(settings.setSelection(true,permissionGranted: false))
        XCTAssertFalse(PanelPreferences(store: file).values.selectionEnabled); XCTAssertTrue(settings.values.pinned)
    }
    func testSharedPinAndWriteFailure() {
        let settings = PanelPreferences(store: FailingPanelPreferenceStore())
        settings.setPinned(false); XCTAssertTrue(settings.values.pinned); XCTAssertFalse(settings.notice.isEmpty)
        settings.setSelection(true,permissionGranted: false); XCTAssertFalse(settings.values.selectionEnabled)
    }
}
