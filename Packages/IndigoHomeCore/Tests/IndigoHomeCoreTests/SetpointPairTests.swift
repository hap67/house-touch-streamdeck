import XCTest
@testable import IndigoHomeCore

/// The rule both the steppers and the range slider move heat and cool by (owner, 17 December 2026: "you need
/// separate heat/cold points (yes that can't overlap, but still - they are separate)").
final class SetpointPairTests: XCTestCase {
    private let office = SetpointPair(heat: 62, cool: 66)

    func testEachMovesOnItsOwnOutsideTheGap() {
        XCTAssertEqual(office.moving(.heat, to: 60, unit: .fahrenheit, both: true), SetpointPair(heat: 60, cool: 66))
        XCTAssertEqual(office.moving(.cool, to: 70, unit: .fahrenheit, both: true), SetpointPair(heat: 62, cool: 70))
    }

    func testMovingIntoTheGapPushesTheOther() {
        XCTAssertEqual(office.moving(.heat, to: 65, unit: .fahrenheit, both: true), SetpointPair(heat: 65, cool: 68))
        XCTAssertEqual(office.moving(.cool, to: 63, unit: .fahrenheit, both: true), SetpointPair(heat: 60, cool: 63))
        XCTAssertEqual(SetpointPair(heat: 20, cool: 22).moving(.heat, to: 21, unit: .celsius, both: true),
                       SetpointPair(heat: 21, cool: 22.5))
    }

    func testThePairStaysInTheRange() {
        XCTAssertEqual(office.moving(.heat, to: 99, unit: .fahrenheit, both: true), SetpointPair(heat: 92, cool: 95))
        XCTAssertEqual(office.moving(.cool, to: 10, unit: .fahrenheit, both: true), SetpointPair(heat: 40, cool: 43))
    }

    func testOneTargetHasNoGap() {
        XCTAssertEqual(office.moving(.heat, to: 70, unit: .fahrenheit, both: false), SetpointPair(heat: 70, cool: 66))
    }

    func testTheTrackAndItsSteps() {
        XCTAssertEqual(SetpointPair.track(.fahrenheit, including: [62, 66]), 55...85)
        XCTAssertEqual(SetpointPair.track(.fahrenheit, including: [45, 93]), 45...93)
        XCTAssertEqual(SetpointPair.track(.celsius, including: [20]), 13...29)
        XCTAssertEqual(SetpointPair.target(at: 0.3, on: 50...90, unit: .fahrenheit), 62)
        XCTAssertEqual(SetpointPair.target(at: 1.4, on: 50...90, unit: .fahrenheit), 90)
        XCTAssertEqual(SetpointPair.target(at: 0.52, on: 10...32, unit: .celsius), 21.5)
    }

    func testTheWords() {
        XCTAssertEqual(office.words([.heat, .cool], unit: .fahrenheit), "Keep between 62\u{2013}66\u{00B0}")
        XCTAssertEqual(office.words([.heat], unit: .fahrenheit), "Heat to 62\u{00B0}")
        XCTAssertNil(office.words([], unit: .fahrenheit))
    }
}
