#if os(macOS)
import AppKit
import XCTest
@testable import IndigoHomeCore

/// "Find Walls": the request and its faults, what is made of the answer, checking it, and adding it in one step.
@MainActor
final class PlanFindingTests: SharedHouseTestCase {
    // MARK: A stand-in for the plugin

    private var asked: [(action: String, job: String)] = []
    private var sentBytes = 0
    private var answers: [(String) throws -> (Int, String)] = []
    private var clock = Date(timeIntervalSince1970: 1_000_000)
    private var pauses = 0
    private var held: CheckedContinuation<Void, Never>?
    private var holds = false

    override func setUp() async throws {
        try await super.setUp()
        TestingFeatures.shared.start(demo: false, mayChange: { true }, willSwitchOff: { _ in })
        TestingFeatures.shared.set(.drawnPlans, true)
        (asked, answers, pauses, holds, sentBytes) = ([], [], 0, false, 0)
    }

    override func tearDown() async throws {
        TestingFeatures.shared.set(.drawnPlans, false)
        try await super.tearDown()
    }

    /// Answers `answers` in turn; the last one again and again. The stop is only noted.
    private var link: PlanFinding.Link {
        var link = PlanFinding.Link(ask: { action, query, body in
            let job = query["job"] ?? body?["job"] as? String ?? ""
            self.asked.append((action, job))
            if action == "plan_find_stop" { return (Data("{}".utf8), 200) }
            if let picture = body?["picture"] as? String { self.sentBytes = Data(base64Encoded: picture)?.count ?? 0 }
            let answer = try (self.answers.count > 1 ? self.answers.removeFirst() : self.answers[0])(action)
            return (Data(answer.1.utf8), answer.0)
        }, check: { try self.plugin.check($0, $1) })
        link.pause = { seconds in
            self.pauses += 1
            self.clock += seconds
            if self.holds { await withCheckedContinuation { self.held = $0 } }
            try Task.checkCancellation()
            await Task.yield()
        }
        link.now = { self.clock }
        link.words = { _ in [] }
        return link
    }
    private lazy var plugin = CompanionPlugin(indigo: indigo)

    private func says(_ state: String, _ more: String = "") -> (String) throws -> (Int, String) {
        { _ in (200, "{\"state\": \"\(state)\"\(more)}") }
    }
    private func drops(_ code: URLError.Code = .networkConnectionLost) -> (String) throws -> (Int, String) { { _ in throw URLError(code) } }
    private static func file(_ name: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Server/tests/\(name)").standardizedFileURL, encoding: .utf8)
    }
    private func done() throws -> (String) throws -> (Int, String) { says("done", ", \"found\": \(try Self.file("found_plan.json"))") }
    private func found() throws -> FoundPlan { try FoundPlan.read(JSONDecoder().decode(JSONValue.self, from: Data(Self.file("found_plan.json").utf8))) }
    private func actions() -> [String] { asked.map(\.action) }

    private func fails(_ words: String, _ test: String = "", line: UInt = #line) async {
        do {
            _ = try await PlanFinding(link).find(Data("picture".utf8))
            XCTFail("should have failed", line: line)
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(words), error.localizedDescription, line: line)
        }
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(asked.last?.action, "plan_find_stop", "the plugin is always told", line: line)
    }

    /// A picture: white, with a black bar at the top of its right half.
    private func picture(_ width: Int = 880, _ height: Int = 700) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(.black)
        context.fill(CGRect(x: width / 2, y: height / 2 - 5, width: width * 2 / 5, height: 10))
        return FloorplanImageLoader.encode(context.makeImage()!, type: "public.png")!
    }

    // MARK: The request

    func testSendsOnceAndAsksUntilItIsDone() async throws {
        answers = [says("settingUp"), says("working"), says("working"), try done()]
        let finding = PlanFinding(link)
        let found = try await finding.find(Data("picture".utf8))
        XCTAssertEqual(found.plan.walls.count, 8)
        XCTAssertEqual(found.plan.openings.count, 12)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(actions(), ["plan_find", "plan_found", "plan_found", "plan_found", "plan_find_stop"])
        XCTAssertEqual(Set(asked.map(\.job)).count, 1)
        XCTAssertNotNil(UUID(uuidString: asked[0].job))
    }

    func testADroppedConnectionIsWaitedFor() async throws {
        // The answer to the start is lost: it is asked about, not sent again, as the plugin has it.
        answers = [drops(.timedOut), drops(.notConnectedToInternet), says("working"), drops(), try done()]
        _ = try await PlanFinding(link).find(Data("picture".utf8))
        XCTAssertEqual(actions().prefix(5), ["plan_find", "plan_found", "plan_found", "plan_found", "plan_found"])
        // The start itself was lost: the plugin doesn't know it, and gets it again under the same name.
        for _ in 0..<5 { await Task.yield() }
        asked = []
        answers = [drops(), { _ in (404, "{\"error\": \"none\"}") }, try done()]
        _ = try await PlanFinding(link).find(Data("picture".utf8))
        XCTAssertEqual(actions().prefix(3), ["plan_find", "plan_found", "plan_find"])
        XCTAssertEqual(Set(asked.map(\.job)).count, 1)
    }

    func testGivingUp() async throws {
        answers = [drops()]
        await fails("couldn\u{2019}t be reached")
        XCTAssertLessThan(pauses, 200)
        // The plugin has been restarted: it doesn't know the picture any more.
        answers = [says("working"), { _ in (404, "{\"error\": \"none\"}") }]
        await fails("lost track")
        answers = [says("working")]
        await fails("in time")
    }

    /// This device slept (the clock ran on, nothing was asked): the first failures after that aren't three minutes of them.
    func testADeviceThatSleptGoesOn() async throws {
        func slept(_ then: @escaping (String) throws -> (Int, String)) -> (String) throws -> (Int, String) {
            { action in
                self.clock += 3600
                return try then(action)
            }
        }
        answers = [says("working"), slept(drops(.networkConnectionLost)), drops(.notConnectedToInternet), drops(), says("working"), try done()]
        _ = try await PlanFinding(link).find(Data("picture".utf8))
        // Asleep in the middle of failing, too, and before the first answer.
        answers = [slept(drops()), drops(), slept(drops()), drops(), slept(drops()), says("working"), try done()]
        _ = try await PlanFinding(link).find(Data("picture".utf8))
        // Nor is it time the Indigo Mac has worked.
        answers = [says("working"), slept(says("working")), slept(drops()), says("working"), try done()]
        _ = try await PlanFinding(link).find(Data("picture".utf8))
        // Failing for three minutes awake is the end, and so is failing again and again between naps.
        let before = clock
        answers = [says("working"), drops()]
        await fails("couldn\u{2019}t be reached")
        XCTAssertEqual(clock.timeIntervalSince(before), PlanFinding.mostWaiting, accuracy: 10)
        answers = [slept(drops())]
        pauses = 0
        await fails("couldn\u{2019}t be reached")
        XCTAssertLessThanOrEqual(pauses, PlanFinding.mostTries)
    }

    /// The Reflector, or Indigo while it starts the plugin again, answers without a reason: asked again a few times.
    func testAGatewaysErrorIsTriedAgain() async throws {
        let gateway: (String) throws -> (Int, String) = { _ in (502, "<html>Bad Gateway</html>") }, off: (String) throws -> (Int, String) = { _ in (503, "") }
        answers = [gateway, { _ in (404, "{\"error\": \"none\"}") }, says("working"), gateway, off, { _ in (504, "") }, says("working"), gateway, try done()]
        _ = try await PlanFinding(link).find(Data("picture".utf8))
        answers = [says("working"), gateway]
        pauses = 0
        await fails("HTTP 502")
        XCTAssertLessThan(pauses, 10)
        // A reason from the plugin is an answer.
        asked = []
        answers = [{ _ in (503, "{\"error\": \"The House Touch plugin is stopping.\"}") }]
        await fails("is stopping")
        XCTAssertEqual(actions(), ["plan_find", "plan_find_stop"])
    }

    func testWhatThePluginRefusesIsSaid() async throws {
        answers = [{ _ in (409, "{\"error\": \"The Indigo Mac is already reading another picture.\"}") }]
        await fails("already reading")
        answers = [{ _ in (403, "{\"error\": \"Not allowed.\", \"notAllowed\": true}") }]
        await fails("Not allowed")
        answers = [{ _ in (503, "") }]
        await fails("turned off")
        answers = [says("failed", ", \"message\": \"Too long to read.\"")]
        await fails("Too long to read")
        answers = [{ _ in (200, "<html>") }]
        await fails("couldn\u{2019}t read that picture")
        answers = [says("done")]
        await fails("couldn\u{2019}t read that picture")
        answers = [says("done", ", \"found\": {\"format\": 1, \"nothing\": \"noWalls\", \"warnings\": []}")]
        await fails("No walls were found")
        answers = [drops(.serverCertificateUntrusted)]
        await fails("-1202")
        XCTAssertEqual(actions().suffix(2), ["plan_find", "plan_find_stop"])
    }

    func testTheRequestSaysWhoAsks() { XCTAssertTrue(CompanionPlugin.checkedActions.contains("plan_find")) }

    func testWhichPluginsCan() {
        for (version, can) in [("0.23.0", false), ("0.24.0", true), ("1.0", true), ("", false)] {
            XCTAssertEqual(CompanionPlugin.version(version, atLeast: [0, 24, 0]), can, version)
        }
    }

    // MARK: The answer

    func testAnAnswerTheDrawingScreenCouldntUseIsRefusedWhole() throws {
        let good = try JSONDecoder().decode(JSONValue.self, from: Data(Self.file("found_plan.json").utf8))
        func with(_ key: String, _ value: JSONValue?) -> JSONValue {
            var file = good.object!
            file[key] = value
            return .object(file)
        }
        let turned: JSONValue = .object(["width": .number(800), "height": .number(600), "turned": .number(90)])
        for bad in [.null, .object([:]), with("format", .number(2)), with("picture", nil), with("picture", turned), with("plan", nil),
                    with("plan", .object(["format": .number(1)])), with("nothing", .string("tomorrow"))] as [JSONValue] {
            XCTAssertThrowsError(try FoundPlan.read(bad))
        }
        // Words and fields of a later finder change nothing, and what it says nothing about is unsure.
        var later = try FoundPlan.read(with("warnings", .array([.string("tomorrow"), .number(3)])))
        XCTAssertEqual(later.remarks, [])
        later = try FoundPlan.read(with("found", .object(["1": .string("x"), "b": .null])))
        XCTAssertTrue(later.notes.isEmpty)
        XCTAssertTrue(FoundPlan.isUnsure(nil, nil))
        XCTAssertEqual(FoundPlan.doubts(["loose", "tomorrow"]), ["it doesn\u{2019}t meet another wall"])
    }

    /// Every reason the finder can give against something is said in words.
    func testEveryDoubtOfTheFinderHasWords() throws {
        let finder = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Server/Indigo Home.indigoPlugin/Contents/Server Plugin/plan_finder/find_plan.py").standardizedFileURL, encoding: .utf8)
        func codes(_ name: String) throws -> [String] {
            let list = try XCTUnwrap(finder.range(of: "\n\(name) = \\([^)]*\\)", options: .regularExpression))
            return finder[list].split(separator: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        }
        let against = try codes("AGAINST")
        XCTAssertGreaterThan(against.count, 10)
        for code in against { XCTAssertEqual(FoundPlan.doubts([code]).count, 1, code) }
        for code in try codes("FOR") { XCTAssertEqual(FoundPlan.doubts([code]), [], code) }
    }

    // MARK: The picture

    func testThePictureIsSentSmallerAndBare() throws {
        let sent = try XCTUnwrap(PlanFinding.toSend(picture(5000, 1000)))
        let image = try XCTUnwrap(FloorplanImageLoader.downscaled(sent, maxPixels: 10_000))
        XCTAssertEqual([image.width, image.height], [2400, 480])
        XCTAssertNil(PlanFinding.toSend(Data("no picture".utf8)))
    }

    func testTurningIsClockwise() throws {
        let turned = try XCTUnwrap(PlanFinding.turned(picture(), by: 30))
        let image = NSBitmapImageRep(data: turned)!
        XCTAssertEqual([image.pixelsWide, image.pixelsHigh], [880, 700])
        func dark(_ x: Double, _ y: Double) -> Bool { image.colorAt(x: Int(x), y: Int(y))!.usingColorSpace(.deviceRGB)!.redComponent < 0.5 }
        // The bar ran from the middle to the right; now 30 degrees down from that.
        XCTAssertTrue(dark(440 + 200 * cos(.pi / 6), 350 + 200 * sin(.pi / 6)))
        XCTAssertFalse(dark(440 + 200 * cos(.pi / 6), 350 - 200 * sin(.pi / 6)))
        XCTAssertFalse(dark(2, 2))
    }

    // MARK: Checking

    private func session() async throws -> DrawnPlanSession {
        try await begin(by: .kid)
        let session = DrawnPlanSession(name: "Cabin", in: layout)
        let taken = await session.trace(picture())
        XCTAssertTrue(taken)
        return session
    }

    private func wait(_ session: DrawnPlanSession) async throws {
        for _ in 0..<2000 where session.finding != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(session.finding)
    }

    func testFromThePictureToTheDrawingInOneStep() async throws {
        let session = try await session()
        let before = session.editor.settled, trace = session.editor.trace
        answers = [says("working"), try done()]
        session.findWalls(link)
        XCTAssertNotNil(session.finding)
        session.findWalls(link)             // a second one while the first is going on does nothing
        try await wait(session)
        XCTAssertEqual(actions().filter { $0 == "plan_find" }.count, 1)
        XCTAssertGreaterThan(sentBytes, 100)
        let check = try XCTUnwrap(session.check, session.findingProblem ?? "")
        XCTAssertTrue(session.active === check.editor)
        XCTAssertEqual(session.editor.settled, before, "nothing is in the drawing yet")
        XCTAssertEqual(session.editor.trace, trace)
        XCTAssertEqual(check.summary, "8 walls, 5 doors, 6 windows, and 1 opening")
        // An empty drawing takes the guessed scale, so that the doors are door-sized.
        let door = try XCTUnwrap(check.editor.plan.openings.first { $0.kind == .door })
        XCTAssertEqual(door.width, 0.81, accuracy: 0.1)
        XCTAssertNotEqual(session.tracePicture?.size, .zero)

        let wall = try XCTUnwrap(session.addFound())
        XCTAssertNil(session.check)
        let plan = session.editor.settled
        XCTAssertNoThrow(try plan.check())
        XCTAssertEqual([plan.walls.count, plan.openings.count], [8, 12])
        XCTAssertEqual(plan.wall(wall)?.length, plan.walls.map(\.length).max())
        XCTAssertFalse(plan.measured)
        // The picture lies straight under them now, as another file.
        XCTAssertNotEqual(session.editor.trace?.file, trace?.file)
        XCTAssertNotNil(session.tracePicture)
        // Where each wall was found on the picture is where it lies on the picture to trace.
        let found = try found(), lies = try XCTUnwrap(session.editor.trace)
        for (one, other) in zip(found.plan.walls, plan.walls) {
            XCTAssertEqual(one.a.x / found.plan.paper.width, (other.a.x - lies.x) / lies.width, accuracy: 1e-3)
            XCTAssertEqual(one.b.y / found.plan.paper.height, (other.b.y - lies.y) / lies.height, accuracy: 1e-3)
        }
        session.editor.undo()
        XCTAssertEqual(session.editor.settled, before)
        XCTAssertEqual(session.editor.trace, trace)
        XCTAssertNotNil(session.tracePicture)
        session.editor.redo()
        XCTAssertEqual(session.editor.settled, plan)
        // The scale is the person's to give.
        session.editor.setScale(wall, is: 12)
        XCTAssertTrue(session.editor.settled.measured)
    }

    func testStopping() async throws {
        let session = try await session()
        holds = true
        answers = [says("working")]
        session.findWalls(link)
        for _ in 0..<500 where held == nil { try await Task.sleep(for: .milliseconds(5)) }
        session.stopFinding()
        XCTAssertNil(session.finding)
        held?.resume()
        for _ in 0..<500 where actions().last != "plan_find_stop" { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(actions().last, "plan_find_stop")
        XCTAssertNil(session.check)
        XCTAssertNil(session.findingProblem)
        XCTAssertTrue(session.editor.settled.walls.isEmpty)
    }

    func testAProblemIsSaidAndThePictureHasToBeTheSame() async throws {
        let session = try await session()
        answers = [says("failed", ", \"message\": \"Too long to read.\"")]
        session.findWalls(link)
        try await wait(session)
        XCTAssertEqual(session.findingProblem, "Too long to read.")
        answers = [try done()]
        session.findWalls(link)
        session.removeTrace()
        try await wait(session)
        XCTAssertNil(session.check)
        XCTAssertTrue(session.findingProblem?.contains("was changed") == true)
        session.findWalls(link)
        XCTAssertNil(session.finding, "no picture, nothing to send")
    }

    private func searching(_ session: DrawnPlanSession) async throws {
        holds = true
        session.findWalls(link)
        for _ in 0..<1000 where held == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(held)
        holds = false
    }

    func testAnotherPictureDuringTheSearch() async throws {
        let session = try await session()
        answers = [says("working"), try done()]
        try await searching(session)
        let taken = await session.trace(picture(600, 900))
        XCTAssertTrue(taken)
        let new = session.editor.trace
        held?.resume()
        try await wait(session)
        XCTAssertNil(session.check)
        XCTAssertTrue(session.findingProblem?.contains("was changed") == true)
        XCTAssertEqual(session.editor.trace, new)
    }

    /// The picture was chosen first, and is ready only after the answer has come: the newer picture stays.
    func testAPictureChosenJustBeforeTheAnswer() async throws {
        let session = try await session(), other = picture(600, 900)
        let old = try XCTUnwrap(session.editor.trace)
        let choosing = Task { await session.trace(other) }
        await Task.yield()
        XCTAssertEqual(session.editor.trace, old, "still being read")
        try session.take(found(), [], nil, for: old)
        XCTAssertNotNil(session.check)
        let taken = await choosing.value
        XCTAssertTrue(taken)
        XCTAssertNil(session.check)
        XCTAssertTrue(session.findingProblem?.contains("was changed") == true)
        XCTAssertNotEqual(session.editor.trace?.file, old.file)
        XCTAssertEqual(session.tracePicture?.size.width, 600)
        XCTAssertNil(session.addFound())
        XCTAssertEqual(session.tracePicture?.size.width, 600)
    }

    func testAResetDuringTheSearch() async throws {
        let session = try await session()
        answers = [says("working"), try done()]
        try await searching(session)
        layout.forgetHouse()
        held?.resume()
        try await wait(session)
        XCTAssertNil(session.check)
        XCTAssertNil(session.findingProblem, "nothing of the old house is said")
        XCTAssertTrue(session.editor.settled.walls.isEmpty)
        XCTAssertEqual(actions().last, "plan_find_stop")
    }

    func testDoneStopsTheSearch() async throws {
        let session = try await session()
        session.editor.change { try $0.addWall(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 4, y: 1)) }
        answers = [says("working"), try done()]
        try await searching(session)
        _ = await session.finish(in: layout, using: indigo, pictures: nil)
        XCTAssertNil(session.finding)
        held?.resume()
        for _ in 0..<500 where actions().last != "plan_find_stop" { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(actions(), ["plan_find", "plan_find_stop"])
        XCTAssertNil(session.check)
        XCTAssertEqual(session.editor.settled.walls.count, 1)
    }

    func testLeavingDropsWhatIsNotAdded() async throws {
        let session = try await session()
        try session.take(found(), [], picture(), for: try XCTUnwrap(session.editor.trace))
        XCTAssertNotNil(session.check)
        session.keepForLater()
        XCTAssertNil(session.check)
        let again = DrawnPlanDrafts(demo: false).draft(of: session.area)
        XCTAssertEqual(again?.drawing?.walls.count, 0)
    }

    func testWhatIsUnsureStaysMarkedUntilItIsLookedAt() async throws {
        let session = try await session()
        var found = try found()
        let door = try XCTUnwrap(found.plan.openings.first { $0.kind == .door }), window = try XCTUnwrap(found.plan.openings.first { $0.kind == .window })
        let wall = found.plan.walls[0]
        for id in found.notes.keys { found.notes[id]?.sure = 0.95 }
        found.notes[wall.id] = .init(sure: 0.6, why: ["joinedOne", "oddThickness"], part: 1)
        found.notes[door.id] = .init(sure: 0.75, why: ["leaf"], part: 1)
        found.notes[window.id] = .init(sure: 0.75, why: ["line"], part: 1)
        try session.take(found, [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertEqual(check.unsure, [.wall(wall.id), .opening(door.id)])
        XCTAssertEqual(check.doubt(.wall(wall.id)), "Unsure: only one end meets another wall and it isn\u{2019}t as thick as the others.")
        XCTAssertNil(check.doubt(.opening(window.id)))
        check.selectNextUnsure()
        XCTAssertEqual(check.editor.selection, .wall(wall.id))
        check.selectNextUnsure()
        XCTAssertEqual(check.editor.selection, .opening(door.id))
        check.selectNextUnsure()
        XCTAssertEqual(check.editor.selection, .wall(wall.id))
        check.isRight(.wall(wall.id))
        check.editor.change { try $0.changeOpening(door.id) { $0.kind = .opening } }
        XCTAssertEqual(check.unsure, [])
        check.editor.undo()
        XCTAssertEqual(check.unsure, [.opening(door.id)])
        check.leaveOutUnsure()
        XCTAssertNil(check.editor.plan.opening(door.id))
        XCTAssertEqual(check.editor.plan.openings.count, 11)
        XCTAssertTrue(check.hasChanges)
        check.editor.undo()
        XCTAssertEqual(check.editor.plan.openings.count, 12)
    }

    /// The number of something deleted goes to the next thing drawn, its doubt doesn't.
    func testWhatIsDrawnWhileCheckingIsNeverUnsure() async throws {
        let session = try await session()
        var found = try found()
        let last = try XCTUnwrap(found.plan.openings.max { $0.id < $1.id })
        XCTAssertGreaterThan(last.id, found.plan.walls.map(\.id).max()!)
        for id in found.notes.keys { found.notes[id]?.sure = 0.95 }
        found.notes[last.id] = .init(sure: 0.3, why: [], part: 1)
        try session.take(found, [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertEqual(check.unsure, [.opening(last.id)])
        let drawn = check.drawings.map(\.walls)
        check.editor.change { try $0.removeOpening(last.id) }
        var new: Int?
        check.editor.change { new = try $0.addWall(from: CGPoint(x: 0.2, y: 0.2), to: CGPoint(x: 1.2, y: 0.2)) }
        XCTAssertEqual(new, last.id)
        XCTAssertEqual(check.unsure, [])
        XCTAssertEqual(check.drawings.map(\.walls), drawn)
        check.editor.undo()
        check.editor.change { new = try $0.addRoom("Den", at: CGPoint(x: 1, y: 1)) }
        XCTAssertEqual(new, last.id)
        XCTAssertEqual(check.unsure, [])
    }

    func testOneOfSeveralDrawingsCanBeLeftOut() async throws {
        let session = try await session()
        var found = try found()
        for wall in found.plan.walls.suffix(3) { found.notes[wall.id]?.part = 2 }
        found.parts = 2
        try session.take(found, [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertEqual(check.remarks, ["The picture shows 2 drawings."])
        XCTAssertEqual(check.drawings.map(\.walls), [5, 3])
        check.leaveOut(drawing: 2)
        XCTAssertEqual(check.drawings.map(\.part), [1])
        XCTAssertEqual(check.editor.plan.walls.count, 5)
    }

    func testOnADrawingThatHasWallsTheScaleStaysAndNothingComesTwice() async throws {
        let session = try await session()
        let trace = try XCTUnwrap(session.editor.trace)
        try session.take(found(), [], nil, for: trace)
        _ = session.addFound()
        let first = try XCTUnwrap(session.editor.settled.walls.first)
        session.editor.setScale(first.id, is: first.length * 2)
        session.editor.change { try $0.removeWall(first.id) }
        let before = session.editor.settled
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        let new = check.editor.plan.walls.filter { check.isNew(.wall($0.id)) }
        XCTAssertEqual(new.count, 1)
        XCTAssertTrue(check.summary.hasPrefix("1 wall"), check.summary)
        XCTAssertEqual(check.says(.wall(before.walls[0].id)), "On the plan already. Change it after Add.")
        XCTAssertEqual(check.remarks, ["7 walls and 10 doors, windows or openings that were found are on the plan already and left out."])
        XCTAssertEqual(new.first?.length ?? 0, first.length * 2, accuracy: 0.01)
        XCTAssertNil(session.addFound(), "it has a real scale: nothing to ask")
        XCTAssertEqual(session.editor.settled.paper, before.paper)
        XCTAssertEqual(session.editor.settled.walls.count, 8)
        XCTAssertThrowsError(try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace)))
        XCTAssertNil(session.check)
    }

    func testWhatHasNoPlaceOnThePaperIsLeftOut() async throws {
        let session = try await session()
        session.editor.change { try $0.addWall(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1.3, y: 1)) }
        session.editor.changeTrace { $0?.x += 8 }
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertLessThan(check.editor.plan.walls.count, 8)
        XCTAssertTrue(check.remarks[0].contains("beside the paper"))
        XCTAssertNoThrow(try check.editor.plan.check())
    }

    func testMoreThanAPlanHoldsIsSaidAndNothingIsLost() async throws {
        let session = try await session()
        session.editor.change { plan in
            for row in 0..<295 { try plan.addWall(from: CGPoint(x: 0.1, y: 0.04 * Double(row) + 0.01), to: CGPoint(x: 0.2, y: 0.04 * Double(row) + 0.01)) }
        }
        let before = session.editor.settled
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertTrue(check.remarks.contains("There was more than a plan can hold; the rest was left out."), "\(check.remarks)")
        _ = session.addFound()
        XCTAssertEqual(session.editor.settled.walls.count, 300)
        XCTAssertEqual(Array(session.editor.settled.walls.prefix(295)), before.walls)
    }

    // MARK: On walls that are drawn already

    /// Where the hinges and the open leaf's end are on the paper: the same however the wall runs.
    private func swings(_ plan: DrawnPlan) -> [[Double]] {
        plan.openings.compactMap { opening in
            guard let wall = plan.wall(opening.wall) else { return nil }
            let hinge = wall.point(at: opening.hinge == .a ? opening.from : opening.to), side = opening.opensRight ? 1.0 : -1
            let along = CGPoint(x: (wall.b.x - wall.a.x) / wall.length, y: (wall.b.y - wall.a.y) / wall.length)
            return (opening.kind == .door ? [hinge.x, hinge.y, hinge.x - along.y * side * opening.width, hinge.y + along.x * side * opening.width]
                : [wall.point(at: opening.at).x, wall.point(at: opening.at).y, 0, 0]).map { ($0 * 50).rounded() / 50 }
        }.sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// A drawing with the walls that will be found, and what the same picture gives on it.
    private func drawn(_ session: DrawnPlanSession, _ change: (inout DrawnPlan) throws -> Void) throws -> DrawnPlan {
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        _ = session.addFound()
        let all = session.editor.settled
        XCTAssertTrue(session.editor.change(change))
        return all
    }

    func testDoorsAreOfferedOnWallsThatAreThere() async throws {
        for turned in [false, true] {
            let session = try await session()
            let all = try drawn(session) { plan in
                plan.openings = []
                if turned { plan.walls = plan.walls.map { DrawnPlan.Wall(id: $0.id, a: $0.b, b: $0.a, thickness: $0.thickness) } }
            }
            let walls = session.editor.settled.walls
            try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
            let check = try XCTUnwrap(session.check)
            XCTAssertEqual(check.summary, "5 doors, 6 windows, and 1 opening")
            XCTAssertFalse(check.addsNothing)
            XCTAssertNil(check.says(.wall(walls[0].id)).flatMap { $0.hasPrefix("Unsure") ? $0 : nil })
            XCTAssertNotNil(session.addFound(), "the scale is still a guess")
            let now = session.editor.settled
            XCTAssertEqual(now.walls, walls)
            XCTAssertEqual(now.openings.count, 12)
            for (one, other) in zip(swings(now), swings(all)) {
                for (x, y) in zip(one, other) { XCTAssertEqual(x, y, accuracy: 0.05, "turned \(turned)") }
            }
            session.editor.undo()
            XCTAssertEqual(session.editor.settled.openings.count, 0)
        }
    }

    func testWhatDoesNotFitOnAWallThatIsThereIsSaid() async throws {
        let session = try await session()
        var cut: DrawnPlan.Opening?
        _ = try drawn(session) { plan in
            // One wall becomes two, which meet in the middle of where a door was.
            let door = plan.openings.first { $0.kind == .door }!
            plan.openings.removeAll { $0.id == door.id }
            try plan.splitWall(door.wall, at: door.at)
            cut = door
        }
        XCTAssertNotNil(cut)
        XCTAssertThrowsError(try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))) {
            XCTAssertEqual($0.localizedDescription, "Nothing new was found. 8 walls and 11 doors, windows or openings that were found are on the plan already and left out. 1 door, window or opening that was found has no room on the walls here and is left out.")
        }
        // With something else to offer, it is said beside that.
        session.editor.change { plan in plan.openings.removeAll { $0.kind == .window } }
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertEqual(check.summary, "6 windows")
        XCTAssertEqual(check.remarks.last, "1 door, window or opening that was found has no room on the walls here and is left out.")
        XCTAssertNoThrow(try check.editor.plan.check())
    }

    /// What the person drew before can't be changed while checking, in no way there is, and the reason is said.
    func testOwnPartsStayAsTheyAreWhileChecking() async throws {
        let session = try await session()
        _ = try drawn(session) { plan in
            plan.openings.removeAll { $0.kind == .door }
            try plan.removeWall(plan.walls[0].id)
            try plan.addRoom("Den", at: CGPoint(x: plan.paper.width / 2, y: plan.paper.height / 2))
        }
        let before = session.editor.settled
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check), editor = check.editor
        let wall = try XCTUnwrap(before.walls.max { $0.length < $1.length }), window = try XCTUnwrap(before.openings.first { $0.kind == .window })
        let room = try XCTUnwrap(before.rooms.first), all = editor.settled
        let said = "On the plan already. Change it after Add."
        func refused(_ what: String, _ why: String? = nil, _ act: () -> Void) {
            editor.problem = nil
            act()
            XCTAssertEqual(editor.settled, all, what)
            XCTAssertEqual(editor.plan, all, what)
            XCTAssertEqual(editor.problem, why ?? said, what)
            XCTAssertFalse(editor.canUndo, what)
        }
        for part in [PlanPart.wall(wall.id), .opening(window.id), .room(room.id)] {
            XCTAssertEqual(check.says(part), said)
            editor.selection = part
            refused("delete \(part)") { editor.removeSelection() }
            editor.selection = part
            refused("arrow \(part)") {
                editor.nudge(0.1, 0.1)
            }
        }
        // Not offered anywhere, or come through something else that changes: refused all the same.
        let other = "Something on the plan already would change with it. Detach it first, or change it after Add."
        refused("length", other) { editor.change { try $0.setLength(wall.id, wall.length - 0.05, keeping: .a) } }
        refused("split", other) { editor.change { try $0.splitWall(wall.id, at: 0.4) } }
        refused("thickness", other) { editor.change { try $0.setThickness(wall.id, 0.4) } }
        refused("name", other) { editor.change { try $0.renameRoom(room.id, "Attic") } }
        refused("kind", other) { editor.change { try $0.changeOpening(window.id) { $0.kind = .door } } }
        refused("scale", other) { editor.setScale(wall.id, is: 50) }
        for from in [room.at, wall.a, before.wall(window.wall)!.point(at: window.at)] {
            editor.selection = nil
            refused("drag from \(from)") {
                XCTAssertTrue(editor.beginDrag(at: from, reach: 0.1))
                editor.drag(to: CGPoint(x: from.x + 0.7, y: from.y + 0.7), reach: 0.1)
                editor.endDrag()
            }
        }
        // A found wall joined to one that stays can't pull it along; taken off it, it can go.
        do {
            let end = wall.b
            XCTAssertTrue(editor.change { plan in
                let away = plan.paper.height / 2 > end.y ? 1.2 : -1.2
                try plan.addWall(from: end, to: CGPoint(x: end.x, y: end.y + away))
            }, editor.problem ?? "")
            let new = try XCTUnwrap(editor.plan.walls.last), joined = editor.settled
            editor.nudge(.wall(new.id), 0.3, 0.3)
            XCTAssertEqual(editor.problem, other)
            XCTAssertEqual(editor.settled, joined)
            XCTAssertTrue(editor.change { try $0.detach(WallEnd(new.id, .a)) }, editor.problem ?? "")
            editor.nudge(.wall(new.id), 0.1, 0)
            XCTAssertNil(editor.problem)
            while editor.canUndo { editor.undo() }
            XCTAssertEqual(editor.settled, all)
        }
        // What is new can be changed and deleted, on an own wall too, and Undo goes back no further than it.
        let door = try XCTUnwrap(editor.plan.openings.first { $0.kind == .door && before.wall($0.wall) != nil })
        editor.selection = .opening(door.id)
        editor.removeSelection()
        XCTAssertNil(editor.problem)
        XCTAssertNil(editor.plan.opening(door.id))
        editor.add(.window, on: door.wall, at: door.at)
        XCTAssertNil(editor.problem)
        for _ in 0..<5 { editor.undo() }
        XCTAssertEqual(editor.settled, all)
        _ = session.addFound()
        let now = session.editor.settled
        for wall in before.walls { XCTAssertEqual(now.wall(wall.id), wall) }
        for opening in before.openings { XCTAssertEqual(now.opening(opening.id), opening) }
        // After Add they can be changed again.
        XCTAssertTrue(session.editor.change { try $0.removeWall(wall.id) })
    }

    /// A number is never taken from something of the person's, and nothing new is ever called theirs.
    func testWhatIsDrawnWhileCheckingIsNew() async throws {
        let session = try await session()
        _ = try drawn(session) { $0.openings.removeAll { $0.kind == .door } }
        let own = session.editor.settled
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        let top = PlanPart.opening(own.openings.map(\.id).max()!)
        check.editor.change { $0.openings.removeAll { $0.kind == .door } }
        XCTAssertTrue(check.addsNothing)
        check.editor.selection = top
        check.editor.removeSelection()
        check.editor.addRoom("Attic", at: CGPoint(x: 1, y: 1))
        let new = try XCTUnwrap(check.editor.plan.rooms.last)
        XCTAssertNil(check.says(.room(new.id)))
        XCTAssertEqual(check.summary, "1 room name")
        XCTAssertFalse(check.addsNothing)
        // Whenever there is nothing to count there is nothing to add: the sentence always has its start.
        check.editor.undo()
        XCTAssertEqual(check.addsNothing, check.summary.isEmpty)
    }

    /// Only what is really there is said to be there.
    func testWhatIsNotQuiteTheSameIsSaid() async throws {
        let session = try await session()
        var longest = 0
        _ = try drawn(session) { plan in
            plan.openings.removeAll { $0.kind != .door }
            let door = plan.openings.first { $0.kind == .door }!
            try plan.changeOpening(door.id) { $0.kind = .window }
            // A wall alone, a good deal shorter than the one in the picture.
            let wall = plan.walls.filter { wall in !plan.openings.contains { $0.wall == wall.id } }.max { $0.length < $1.length }!
            longest = wall.id
            let index = plan.walls.firstIndex { $0.id == wall.id }!
            plan.walls[index].b = wall.point(at: wall.length * 0.8)
        }
        XCTAssertGreaterThan(longest, 0)
        try session.take(found(), [], nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertTrue(check.remarks.contains("7 walls and 4 doors, windows or openings that were found are on the plan already and left out."), "\(check.remarks)")
        XCTAssertTrue(check.remarks.contains("1 wall that was found is only partly on the plan. The rest isn\u{2019}t offered: compare it with the picture."), "\(check.remarks)")
        XCTAssertTrue(check.remarks.contains("1 door, window or opening that was found overlaps something different on the plan and is left out: compare it with the picture."), "\(check.remarks)")
        // With nothing to offer, too.
        session.stopFinding()
        session.editor.change { $0.openings = [] }
        var bare = try found()
        bare.plan.openings = []
        XCTAssertThrowsError(try session.take(bare, [], nil, for: try XCTUnwrap(session.editor.trace))) {
            XCTAssertEqual($0.localizedDescription, "Nothing new was found. 7 walls that were found are on the plan already and left out. 1 wall that was found is only partly on the plan. The rest isn\u{2019}t offered: compare it with the picture.")
        }
    }

    /// The size came from the picture: without that picture under the drawing it isn't offered.
    func testTheOfferedSizeGoesWithItsPicture() async throws {
        let session = try await session()
        session.editor.change { try $0.addWall(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.6, y: 0.1)) }
        try session.take(found(), words(sizes: found()), nil, for: try XCTUnwrap(session.editor.trace))
        _ = session.addFound()
        XCTAssertNotNil(session.scaleHint)
        session.removeTrace()
        XCTAssertNil(session.scaleHint)
        session.editor.undo()
        XCTAssertNotNil(session.scaleHint)
        let taken = await session.trace(picture(700, 700))
        XCTAssertTrue(taken)
        XCTAssertNil(session.scaleHint)
        while session.editor.canUndo { session.editor.undo() }
        XCTAssertNil(session.editor.trace)
        XCTAssertNil(session.scaleHint)
    }

    func testTheOfferedSizeCanBeTakenLater() async throws {
        let session = try await session()
        try session.take(found(), words(sizes: found()), nil, for: try XCTUnwrap(session.editor.trace))
        let wall = try XCTUnwrap(session.addFound())
        XCTAssertNotNil(session.scaleHint)
        session.editor.setScale(wall, is: 9)
        XCTAssertNil(session.scaleHint, "it is measured now")
        session.editor.undo()
        XCTAssertNotNil(session.scaleHint)
        // Of another drawing, at another scale, it says nothing.
        session.editor.undo()
        session.editor.change { try $0.addWall(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 3, y: 1)) }
        XCTAssertNil(session.scaleHint)
        session.startOver()
        XCTAssertNil(session.scaleHint)
    }

    // MARK: Words

    private func word(_ text: String, _ x: Double, _ y: Double, _ width: Double = 0.1, _ height: Double = 0.02, sure: Double = 1) -> PlanWord {
        PlanWord(text: text, box: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), sure: sure)
    }

    func testNames() {
        let words = [word("LIVING", 0.3, 0.3), word("ROOM", 0.3, 0.325), word("Kitchen", 0.7, 0.3), word("BR 2", 0.7, 0.6), word("12' x 14'", 0.3, 0.35),
                     word("UP", 0.5, 0.5, 0.02), word("24'-0\"", 0.5, 0.05), word("FIRST FLOOR PLAN", 0.5, 0.95), word("3.50", 0.1, 0.5), word("W", 0.9, 0.9), word("I O", 0.8, 0.9)]
        XCTAssertEqual(Set(PlanWord.names(in: words).map(\.text)), ["Living Room", "Kitchen", "BR 2"])
    }

    func testSizes() {
        func feet(_ text: String) -> [Double] { PlanWord.sizes(in: text).first.map { [($0.0 / PlanLength.foot * 100).rounded() / 100, ($0.1 / PlanLength.foot * 100).rounded() / 100] } ?? [] }
        XCTAssertEqual(feet("12'-6\" x 14'"), [12.5, 14])
        XCTAssertEqual(feet("12'0\"X14'6\""), [12, 14.5])
        XCTAssertEqual(feet("11 by 9"), [11, 9])
        // As Vision read them off a catalog page and a plan with a Cyrillic letter for its times sign.
        XCTAssertEqual(feet("8-6x11-3"), [8.5, 11.25])
        XCTAssertEqual(feet("14-6\u{00B0}x 11-3\u{00B0}"), [14.5, 11.25])
        XCTAssertEqual(feet("10'0\"\u{0425}12'0\""), [10, 12])
        XCTAssertEqual(PlanWord.sizes(in: "3.5 x 4.2 m").first?.0 ?? 0, 3.5, accuracy: 1e-6)
        XCTAssertEqual(PlanWord.sizes(in: "3.5 x 4.2").count, 2, "feet or meters: the room says which")
        for none in ["Exit", "x", "12'", "4 x 4 x 4", "Max 12", "x 12'", "900 x 200", "12 x door"] { XCTAssertTrue(PlanWord.sizes(in: none).isEmpty, none) }
    }

    /// A name and a size in each of two rooms, found by where they are on the picture: 1.2 times what was guessed.
    private func words(sizes found: FoundPlan) -> [PlanWord] {
        func share(_ x: Double, _ y: Double) -> (CGPoint, Double, Double)? {
            let at = CGPoint(x: x * found.plan.paper.width, y: y * found.plan.paper.height), room = found.plan.room(around: at)
            guard let left = room.left, let right = room.right, let up = room.up, let down = room.down else { return nil }
            return (CGPoint(x: x, y: y), left + right, up + down)
        }
        let rooms = [share(0.3, 0.3), share(0.75, 0.3), share(0.3, 0.75), share(0.75, 0.75)].compactMap { $0 }
        XCTAssertGreaterThanOrEqual(rooms.count, 2)
        func size(_ meters: Double) -> String { PlanLength.words(meters * 1.2) }
        return rooms.prefix(2).flatMap { [word("DEN", $0.0.x, $0.0.y), word("\(size($0.1)) x \(size($0.2))", $0.0.x, $0.0.y + 0.03)] }
    }

    func testNamesAndTheScaleFromThePicture() async throws {
        let session = try await session()
        let found = try found()
        var words = words(sizes: found)
        words.append(word("LAKE COTTAGE", 0.5, 0.01, sure: 0.9))
        try session.take(found, words, nil, for: try XCTUnwrap(session.editor.trace))
        let check = try XCTUnwrap(session.check)
        XCTAssertEqual(check.editor.plan.rooms.map(\.name), ["Den", "Den"], "a sheet's title isn't a room")
        let hint = try XCTUnwrap(check.scaleHint)
        XCTAssertEqual(hint.rooms, 2)
        let wall = try XCTUnwrap(session.addFound()), now = try XCTUnwrap(session.editor.settled.wall(wall))
        XCTAssertEqual(try XCTUnwrap(session.scaleHint).length(of: now), now.length * 1.2, accuracy: now.length * 0.03)
        XCTAssertFalse(session.editor.settled.measured, "only offered")
        // A size that fits no room says nothing.
        XCTAssertNil(PlanScaleHint.read([word("12' x 90'", 0.3, 0.3)], on: found.plan) { CGPoint(x: $0.x * found.plan.paper.width, y: $0.y * found.plan.paper.height) })
    }

    func testReadingAPictureWithVision() async throws {
        var plan = DrawnPlan(paper: CGSize(width: 10, height: 8))
        try plan.addRoom("Kitchen", at: CGPoint(x: 2.5, y: 2))
        try plan.addRoom("Laundry", at: CGPoint(x: 7.5, y: 6))
        let drawn = try XCTUnwrap(DrawnPlanPicture.image(plan, longest: 1600))
        let context = CGContext(data: nil, width: drawn.width, height: drawn.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let box = CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height)
        context.setFillColor(.white)
        context.fill(box)
        context.draw(drawn, in: box)
        let names = PlanWord.names(in: await PlanWord.read(FloorplanImageLoader.encode(context.makeImage()!, type: "public.png")!, atMost: 300))
        XCTAssertEqual(names.map(\.text), ["Kitchen", "Laundry"])
        XCTAssertEqual(names.first?.middle.x ?? 0, 0.25, accuracy: 0.02)
        XCTAssertEqual(names.first?.middle.y ?? 0, 0.25, accuracy: 0.02)
    }
}
#endif
