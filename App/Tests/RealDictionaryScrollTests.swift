import XCTest

final class RealDictionaryScrollTests: XCTestCase {
    private func position(_ y: CGFloat,section: CGRect = CGRect(x: 0,y: 0,width: 360,height: 500)) -> DictionaryShotPosition {
        .init(section: section,content: [0:CGRect(x: 10,y: y,width: 300,height: 30)])
    }
    func testClippedSectionFrameStillDetectsContentMovement() {
        var scroll = DictionaryShotScroll()
        XCTAssertFalse(scroll.observe(before: position(200),after: position(100)))
        XCTAssertEqual(scroll.unchanged,0)
    }
    func testBottomRequiresTwoConsecutiveUnchangedScrolls() {
        var scroll = DictionaryShotScroll();let end = position(100)
        XCTAssertFalse(scroll.observe(before: end,after: end))
        XCTAssertTrue(scroll.observe(before: end,after: end))
    }
    func testMovementResetsBottomCountAndNewVisibleElementsCountAsMovement() {
        var scroll = DictionaryShotScroll();let a = position(100),b = position(80)
        XCTAssertFalse(scroll.observe(before: a,after: a))
        XCTAssertFalse(scroll.observe(before: a,after: b))
        XCTAssertFalse(scroll.observe(before: b,after: b))
        XCTAssertFalse(scroll.observe(before: b,after: .init(section: b.section,content: [1:b.content[0]! ])))
        XCTAssertEqual(scroll.unchanged,0)
    }
    func testSectionMovementAlsoPreventsPrematureBottom() {
        var scroll = DictionaryShotScroll()
        XCTAssertFalse(scroll.observe(before: position(100),after: position(100,section: CGRect(x: 0,y: -20,width: 360,height: 500))))
    }
    func testAlignmentUsesScreenCoordinatesAndKeepsPageOverlap() {
        let viewport = CGRect(x: 600,y: 100,width: 360,height: 500)
        XCTAssertEqual(DictionaryShotScroll.distance(section: CGRect(x: 600,y: 180,width: 360,height: 80),viewport: viewport),80)
        XCTAssertEqual(DictionaryShotScroll.distance(section: CGRect(x: 600,y: -900,width: 360,height: 80),viewport: viewport),-460)
        XCTAssertEqual(DictionaryShotScroll.distance(section: .zero,viewport: viewport),460)
    }
}
