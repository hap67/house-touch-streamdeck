import XCTest
@testable import IndigoHomeCore

/// The drawn plan's rules: joining, moving, doors that live on a wall, the scale, and files nobody should trust.
final class DrawnPlanTests: XCTestCase {
    let ft = PlanLength.foot, inch = PlanLength.inch

    func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * PlanLength.foot, y: y * PlanLength.foot) }

    /// A made-up cottage of 30 by 20 feet, a wall across the middle and one from that to the bottom.
    func cottage() throws -> DrawnPlan {
        var plan = DrawnPlan()
        let top = try plan.addWall(from: point(5, 5), to: point(35, 5))
        try plan.addWall(from: point(35, 5), to: point(35, 25))
        try plan.addWall(from: point(35, 25), to: point(5, 25))
        try plan.addWall(from: point(5, 25), to: point(5, 5))
        let middle = try plan.addWall(from: point(5, 15), to: point(35, 15))
        try plan.addWall(from: point(20, 15), to: point(20, 25))
        try plan.addOpening(.window, on: top, at: 10 * ft)
        try plan.addOpening(.door, on: middle, at: 8 * ft)
        try plan.addRoom("Den", at: point(20, 10))
        return plan
    }

    func assertSame(_ a: CGPoint?, _ b: CGPoint, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("nothing there", file: file, line: line) }
        XCTAssertEqual(a.x, b.x, accuracy: 0.0002, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 0.0002, file: file, line: line)
    }

    func assertThrows(_ problem: PlanProblem, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { XCTAssertEqual($0 as? PlanProblem, problem, file: file, line: line) }
    }

    // MARK: Feet and inches

    func testLengthsAreShownInFeetAndInches() {
        for (meters, words, spoken) in [(14 * ft, "14\u{2032}", "14 feet"), (13 * ft + 6.5 * inch, "13\u{2032} 6\u{00BD}\u{2033}", "13 feet 6 and a half inches"),
                                        (4.5 * inch, "4\u{00BD}\u{2033}", "4 and a half inches"), (0.5 * inch, "\u{00BD}\u{2033}", "half an inch"),
                                        (ft + inch, "1\u{2032} 1\u{2033}", "1 foot 1 inch"), (0, "0\u{2033}", "0 inches"),
                                        (11.9 * inch, "1\u{2032}", "1 foot"), (ft + 0.5 * inch, "1\u{2032} \u{00BD}\u{2033}", "1 foot half an inch")] {
            XCTAssertEqual(PlanLength.words(meters), words)
            XCTAssertEqual(PlanLength.spoken(meters), spoken)
        }
        XCTAssertEqual(PlanLength.words(.nan), "\u{2013}")
        XCTAssertEqual(PlanLength.words(.infinity), "\u{2013}")
        XCTAssertEqual(PlanLength.spoken(1e300), "unknown")
    }

    func testLengthsAsPeopleTypeThem() {
        for (typed, meters) in [("14", 14 * ft), ("14 ft", 14 * ft), ("14'", 14 * ft), ("14\u{2032} 6\u{2033}", 14.5 * ft), ("14\u{2019}6\u{201D}", 14.5 * ft),
                                ("14 6", 14.5 * ft), ("14-6", 14.5 * ft), ("14.5 feet", 14.5 * ft), ("6 in", 6 * inch), ("6 1/2 in", 6.5 * inch),
                                ("4\u{00BD}\u{2033}", 4.5 * inch), ("1/2\"", 0.5 * inch), ("14' 6 1/2\"", 14.5 * ft + 0.5 * inch), ("14 ft, 6 in", 14.5 * ft),
                                ("4.2 m", 4.2), ("420cm", 4.2), ("4200 MM", 4.2), (".5 ft", 0.5 * ft), ("  9  ", 9 * ft)] {
            XCTAssertEqual(PlanLength.read(typed) ?? -1, meters, accuracy: 0.0001, typed)
        }
        for typed in ["", " ", "abc", "-4", "14 6 2", "4 m 20", "4 m 20 cm", "6 in 4 ft", "nan", "inf", "1e9", "4 miles", "1/0", "..", "1.2.3",
                      "999999999", String(repeating: "9", count: 400), "'", "4 4 m"] {
            XCTAssertNil(PlanLength.read(typed), typed)
        }
    }

    /// What is shown can be typed back, and whole and half inches are stored exactly.
    func testNothingIsLostOnTheWay() {
        for halves in 1...2000 {
            let meters = Double(halves) * inch / 2
            XCTAssertEqual(PlanLength.read(PlanLength.words(meters)) ?? -1, PlanLength.rounded(meters), accuracy: 1e-9)
            XCTAssertEqual(PlanLength.rounded(meters), meters, accuracy: 1e-9)
        }
    }

    // MARK: Walls

    func testMovingACornerTakesBothWallsAlong() throws {
        var plan = try cottage()
        try plan.moveEnd(WallEnd(1, .b), to: point(38, 4))
        assertSame(plan.wall(1)?.b, point(38, 4))
        assertSame(plan.wall(2)?.a, point(38, 4))
        // The wall across ended on the right one, which leans now: still on it.
        let across = try XCTUnwrap(plan.wall(5))
        XCTAssertLessThanOrEqual(try XCTUnwrap(plan.wall(2)).nearest(to: across.b).distance, DrawnPlan.touching)
    }

    func testMovingAWallStretchesItsNeighborsAndCarriesWhatEndsOnIt() throws {
        var plan = try cottage()
        try plan.moveWall(5, by: CGSize(width: 4 * ft, height: -2 * ft))     // across the middle: only up, it meets others
        assertSame(plan.wall(5)?.a, point(5, 13))
        assertSame(plan.wall(5)?.b, point(35, 13))
        assertSame(plan.wall(6)?.a, point(20, 13))                              // ended on it, and is longer now
        assertSame(plan.wall(6)?.b, point(20, 25))
        try plan.moveWall(1, by: CGSize(width: 0, height: -3 * ft))             // the top: both sides grow
        assertSame(plan.wall(2)?.a, point(35, 2))
        assertSame(plan.wall(4)?.b, point(5, 2))
        // A wall that ends on one that got longer stays where it was.
        assertSame(plan.wall(5)?.a, point(5, 13))
    }

    func testAWallByItselfMovesAnyWay() throws {
        var plan = DrawnPlan()
        let wall = try plan.addWall(from: point(5, 5), to: point(15, 5))
        XCTAssertFalse(plan.isJoined(wall))
        try plan.moveWall(wall, by: CGSize(width: 2 * ft, height: 3 * ft))
        assertSame(plan.wall(wall)?.a, point(7, 8))
        assertSame(plan.wall(wall)?.b, point(17, 8))
    }

    func testLengthDirectionAndDetaching() throws {
        var plan = try cottage()
        try plan.setLength(1, 28 * ft)
        assertSame(plan.wall(1)?.a, point(5, 5))
        assertSame(plan.wall(1)?.b, point(33, 5))
        assertSame(plan.wall(2)?.a, point(33, 5))
        try plan.setLength(1, 30 * ft, keeping: .b)
        assertSame(plan.wall(1)?.a, point(3, 5))
        var one = DrawnPlan()
        let wall = try one.addWall(from: point(20, 20), to: point(30, 20))
        try one.setDirection(wall, degrees: 90)
        assertSame(one.wall(wall)?.b, point(20, 30))
        try one.setDirection(wall, degrees: 180, keeping: .b)
        assertSame(one.wall(wall)?.a, point(30, 30))
        assertSame(one.wall(wall)?.b, point(20, 30))

        var apart = try cottage()
        XCTAssertTrue(apart.isJoined(WallEnd(1, .a)))
        try apart.detach(WallEnd(1, .a))
        assertSame(apart.wall(1)?.a, point(5.5, 5))
        assertSame(apart.wall(4)?.b, point(5, 5))
        XCTAssertFalse(apart.isJoined(WallEnd(1, .a)))
    }

    func testARefusedChangeChangesNothing() throws {
        var plan = try cottage()
        let before = plan
        assertThrows(.offPaper) { try plan.moveWall(1, by: CGSize(width: 0, height: -6 * ft)) }
        assertThrows(.offPaper) { try plan.moveEnd(WallEnd(1, .a), to: CGPoint(x: Double.nan, y: 1)) }
        assertThrows(.offPaper) { try plan.moveEnd(WallEnd(1, .a), to: CGPoint(x: Double.infinity, y: 1)) }
        assertThrows(.wallThere) { try plan.addWall(from: point(35, 5), to: point(5, 5)) }
        assertThrows(.wallTooShort) { try plan.addWall(from: point(6, 6), to: point(6, 6)) }
        assertThrows(.wallTooShort) { try plan.setLength(1, 0) }
        assertThrows(.wallTooShort) { try plan.setLength(1, .nan) }
        assertThrows(.thickness) { try plan.setThickness(1, 3) }
        assertThrows(.damaged) { try plan.moveWall(99, by: .zero) }
        assertThrows(.damaged) { try plan.removeWall(7) }
        assertThrows(.name) { try plan.addRoom(" \n ", at: point(6, 6)) }
        XCTAssertEqual(plan, before)
    }

    func testSplittingAWall() throws {
        var plan = try cottage()
        let gate = try plan.addOpening(.opening, on: 1, at: 25 * ft)
        let rest = try plan.splitWall(1, at: 15 * ft)
        assertSame(plan.wall(1)?.b, point(20, 5))
        assertSame(plan.wall(rest)?.a, point(20, 5))
        assertSame(plan.wall(rest)?.b, point(35, 5))
        XCTAssertEqual(plan.openings(on: 1).map(\.kind), [.window])
        XCTAssertEqual(plan.opening(gate)?.wall, rest)
        XCTAssertEqual(plan.opening(gate)?.at ?? 0, 10 * ft, accuracy: 0.0002)
        // The two are joined: the corner moves both.
        try plan.moveEnd(WallEnd(1, .b), to: point(20, 4))
        assertSame(plan.wall(rest)?.a, point(20, 4))
        assertThrows(.openingInTheWay) { try plan.splitWall(5, at: 8 * ft) }
        assertThrows(.wallTooShort) { try plan.splitWall(5, at: 0) }
        assertThrows(.wallTooShort) { try plan.splitWall(5, at: 30 * ft) }
    }

    func testDeletingAWallTakesItsDoorsOnly() throws {
        var plan = try cottage()
        try plan.removeWall(5)
        XCTAssertEqual(plan.openings.map(\.kind), [.window])
        assertSame(plan.wall(6)?.a, point(20, 15))
    }

    // MARK: Doors, windows and openings

    /// A door keeps its place when the wall is moved, or changed at the other end.
    func testADoorStaysPutWhenItsWallChanges() throws {
        var plan = try cottage()
        func spot() throws -> CGPoint {
            let door = try XCTUnwrap(plan.openings.first { $0.kind == .window })
            return try XCTUnwrap(plan.wall(door.wall)).point(at: door.at)
        }
        assertSame(try spot(), point(15, 5))
        try plan.setLength(1, 25 * ft)
        assertSame(try spot(), point(15, 5))
        try plan.moveEnd(WallEnd(1, .a), to: point(2, 5))
        assertSame(try spot(), point(15, 5))
        try plan.moveWall(1, by: CGSize(width: 0, height: -2 * ft))
        assertSame(try spot(), point(15, 3))
    }

    func testAWallCanNotGetShorterThanItsDoors() throws {
        var plan = DrawnPlan()
        let wall = try plan.addWall(from: point(5, 5), to: point(15, 5))
        try plan.addOpening(.door, on: wall, at: 9 * ft)
        try plan.setLength(wall, 4 * ft)                                // pushed back along it
        XCTAssertLessThanOrEqual(try XCTUnwrap(plan.openings.first).to, 4 * ft + DrawnPlan.touching)
        let before = plan
        assertThrows(.noRoomOnWall) { try plan.setLength(wall, 2 * ft) }
        XCTAssertEqual(plan, before)
    }

    func testDoorsFindRoomAndNeverOverlap() throws {
        var plan = DrawnPlan()
        let wall = try plan.addWall(from: point(5, 5), to: point(15, 5))
        let first = try plan.addOpening(.door, on: wall, at: 5 * ft)
        let second = try plan.addOpening(.window, on: wall, at: 5 * ft)
        XCTAssertNoThrow(try plan.check())
        try plan.slideOpening(second, to: 1.5 * ft)
        XCTAssertLessThan(try XCTUnwrap(plan.opening(second)).at, try XCTUnwrap(plan.opening(first)).at)
        try plan.slideOpening(second, to: 100 * ft)                      // past the door, to the far end
        XCTAssertGreaterThan(try XCTUnwrap(plan.opening(second)).at, try XCTUnwrap(plan.opening(first)).at)
        assertThrows(.noRoomOnWall) { try plan.changeOpening(second) { $0.width = 9 * self.ft } }
        assertThrows(.openingWidth) { try plan.changeOpening(second) { $0.width = 0.01 } }
        assertThrows(.openingWidth) { try plan.changeOpening(second) { $0.at = .nan } }
        try plan.changeOpening(second) { $0.kind = .opening; $0.wall = 99 }
        XCTAssertEqual(plan.opening(second)?.wall, wall, "it can't leave its wall")
        // A full wall says so instead of piling them up.
        XCTAssertThrowsError(try { while true { try plan.addOpening(.window, on: wall, at: 0) } }())
        XCTAssertNoThrow(try plan.check())
        XCTAssertEqual(plan.openings.count, 3)
    }

    // MARK: Scale and paper

    func testThisWallIsSixtyFeet() throws {
        var plan = try cottage()
        XCTAssertFalse(plan.measured)
        let before = plan
        XCTAssertEqual(try plan.setScale(1, is: 60 * ft), 2, accuracy: 0.0001)
        XCTAssertTrue(plan.measured)
        XCTAssertEqual(try XCTUnwrap(plan.wall(1)).length, 60 * ft, accuracy: 0.0002)
        XCTAssertEqual(plan.wall(1)?.thickness, before.wall(1)?.thickness)
        // Where everything is on the picture hasn't changed, so items placed on it are where they were.
        for (old, new) in zip(before.walls, plan.walls) {
            XCTAssertEqual(old.a.x / before.paper.width, new.a.x / plan.paper.width, accuracy: 1e-5)
            XCTAssertEqual(old.b.y / before.paper.height, new.b.y / plan.paper.height, accuracy: 1e-5)
        }
        for wrong in [0, -3, .nan, .infinity, 1e9, 0.0001] { assertThrows(.scale) { try plan.setScale(1, is: wrong) } }
    }

    /// Far too small and back again: what was joined still is.
    func testJointsSurviveTheRoundingOfASmallPlan() throws {
        var plan = DrawnPlan()
        let leaning = try plan.addWall(from: point(5, 5), to: point(42.3, 17.7))
        let host = try XCTUnwrap(plan.wall(leaning))
        let post = try plan.addWall(from: host.point(at: 7.13), to: point(11, 40))
        try plan.setScale(leaning, is: 1.5)
        try plan.setScale(leaning, is: 150)
        XCTAssertTrue(plan.isJoined(WallEnd(post, .a)))
    }

    func testMorePaperMovesTheItemsWithTheDrawing() throws {
        var plan = try cottage()
        let start = plan
        let corner = try XCTUnwrap(plan.wall(1)).a
        let item = CGPoint(x: corner.x / plan.paper.width, y: corner.y / plan.paper.height)     // on that corner
        try plan.addPaper(.left, 10 * ft)
        try plan.addPaper(.bottom, 5 * ft)
        try plan.trimPaper()
        try plan.setScale(1, is: 33 * ft)
        try plan.addPaper(.top, 4 * ft)
        let items = PaperMove(from: start, to: plan)
        let now = try XCTUnwrap(plan.wall(1)).a, moved = items.apply(item)
        XCTAssertEqual(moved.x * plan.paper.width, now.x, accuracy: 0.001)
        XCTAssertEqual(moved.y * plan.paper.height, now.y, accuracy: 0.001)
        XCTAssertFalse(items.isNothing)
        let back = PaperMove(from: plan, to: start).apply(moved)
        XCTAssertEqual(back.x, item.x, accuracy: 1e-5)
        XCTAssertEqual(back.y, item.y, accuracy: 1e-5)
        let before = plan
        assertThrows(.paperSize) { try plan.addPaper(.right, 1000) }
        assertThrows(.paperSize) { try plan.addPaper(.right, .nan) }
        XCTAssertEqual(plan, before)
        try plan.addPaper(.top, -4 * ft)
        XCTAssertEqual(plan.paper.height, before.paper.height - 4 * ft, accuracy: 0.001, "less again")
        assertThrows(.offPaper) { try plan.addPaper(.top, -4 * ft) }
    }

    func testTrimmingLeavesAMarginAndAnEmptyPlanAlone() throws {
        var plan = try cottage()
        try plan.trimPaper()
        XCTAssertEqual(plan.paper.width, 34 * ft, accuracy: 0.001)
        XCTAssertEqual(plan.paper.height, 24 * ft, accuracy: 0.001)
        var empty = DrawnPlan()
        try empty.trimPaper()
        XCTAssertEqual(empty, DrawnPlan())
    }

    /// A door that opens outward, and a name wider than its house, are on the paper too.
    func testTrimmingCutsNoDoorOrName() throws {
        var plan = DrawnPlan()
        let north = try plan.addWall(from: point(20, 20), to: point(28, 20))        // feet
        let door = try plan.addOpening(.door, on: north, at: 4 * ft)
        try plan.changeOpening(door) { $0.opensRight = false; $0.width = 3 * ft }    // up, out of the house
        try plan.addRoom("Breakfast and Homework Corner, Upstairs", at: point(24, 24))
        try plan.trimPaper()
        // Drawn on three times the paper, nothing of it falls outside the trimmed part.
        let scale = 40.0, width = Int(plan.paper.width * 3 * scale), height = Int(plan.paper.height * 3 * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: plan.paper.width * scale, y: Double(height) - plan.paper.height * scale)
        context.scaleBy(x: 1, y: -1)
        DrawnPlanPicture.draw(plan, in: context, scale: scale, look: .light)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let left = Int(plan.paper.width * scale), top = Int(plan.paper.height * scale)
        var outside = 0
        for y in 0..<height {
            for x in 0..<width where bytes[(y * width + x) * 4 + 3] > 20 {
                if x < left || x >= 2 * left || y < top || y >= 2 * top { outside += 1 }
            }
        }
        XCTAssertEqual(outside, 0)
        let once = plan
        try plan.trimPaper()
        XCTAssertEqual(plan, once, "trimmed is trimmed")
    }

    // MARK: Names

    func testRoomNames() throws {
        XCTAssertEqual(DrawnPlan.cleanName("  Sun\nporch\u{0007} "), "Sun porch")
        XCTAssertEqual(DrawnPlan.cleanName("a\u{202E}b"), "a b")
        XCTAssertEqual(DrawnPlan.cleanName(String(repeating: "x", count: 500)).count, DrawnPlan.mostName)
        XCTAssertLessThanOrEqual(DrawnPlan.cleanName("e" + String(repeating: "\u{0301}", count: 100_000)).unicodeScalars.count, 400)
        XCTAssertEqual(DrawnPlan.cleanName("Sala de estar \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"), "Sala de estar \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}")
        for name in ["Sun\nporch", String(repeating: "ab ", count: 40), "e" + String(repeating: "\u{0301}", count: 500)] {
            XCTAssertEqual(DrawnPlan.cleanName(DrawnPlan.cleanName(name)), DrawnPlan.cleanName(name))
        }
    }

    // MARK: The file

    private func stored(_ json: JSONValue) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(json))
    }

    func testTheFileGivesBackThePlan() throws {
        var plan = try cottage()
        try plan.changeOpening(8) { $0.hinge = .b; $0.opensRight = false }
        try plan.setScale(1, is: 31.37 * ft)
        let file = try stored(DrawnPlanFile.write(plan, picture: "Drawn plan x.png"))
        XCTAssertEqual(try DrawnPlanFile.read(file), plan)
        XCTAssertEqual(DrawnPlanFile.picture(file), "Drawn plan x.png")
        XCTAssertNil(DrawnPlanFile.picture(DrawnPlanFile.write(plan, picture: nil)))
        // Read and written again it is the same to the last letter, so it never looks changed.
        XCTAssertEqual(DrawnPlanFile.write(try DrawnPlanFile.read(file), picture: "Drawn plan x.png"), file)
    }

    /// Fields from a newer build survive this one's edits, on every part.
    func testUnknownFieldsAreKept() throws {
        var file = DrawnPlanFile.write(try cottage(), picture: nil)
        func add(_ list: String) {
            var items = file[list]!.array!
            for index in items.indices { items[index]["later"] = .string("\(list) \(index)") }
            file[list] = .array(items)
        }
        file["ceiling"] = .number(2.4)
        for list in ["walls", "openings", "rooms"] { add(list) }
        var plan = try DrawnPlanFile.read(file)
        try plan.moveWall(1, by: CGSize(width: 0, height: -1 * ft))
        try plan.slideOpening(7, to: 4 * ft)
        try plan.renameRoom(9, "Library")
        let half = try plan.splitWall(1, at: 20 * ft)
        let written = DrawnPlanFile.write(plan, picture: nil)
        XCTAssertEqual(written["ceiling"], .number(2.4))
        XCTAssertEqual(written["walls"]?.array?.first?["later"], .string("walls 0"))
        XCTAssertEqual(written["walls"]?.array?.first { $0["id"]?.int == half }?["later"], .string("walls 0"))
        XCTAssertEqual(written["openings"]?.array?.first?["later"], .string("openings 0"))
        XCTAssertEqual(written["rooms"]?.array?.first?["later"], .string("rooms 0"))
        XCTAssertEqual(written["rooms"]?.array?.first?["name"], .string("Library"))
    }

    /// One thing wrong anywhere, and the plan is refused as a whole rather than read by halves.
    func testDamagedAndHostileFilesAreRefused() throws {
        let good = DrawnPlanFile.write(try cottage(), picture: nil)
        XCTAssertNoThrow(try DrawnPlanFile.read(good))
        func refused(_ expected: DrawnPlanFile.Unreadable = .damaged, line: UInt = #line, _ change: (inout JSONValue) -> Void) {
            var file = good
            change(&file)
            XCTAssertThrowsError(try DrawnPlanFile.read(file), line: line) { XCTAssertEqual($0 as? DrawnPlanFile.Unreadable, expected, line: line) }
        }
        func part(_ file: inout JSONValue, _ list: String, _ key: String, _ value: JSONValue?, at index: Int = 0) {
            var items = file[list]!.array!
            items[index][key] = value
            file[list] = .array(items)
        }
        refused(.newer) { $0["format"] = .number(2) }
        refused(.newer) { part(&$0, "openings", "kind", .string("garage door")) }
        refused { $0 = .null }
        refused { $0 = .array([]) }
        refused { $0 = .string("{}") }
        for format: JSONValue? in [nil, .number(0), .number(-1), .string("1"), .number(.nan)] { refused { $0["format"] = format } }
        for list in ["walls", "openings", "rooms"] {
            refused { $0[list] = nil }
            refused { $0[list] = .array([.number(4)]) }
            refused { $0[list] = .object([:]) }
            refused { $0[list] = .array(Array(repeating: $0[list]!.array![0], count: 2)) }          // one number twice
            refused { $0[list] = .array(Array(repeating: .object([:]), count: 100_000)) }
        }
        for wrong: JSONValue in [.number(.infinity), .number(1e300), .number(-5), .string("3"), .null, .bool(true)] {
            refused { $0["paper"] = .array([wrong, .number(10)]) }
            refused { part(&$0, "walls", "a", .array([wrong, .number(2)])) }
            refused { part(&$0, "walls", "thickness", wrong) }
            refused { part(&$0, "openings", "at", wrong) }
            refused { part(&$0, "openings", "width", wrong) }
            refused { part(&$0, "openings", "wall", wrong) }
            refused { part(&$0, "rooms", "at", .array([.number(1), wrong])) }
            refused { part(&$0, "walls", "id", wrong) }
        }
        refused { part(&$0, "walls", "a", .array([.number(1), .number(1), .number(1)])) }
        refused { part(&$0, "walls", "id", .number(1.5)) }
        refused { part(&$0, "walls", "a", $0["walls"]!.array![0]["b"]) }                            // no length
        refused { part(&$0, "openings", "wall", .number(42)) }                                      // on no wall
        refused { part(&$0, "openings", "at", .number(0)) }                                         // half off its wall
        refused { file in                                                                           // one over the other
            var second = file["openings"]!.array![0]
            second["id"] = .number(50)
            file["openings"] = .array([file["openings"]!.array![0], second])
        }
        refused { part(&$0, "rooms", "name", .string("two\nlines")) }
        refused { part(&$0, "rooms", "name", .string("")) }
        refused { part(&$0, "rooms", "name", .string(String(repeating: "x", count: 1000))) }
    }

    func testLimits() throws {
        var plan = DrawnPlan(paper: CGSize(width: 300, height: 300))
        for index in 0..<DrawnPlan.mostWalls {
            try plan.addWall(from: CGPoint(x: 1, y: Double(index) * 0.9 + 1), to: CGPoint(x: 290, y: Double(index) * 0.9 + 1))
        }
        assertThrows(.tooMany("walls", DrawnPlan.mostWalls)) { try plan.addWall(from: point(1, 1), to: point(1, 9)) }
        assertThrows(.tooMany("walls", DrawnPlan.mostWalls)) { try plan.splitWall(1, at: 9) }
        for index in 0..<DrawnPlan.mostOpenings { try plan.addOpening(.window, on: 1 + index, at: 100) }
        assertThrows(.tooMany("doors, windows and openings", DrawnPlan.mostOpenings)) { try plan.addOpening(.door, on: 1, at: 20) }
        for index in 0..<DrawnPlan.mostRooms { try plan.addRoom("Room number \(index), with a long name indeed", at: CGPoint(x: 100, y: Double(index))) }
        assertThrows(.tooMany("rooms", DrawnPlan.mostRooms)) { try plan.addRoom("Attic", at: .zero) }
        // The fullest plan there can be still fits a shared layout many times over (2 MB in the plugin).
        XCTAssertLessThan(try JSONEncoder().encode(DrawnPlanFile.write(plan, picture: nil)).count, 70_000)
    }

    func testTheFrameIsHeldToItsLimits() throws {
        for bad: JSONValue in [.array([.number(0), .number(0)]), .array([.number(0), .number(0), .number(0)]), .string("x"),
                               .array([.number(1e300), .number(0), .number(1)]), .array([.number(0), .string("0"), .number(1)])] {
            guard case .object(var file) = DrawnPlanFile.write(try cottage(), picture: nil) else { return XCTFail() }
            file["frame"] = bad
            XCTAssertThrowsError(try DrawnPlanFile.read(.object(file)))
            file["frame"] = nil
            XCTAssertEqual(try DrawnPlanFile.read(.object(file)).frame, DrawnPlan.Frame())
        }
    }

    // MARK: Anything, in any order

    /// Thousands of changes picked at random, nonsense among them: whatever is accepted is a plan the file takes, and
    /// what is refused changes nothing.
    func testRandomEditsAlwaysLeaveAPlanThatCanBeStored() throws {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
        }
        for seed in 1...6 {
            var dice = Dice(state: UInt64(seed) &* 0x9E3779B97F4A7C15)
            var plan = try cottage()
            var taken = 0
            func spot() -> CGPoint {
                CGPoint(x: Double.random(in: -1...plan.paper.width + 1, using: &dice), y: Double.random(in: -1...plan.paper.height + 1, using: &dice))
            }
            for _ in 0..<700 {
                let before = plan
                let wall = plan.walls.randomElement(using: &dice)?.id ?? 0, opening = plan.openings.randomElement(using: &dice)?.id ?? 0
                let end = WallEnd(wall, Bool.random(using: &dice) ? .a : .b)
                let some = Double.random(in: -2...12, using: &dice)
                do {
                    switch Int.random(in: 0..<16, using: &dice) {
                    case 0, 1:
                        let from = PlanSnap.of(spot(), on: plan, reach: 0.5).point
                        try plan.addWall(from: from, to: PlanSnap.of(spot(), on: plan, from: from, reach: 0.5).point)
                    case 2: try plan.moveEnd(end, to: PlanSnap.of(spot(), on: plan, reach: 0.5).point)
                    case 3: try plan.moveEnd(end, to: spot(), alone: true)
                    case 4, 5: try plan.moveWall(wall, by: CGSize(width: some / 4, height: some / 3))
                    case 6: try plan.splitWall(wall, at: some)
                    case 7 where plan.walls.count > 12: try plan.removeWall(wall)
                    case 8: try plan.addOpening(.allCases.randomElement(using: &dice)!, on: wall, at: some)
                    case 9: try plan.slideOpening(opening, to: some)
                    case 10: try plan.changeOpening(opening) { $0.width = some / 3; $0.at += 0.1 }
                    case 11: try plan.setLength(wall, some, keeping: end.end)
                    case 12: try plan.setDirection(wall, degrees: some * 40, keeping: end.end)
                    case 13: try plan.setScale(wall, is: some)
                    case 14: try plan.addPaper(.allCases.randomElement(using: &dice)!, some)
                    case 15: if Bool.random(using: &dice) { try plan.trimPaper() } else { try plan.detach(end) }
                    default: continue
                    }
                    taken += 1
                } catch {
                    XCTAssertTrue(error is PlanProblem)
                    XCTAssertEqual(plan, before)
                }
                let file = DrawnPlanFile.write(plan, picture: nil)
                let read = try DrawnPlanFile.read(file)
                XCTAssertEqual(DrawnPlanFile.write(read, picture: nil), file)
                XCTAssertEqual(read, plan, "what is in memory is what is stored")
            }
            XCTAssertGreaterThan(taken, 150)
        }
    }
}
