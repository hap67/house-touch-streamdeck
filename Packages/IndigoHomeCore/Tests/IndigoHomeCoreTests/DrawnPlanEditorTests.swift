import XCTest
@testable import IndigoHomeCore

/// The drawing screen's workings: taps, drags, what each is as a step of undo, and the same without dragging.
@MainActor
final class DrawnPlanEditorTests: XCTestCase {
    private let ft = PlanLength.foot
    private var reach: Double { ft }
    private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * ft, y: y * ft) }

    private func box() throws -> DrawnPlan {
        var plan = DrawnPlan()
        try plan.addWall(from: point(10, 10), to: point(30, 10))
        try plan.addWall(from: point(30, 10), to: point(30, 20))
        try plan.addWall(from: point(30, 20), to: point(10, 20))
        try plan.addWall(from: point(10, 20), to: point(10, 10))
        return plan
    }

    private func assertSame(_ a: CGPoint?, _ b: CGPoint, line: UInt = #line) {
        guard let a else { return XCTFail("nothing there", line: line) }
        XCTAssertEqual(a.x, b.x, accuracy: 0.002, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 0.002, line: line)
    }

    func testARoomIsDrawnWithTaps() {
        let editor = DrawnPlanEditor(plan: DrawnPlan())
        editor.tool = .wall
        for (x, y) in [(10.0, 10.0), (30, 10.2), (30.1, 20), (9.8, 20.1), (10.2, 10.3)] { editor.tap(point(x, y), reach: reach) }
        XCTAssertEqual(editor.plan.walls.count, 4)
        XCTAssertNil(editor.wallFrom, "back at the start, the room is closed and no further wall is begun")
        for wall in editor.plan.walls { XCTAssertTrue(editor.plan.isJoined(WallEnd(wall.id, .a)) && editor.plan.isJoined(WallEnd(wall.id, .b))) }
        assertSame(editor.plan.walls.last?.b, point(10, 10))
        for left in [3, 2, 1, 0] {
            editor.undo()
            XCTAssertEqual(editor.plan.walls.count, left)
        }
        XCTAssertFalse(editor.canUndo)
        for _ in 0..<4 { editor.redo() }
        XCTAssertEqual(editor.plan.walls.count, 4)
        XCTAssertFalse(editor.canRedo)
    }

    func testTheSameSpotAgainEndsTheWalls() {
        let editor = DrawnPlanEditor(plan: DrawnPlan())
        editor.tool = .wall
        editor.tap(point(10, 10), reach: reach)
        editor.hover(point(20, 10), reach: reach)
        assertSame(editor.wallTo, point(20, 10))
        editor.tap(point(20, 10), reach: reach)
        editor.tap(point(20, 10), reach: reach)
        XCTAssertNil(editor.wallFrom)
        XCTAssertEqual(editor.plan.walls.count, 1)
    }

    func testAWallIsDrawnWithADrag() {
        let editor = DrawnPlanEditor(plan: DrawnPlan())
        editor.tool = .wall
        XCTAssertTrue(editor.beginDrag(at: point(10, 10), reach: reach))
        editor.drag(to: point(22, 10.1), reach: reach)
        XCTAssertEqual(editor.plan.walls.count, 0)
        editor.endDrag()
        XCTAssertEqual(editor.plan.walls.count, 1)
        XCTAssertEqual(editor.plan.walls[0].length, 12 * ft, accuracy: 0.002)
        XCTAssertNil(editor.wallFrom)
        // A drag that went nowhere draws nothing and says nothing.
        XCTAssertTrue(editor.beginDrag(at: point(40, 40), reach: reach))
        editor.endDrag()
        XCTAssertEqual(editor.plan.walls.count, 1)
        XCTAssertNil(editor.problem)
    }

    func testADragIsOneStepAndCanBePutBack() throws {
        let editor = DrawnPlanEditor(plan: try box())
        let before = editor.plan, revision = editor.revision
        XCTAssertTrue(editor.beginDrag(at: point(20, 10), reach: reach))
        XCTAssertEqual(editor.selection, .wall(1))
        for step in 1...20 { editor.drag(to: point(20, 10 - Double(step) / 10), reach: reach) }
        assertSame(editor.plan.wall(1)?.a, point(10, 8))
        XCTAssertEqual(editor.settled, before)
        XCTAssertEqual(editor.revision, revision)
        XCTAssertTrue(editor.escape())
        XCTAssertEqual(editor.plan, before)
        XCTAssertFalse(editor.canUndo)

        XCTAssertTrue(editor.beginDrag(at: point(20, 10), reach: reach))
        for step in 1...20 { editor.drag(to: point(20, 10 - Double(step) / 10), reach: reach) }
        editor.endDrag()
        XCTAssertEqual(editor.revision, revision + 1)
        editor.undo()
        XCTAssertEqual(editor.plan, before)
        XCTAssertFalse(editor.canUndo)
    }

    /// A drag past the paper stays where it could last be, and takes nothing else with it.
    func testADragStopsWhereItCanNotGo() throws {
        let editor = DrawnPlanEditor(plan: try box())
        XCTAssertTrue(editor.beginDrag(at: point(20, 10), reach: reach))
        editor.drag(to: point(20, 2), reach: reach)
        editor.drag(to: point(20, -50), reach: reach)
        XCTAssertNotNil(editor.problem)
        editor.endDrag()
        assertSame(editor.plan.wall(1)?.a, point(10, 2))
        XCTAssertNoThrow(try editor.plan.check())
    }

    func testTheHandlesOfTheSelectedWall() throws {
        let editor = DrawnPlanEditor(plan: try box())
        editor.tap(point(20, 10), reach: reach)
        XCTAssertTrue(editor.beginDrag(at: point(30, 10.2), reach: reach))
        editor.drag(to: point(34, 10.2), reach: reach)
        editor.endDrag()
        assertSame(editor.plan.wall(1)?.b, point(34, 10))
        assertSame(editor.plan.wall(2)?.a, point(34, 10))
    }

    func testDoorsByTapAndDrag() throws {
        let editor = DrawnPlanEditor(plan: try box())
        editor.tool = .door
        editor.tap(point(20, 15), reach: reach)
        XCTAssertNotNil(editor.problem)
        XCTAssertTrue(editor.plan.openings.isEmpty)
        editor.tap(point(20, 10.4), reach: reach)
        let door = try XCTUnwrap(editor.plan.openings.first)
        XCTAssertNil(editor.problem)
        XCTAssertEqual(editor.selection, .opening(door.id))
        XCTAssertFalse(editor.beginDrag(at: point(20, 10), reach: reach), "with the door tool a drag moves the paper")
        editor.tool = .select
        XCTAssertNil(editor.selection)
        XCTAssertTrue(editor.beginDrag(at: point(20, 10), reach: reach))
        editor.drag(to: point(25, 17), reach: reach)
        editor.endDrag()
        XCTAssertEqual(editor.plan.opening(door.id)?.at ?? 0, door.at + 5 * ft, accuracy: 0.02)
        XCTAssertEqual(editor.plan.opening(door.id)?.wall, door.wall)
    }

    func testEscapeGoesBackOneThingAtATime() throws {
        let editor = DrawnPlanEditor(plan: try box())
        editor.tool = .wall
        editor.tap(point(40, 40), reach: reach)
        XCTAssertTrue(editor.escape()); XCTAssertNil(editor.wallFrom); XCTAssertEqual(editor.tool, .wall)
        XCTAssertTrue(editor.escape()); XCTAssertEqual(editor.tool, .select)
        editor.tap(point(20, 10), reach: reach)
        XCTAssertTrue(editor.escape()); XCTAssertNil(editor.selection)
        XCTAssertFalse(editor.escape())
    }

    func testDeletingAndUndoingLeavesNoLostSelection() throws {
        let editor = DrawnPlanEditor(plan: try box())
        editor.add(.window, on: 1)
        let window = editor.selection
        editor.undo()
        XCTAssertNil(editor.selection)
        editor.redo()
        editor.selection = window
        editor.removeSelection()
        XCTAssertNil(editor.selection)
        XCTAssertTrue(editor.plan.openings.isEmpty)
        editor.selection = .wall(1)
        editor.removeSelection()
        XCTAssertEqual(editor.plan.walls.count, 3)
    }

    func testEverythingMovesWithoutDragging() throws {
        let editor = DrawnPlanEditor(plan: try box())
        editor.add(.door, on: 1)
        let door = try XCTUnwrap(editor.plan.openings.first)
        editor.nudge(0.1, 5)
        XCTAssertEqual(editor.plan.opening(door.id)?.at ?? 0, door.at + 0.1, accuracy: 0.001)
        editor.selection = .wall(1)
        editor.nudge(0, -ft)
        assertSame(editor.plan.wall(1)?.a, point(10, 9))
        editor.addRoom("Den", at: point(20, 15))
        editor.nudge(ft, ft)
        assertSame(editor.plan.rooms.first?.at, point(21, 16))
    }

    /// The scale, the paper and the tracing picture keep together, and come back together.
    func testThePictureToTraceGoesAlong() throws {
        let editor = DrawnPlanEditor(plan: try box(), trace: PlanTrace(shape: 0.75, on: DrawnPlan().paper))
        func corner() throws -> CGPoint {                   // of the picture, as a part of the paper
            let trace = try XCTUnwrap(editor.trace)
            return CGPoint(x: trace.x / editor.plan.paper.width, y: trace.y / editor.plan.paper.height)
        }
        let before = try corner(), start = editor.trace
        XCTAssertTrue(editor.setScale(1, is: 40 * ft))
        let scaled = try corner()
        XCTAssertEqual(scaled.x, before.x, accuracy: 1e-4)
        XCTAssertEqual(scaled.y, before.y, accuracy: 1e-4)
        XCTAssertEqual(editor.trace?.width ?? 0, (start?.width ?? 0) * 2, accuracy: 0.001)
        let wall = try XCTUnwrap(editor.plan.wall(1)).a, trace = try XCTUnwrap(editor.trace)
        XCTAssertTrue(editor.change { try $0.addPaper(.left, 3) })
        let after = try XCTUnwrap(editor.plan.wall(1)).a, now = try XCTUnwrap(editor.trace)
        XCTAssertEqual(now.x - after.x, trace.x - wall.x, accuracy: 0.001)
        editor.undo(); editor.undo()
        XCTAssertEqual(editor.trace, start)
        editor.movingTrace = true
        XCTAssertTrue(editor.beginDrag(at: point(20, 10), reach: reach))
        editor.drag(to: point(21, 10), reach: reach)
        editor.endDrag()
        XCTAssertEqual((editor.trace?.x ?? 0) - (start?.x ?? 0), ft, accuracy: 0.001)
        XCTAssertEqual(editor.plan, try box())
        XCTAssertFalse(editor.changeTrace { $0?.width = .nan })
    }

    func testWordsForWhereThereIsNoPicture() throws {
        var plan = try box()
        let door = try plan.addOpening(.door, on: 1, at: 5 * ft)
        try plan.addRoom("Den", at: point(20, 15))
        XCTAssertEqual(plan.name(of: .wall(1)), "Wall 1")
        XCTAssertEqual(plan.detail(of: .wall(1), spoken: true), "20 feet, across, at the top")
        XCTAssertEqual(plan.detail(of: .wall(2), spoken: true), "10 feet, up and down, at the right")
        XCTAssertEqual(plan.name(of: .opening(door)), "Door on Wall 1")
        XCTAssertTrue(plan.detail(of: .opening(door), spoken: true).hasSuffix("from the left end"))
        XCTAssertEqual(plan.detail(of: .room(plan.rooms[0].id)), "in the middle")
        XCTAssertEqual(plan.summary, "Floorplan with Den")
    }
}
