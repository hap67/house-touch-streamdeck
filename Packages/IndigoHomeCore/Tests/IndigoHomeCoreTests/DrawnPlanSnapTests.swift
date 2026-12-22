import XCTest
@testable import IndigoHomeCore

/// Where a finger's or the pointer's point goes on a drawn plan, and what it is on.
final class DrawnPlanSnapTests: XCTestCase {
    private let ft = PlanLength.foot
    private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * PlanLength.foot, y: y * PlanLength.foot) }

    /// A box of 20 by 10 feet with its top left at (10, 10).
    private func box() throws -> DrawnPlan {
        var plan = DrawnPlan()
        try plan.addWall(from: point(10, 10), to: point(30, 10))
        try plan.addWall(from: point(30, 10), to: point(30, 20))
        try plan.addWall(from: point(30, 20), to: point(10, 20))
        try plan.addWall(from: point(10, 20), to: point(10, 10))
        return plan
    }

    private func assertSame(_ a: CGPoint, _ b: CGPoint, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: 0.0002, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 0.0002, line: line)
    }

    func testNearAnEndItJoinsIt() throws {
        let snap = PlanSnap.of(point(30.4, 9.7), on: try box(), reach: ft)
        XCTAssertEqual(snap.kind, .end)
        XCTAssertEqual(snap.point, point(30, 10).rounded)
    }

    func testOntoAWall() throws {
        let plan = try box()
        let snap = PlanSnap.of(point(17.3, 10.6), on: plan, reach: ft)
        XCTAssertEqual(snap.kind, .wall)
        assertSame(snap.point, point(17.3, 10))
        // Drawn down from there, a little crooked: straight, onto the other wall.
        let end = PlanSnap.of(point(17.6, 19.8), on: plan, from: snap.point, reach: ft)
        XCTAssertEqual(end.kind, .wall)
        assertSame(end.point, point(17.3, 20))
    }

    func testStraightAndToTheInch() throws {
        let start = point(40, 12)
        let snap = PlanSnap.of(CGPoint(x: start.x + 1.234567, y: start.y + 0.03), on: try box(), from: start, reach: 0.1)
        XCTAssertEqual(snap.kind, .free)
        XCTAssertEqual(snap.point.y, start.y, accuracy: 0.0001)
        let inches = (snap.point.x - start.x) / PlanLength.inch
        XCTAssertEqual(inches, inches.rounded(), accuracy: 0.01)
        XCTAssertEqual(inches.rounded(), 49)
        // Clearly slanted stays slanted.
        XCTAssertNotEqual(PlanSnap.of(point(50, 17), on: try box(), from: start, reach: 0.1).point.y, start.y, accuracy: 0.5)
    }

    func testInLineWithAnotherEnd() throws {
        let snap = PlanSnap.of(point(40, 20.2), on: try box(), reach: ft)
        XCTAssertEqual(snap.point.y, 20 * ft, accuracy: 0.0002)
        XCTAssertEqual(snap.linedUpWith.count, 1)
    }

    func testEndsMovingAlongAreNothingToJoin() throws {
        let plan = try box()
        let moving = Set(plan.ends(at: point(30, 10).rounded))
        XCTAssertEqual(moving.count, 2)
        XCTAssertEqual(PlanSnap.of(point(30.2, 10.2), on: plan, without: moving, reach: ft).kind, .free)
        // Nor is the corner the wall starts at: it would have no length.
        XCTAssertNotEqual(PlanSnap.of(point(30.1, 10), on: plan, from: point(30, 10).rounded, reach: ft).kind, .end)
    }

    func testNonsenseStaysOnThePaper() throws {
        let plan = try box()
        for wrong in [CGPoint(x: Double.nan, y: Double.nan), CGPoint(x: Double.infinity, y: -Double.infinity), CGPoint(x: -1e300, y: 1e300)] {
            for reach in [0, 1, .nan, .infinity, -4] {
                let spot = PlanSnap.of(wrong, on: plan, from: point(12, 12), reach: reach).point
                XCTAssertTrue((0...plan.paper.width).contains(spot.x) && (0...plan.paper.height).contains(spot.y))
            }
        }
    }

    // MARK: What is there

    func testWhatATapIsOn() throws {
        var plan = try box()
        let door = try plan.addOpening(.door, on: 1, at: 10 * ft)
        let den = try plan.addRoom("Den", at: point(20, 15))
        XCTAssertEqual(plan.part(at: point(20, 10.3), reach: ft), .opening(door))
        XCTAssertEqual(plan.part(at: point(12, 10.3), reach: ft), .wall(1))
        XCTAssertEqual(plan.part(at: point(20.4, 15.2), reach: ft), .room(den))
        XCTAssertNil(plan.part(at: point(45, 40), reach: ft))
        XCTAssertNil(DrawnPlan().part(at: point(1, 1), reach: ft))
    }
}

private extension CGPoint {
    var rounded: CGPoint { CGPoint(x: PlanLength.rounded(x), y: PlanLength.rounded(y)) }
}
