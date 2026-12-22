import XCTest
@testable import IndigoHomeCore

/// The plan editor's arithmetic: drags to stored positions (flat and tilted), bends, drops and scrolling.
final class PlanGeometryTests: XCTestCase {
    private let size = CGSize(width: 800, height: 600)
    /// A tilt like the renderer's: narrower at the top, squashed from above.
    private let tilt = TiltTransform([0.8, -0.2, 0.1, 0, 0.6, 0.2, 0, -0.3, 1.1])!

    private func assertEqual(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 1e-6, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, line: line)
    }

    // MARK: Positions

    func testShownAndUnitUndoEachOther() {
        for tilt in [nil, tilt] {
            for unit in [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.95, y: 0.9)] {
                let shown = PlanGeometry.shown(unit, in: size, tilt: tilt)
                assertEqual(PlanGeometry.unit(shown, in: size, tilt: tilt), unit)
            }
        }
        assertEqual(PlanGeometry.shown(CGPoint(x: 0.25, y: 0.5), in: size, tilt: nil), CGPoint(x: 200, y: 300))
    }

    func testUnitIsHeldToThePlan() {
        assertEqual(PlanGeometry.unit(CGPoint(x: -50, y: 5000), in: size, tilt: nil), CGPoint(x: 0, y: 1))
        let odd = PlanGeometry.unit(CGPoint(x: CGFloat.nan, y: .infinity), in: .zero, tilt: tilt)
        XCTAssertTrue((0...1).contains(odd.x) && (0...1).contains(odd.y))
    }

    // MARK: Drags

    func testAMarkerMovesByHowFarThePointerWent() {
        var drag = PlanDrag(start: CGPoint(x: 210, y: 305), origin: [CGPoint(x: 200, y: 300)])
        XCTAssertFalse(drag.hasMoved)
        drag.move(to: CGPoint(x: 290, y: 245), in: size)
        assertEqual(drag.points[0], CGPoint(x: 280, y: 240))
        XCTAssertTrue(drag.hasMoved)
        assertEqual(drag.units(replacing: [CGPoint(x: 0.25, y: 0.5)], in: size, tilt: nil)![0], CGPoint(x: 0.35, y: 0.4))
        // Past the edge it stops there; brought back to where it began, there is nothing to save.
        drag.move(to: CGPoint(x: 5000, y: -5000), in: size)
        assertEqual(drag.points[0], CGPoint(x: 800, y: 0))
        drag.move(to: CGPoint(x: 210, y: 305), in: size)
        XCTAssertFalse(drag.hasMoved)
    }

    func testATiltedMarkerLandsUnderThePointer() {
        let unit = CGPoint(x: 0.3, y: 0.6)
        let from = PlanGeometry.shown(unit, in: size, tilt: tilt)
        var drag = PlanDrag(start: from, origin: [from])
        let to = CGPoint(x: from.x + 60, y: from.y - 40)
        drag.move(to: to, in: size)
        let stored = drag.units(replacing: [unit], in: size, tilt: tilt)![0]
        assertEqual(PlanGeometry.shown(stored, in: size, tilt: tilt), to, accuracy: 1e-4)
    }

    func testEscapePutsItBackForTheRestOfTheDrag() {
        var drag = PlanDrag(start: .zero, origin: [CGPoint(x: 100, y: 100)])
        drag.move(to: CGPoint(x: 50, y: 50), in: size)
        drag.cancel()
        assertEqual(drag.points[0], CGPoint(x: 100, y: 100))
        drag.move(to: CGPoint(x: 90, y: 90), in: size)
        assertEqual(drag.points[0], CGPoint(x: 100, y: 100))
        XCTAssertFalse(drag.hasMoved)
        XCTAssertTrue(drag.began(at: CGPoint(x: 0.1, y: 0), moving: nil))
        XCTAssertFalse(drag.began(at: CGPoint(x: 3, y: 0), moving: nil))
        XCTAssertFalse(drag.began(at: .zero, moving: 0))
    }

    /// A line pushed past an edge used to be squashed against it.
    func testAWholeLineKeepsItsShapeAtTheEdge() {
        let line = [CGPoint(x: 600, y: 100), CGPoint(x: 700, y: 50), CGPoint(x: 780, y: 100)]
        var drag = PlanDrag(start: .zero, origin: line)
        drag.move(to: CGPoint(x: 300, y: -300), in: size)
        for (before, after) in zip(line, drag.points) {
            assertEqual(after, CGPoint(x: before.x + 20, y: before.y - 50))
        }
        // One already past the edge may stay or come back, never go further.
        let out = [CGPoint(x: -10, y: 10)]
        assertEqual(PlanGeometry.shift(out, by: CGSize(width: -5, height: 0), within: size)[0], CGPoint(x: -10, y: 10))
        assertEqual(PlanGeometry.shift(out, by: CGSize(width: 30, height: 0), within: size)[0], CGPoint(x: 20, y: 10))
    }

    func testOneHandleLeavesTheOtherPointsExactlyAsStored() {
        let stored = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 1.0 / 3, y: 0.7), CGPoint(x: 0.9, y: 0.3)]
        let points = stored.map { PlanGeometry.shown($0, in: size, tilt: tilt) }
        var drag = PlanDrag(start: points[1], origin: points, moving: 1)
        drag.move(to: CGPoint(x: points[1].x + 10, y: points[1].y), in: size)
        XCTAssertEqual(drag.points[0], points[0])
        let units = drag.units(replacing: stored, in: size, tilt: tilt)!
        XCTAssertEqual(units[0], stored[0])
        XCTAssertEqual(units[2], stored[2])
        XCTAssertNotEqual(units[1], stored[1])
        // A bend added or taken out meanwhile: the drag belongs to nothing.
        XCTAssertNil(drag.units(replacing: Array(stored.prefix(2)), in: size, tilt: tilt))
        var lost = PlanDrag(start: .zero, origin: points, moving: 9)
        lost.move(to: CGPoint(x: 10, y: 10), in: size)
        XCTAssertFalse(lost.hasMoved)
    }

    func testNearestWithinReach() {
        let spots = [(id: "fan", at: CGPoint(x: 100, y: 100)), (id: "lamp", at: CGPoint(x: 120, y: 100))]
        XCTAssertEqual(PlanGeometry.nearest(to: CGPoint(x: 112, y: 100), among: spots, reach: 22), "lamp")
        XCTAssertEqual(PlanGeometry.nearest(to: CGPoint(x: 100, y: 122), among: spots, reach: 22), "fan")
        XCTAssertNil(PlanGeometry.nearest(to: CGPoint(x: 100, y: 123), among: spots, reach: 22))
    }

    // MARK: Bends

    func testABendGoesOnTheNearestStretch() throws {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]
        let first = try XCTUnwrap(PlanGeometry.bend(near: CGPoint(x: 30, y: 8), on: line))
        XCTAssertEqual(first.index, 1)
        assertEqual(first.at, CGPoint(x: 30, y: 0))
        let second = try XCTUnwrap(PlanGeometry.bend(near: CGPoint(x: 91, y: 60), on: line))
        XCTAssertEqual(second.index, 2)
        assertEqual(second.at, CGPoint(x: 100, y: 60))
        // Past an end it goes on the end; a line of no length, or no line, doesn't crash.
        assertEqual(try XCTUnwrap(PlanGeometry.bend(near: CGPoint(x: -40, y: 0), on: line)).at, .zero)
        XCTAssertEqual(PlanGeometry.bend(near: .zero, on: [.zero, .zero])?.index, 1)
        XCTAssertNil(PlanGeometry.bend(near: .zero, on: [.zero]))
    }

    func testWhichPointWasAdded() {
        let a = CGPoint(x: 0, y: 0), b = CGPoint(x: 1, y: 0), c = CGPoint(x: 2, y: 0)
        XCTAssertEqual(PlanGeometry.added([a, c], [a, b, c]), 1)
        XCTAssertEqual(PlanGeometry.added([a, b], [a, b, c]), 2)
        XCTAssertNil(PlanGeometry.added([a, b], [a, c]))
        XCTAssertNil(PlanGeometry.added([a, b], [c, b, a]))
        XCTAssertNil(PlanGeometry.added([a, b, c], [a, c]))
    }

    func testBendsOnAPlacement() {
        var group = Placement(kind: .shadeGroup, objectId: 0, x: 0.25, y: 0.5, path: [[0.25, 0.5], [0.75, 0.5]])
        group.addBend()
        XCTAssertEqual(group.path, [[0.25, 0.5], [0.5, 0.5], [0.75, 0.5]])
        group.addBend(at: 1, CGPoint(x: 0.375, y: 0.5))
        XCTAssertEqual(group.path?[1], [0.375, 0.5])
        XCTAssertEqual(group.runPoints.count, 4)
        // The ends stay, whatever is asked.
        group.removeBend(at: 0)
        group.removeBend(at: 3)
        XCTAssertEqual(group.runPoints.count, 4)
        group.removeBend(at: 1)
        XCTAssertEqual(group.path, [[0.25, 0.5], [0.5, 0.5], [0.75, 0.5]])
        group.removeBend()
        group.removeBend()
        XCTAssertEqual(group.path, [[0.25, 0.5], [0.75, 0.5]])
        group.setRun(group.runPoints.reversed())
        XCTAssertEqual(group.x, 0.75)
        XCTAssertEqual(group.path, [[0.75, 0.5], [0.25, 0.5]])
    }

    // MARK: The pane

    func testAClickInAZoomedAndMovedPane() {
        let pane = CGSize(width: 1000, height: 700), plan = CGSize(width: 800, height: 600)
        let middle = PlanGeometry.planPoint(CGPoint(x: 500, y: 350), pane: pane, plan: plan, zoom: 1, pan: .zero)
        assertEqual(middle, CGPoint(x: 400, y: 300))
        // As the view draws it: zoomed about the plan's middle, then moved.
        let at = CGPoint(x: 120, y: 480), zoom: CGFloat = 2.5, pan = CGSize(width: 60, height: -35)
        let spot = CGPoint(x: 500 + (at.x - 400) * zoom + pan.width, y: 350 + (at.y - 300) * zoom + pan.height)
        assertEqual(PlanGeometry.planPoint(spot, pane: pane, plan: plan, zoom: zoom, pan: pan), at)
    }

    func testScrollingStopsAtThePlansEdge() {
        let pane = CGSize(width: 800, height: 600), plan = CGSize(width: 760, height: 500)
        // The whole plan in view: nothing to scroll.
        XCTAssertEqual(PlanGeometry.scrolled(.zero, by: CGSize(width: 50, height: 50), pane: pane, plan: plan, zoom: 1), .zero)
        // At 2: 360 hidden each side, 200 above and below, and 40 more.
        let far = PlanGeometry.scrolled(.zero, by: CGSize(width: 9000, height: -9000), pane: pane, plan: plan, zoom: 2)
        XCTAssertEqual(far, CGSize(width: 400, height: -240))
        // Zoomed so that only the width hides: only sideways.
        XCTAssertEqual(PlanGeometry.scrolled(.zero, by: CGSize(width: 10, height: 10), pane: pane, plan: plan, zoom: 1.1),
                       CGSize(width: 10, height: 0))
        // Dragged further out than that: no jump, and it scrolls back.
        let out = CGSize(width: 900, height: 0)
        XCTAssertEqual(PlanGeometry.scrolled(out, by: CGSize(width: 10, height: 0), pane: pane, plan: plan, zoom: 2).width, 900)
        XCTAssertEqual(PlanGeometry.scrolled(out, by: CGSize(width: -10, height: 0), pane: pane, plan: plan, zoom: 2).width, 890)
    }
}
