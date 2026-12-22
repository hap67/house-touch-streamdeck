import XCTest
@testable import IndigoHomeCore

final class SizeClassSettlingTests: XCTestCase {
    private func size(_ side: CGFloat) -> CGSize { CGSize(width: side, height: 1400) }

    func testFirstMeasurementUsesThePlainRule() {
        XCTAssertEqual(SizeClass.settled(window: size(810), current: nil), .medium)
        XCTAssertEqual(SizeClass.settled(window: size(499), current: nil), .phone)
    }

    func testGoingDownIsImmediate() {
        XCTAssertEqual(SizeClass.settled(window: size(799), current: .medium), .small)
        XCTAssertEqual(SizeClass.settled(window: size(450), current: .large), .phone)
    }

    func testComingBackUpNeedsTheMargin() {
        XCTAssertEqual(SizeClass.settled(window: size(810), current: .small), .small, "Just past 800 stays small")
        XCTAssertEqual(SizeClass.settled(window: size(839), current: .small), .small)
        XCTAssertEqual(SizeClass.settled(window: size(840), current: .small), .medium)
        XCTAssertEqual(SizeClass.settled(window: size(520), current: .phone), .phone)
        XCTAssertEqual(SizeClass.settled(window: size(540), current: .phone), .small)
    }

    func testABigJumpUpClimbsAsFarAsTheMarginAllows() {
        XCTAssertEqual(SizeClass.settled(window: size(1200), current: .phone), .large)
        XCTAssertEqual(SizeClass.settled(window: size(1020), current: .phone), .medium, "1020 is past 800+40 but not 1000+40")
    }

    func testSameSizeStays() {
        XCTAssertEqual(SizeClass.settled(window: size(900), current: .medium), .medium)
    }

    func testRotationKeepsTheSize() {
        XCTAssertEqual(SizeClass.settled(window: CGSize(width: 1366, height: 1024), current: .large), .large)
        XCTAssertEqual(SizeClass.settled(window: CGSize(width: 1024, height: 1366), current: .large), .large)
    }
}
