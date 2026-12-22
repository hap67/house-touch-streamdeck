#if os(macOS)
import XCTest
@testable import IndigoHomeCore

/// The drawing screen from opening to Done: drafts, pictures that can't be sent, and what others do meanwhile.
@MainActor
final class DrawnPlanSessionTests: SharedHouseTestCase {
    private var held: [CompanionPlugin.ImageInfo] = []
    private var sends = true
    private var meanwhile: (() async throws -> Void)?
    private var uploads = 0
    private var refusal: Error = URLError(.notConnectedToInternet)

    override func setUp() async throws {
        try await super.setUp()
        TestingFeatures.shared.start(demo: false, mayChange: { true }, willSwitchOff: { _ in })
        TestingFeatures.shared.set(.drawnPlans, true)
        (held, sends, meanwhile, uploads) = ([], true, nil, 0)
    }

    override func tearDown() async throws {
        TestingFeatures.shared.set(.drawnPlans, false)
        DrawnPlanUpkeep.shared.forgetHouse()
        try await super.tearDown()
    }

    /// As the app's shell does whenever the plans or the connection have changed.
    private func look(allowed: Bool = true) async {
        await DrawnPlanUpkeep.shared.look(layout, using: indigo, pictures: indigo.freshRound == nil ? nil : pictures, allowed: allowed)
        await settle()
    }

    private var pictures: DrawnPlanPictures {
        DrawnPlanPictures(upload: { name, data in
            try await self.meanwhile?()
            self.uploads += 1
            guard self.sends else { throw self.refusal }
            self.held.removeAll { $0.name == name }
            self.held.append(.init(name: name, size: data.count, modified: self.held.count, sha1: ""))
        }, list: { self.held }, delete: { name in self.held.removeAll { $0.name == name } })
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
    private func stored(_ id: UUID) throws -> Area? {
        try JSONDecoder().decode(FloorplanLayout.self, from: Data(rules.stored(shared).json.utf8)).areas.first { $0.id == id }
    }

    private func draw(_ session: DrawnPlanSession) {
        session.editor.change { try $0.addWall(from: self.point(2, 2), to: self.point(8, 2)); try $0.addWall(from: self.point(8, 2), to: self.point(8, 6)) }
        session.keepDraft()
    }

    private func makePlan() async throws -> UUID {
        try await begin(by: .kid)
        me = .kid
        let session = DrawnPlanSession(name: "Cabin", in: layout)
        draw(session)
        let outcome = await session.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(outcome, .saved(note: nil))
        await settle()
        await deliver()
        await look()
        return session.area
    }

    func testANewPlanFromNothing() async throws {
        try await begin(by: .kid)
        me = .kid
        let session = DrawnPlanSession(name: "Cabin", in: layout)
        let nothing = await session.finish(in: layout, using: indigo, pictures: pictures)
        guard case .failed = nothing else { return XCTFail() }
        draw(session)
        XCTAssertNil(layout.area(session.area), "nothing is shared before Done")
        XCTAssertNil(layout.editing)
        let outcome = await session.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(outcome, .saved(note: nil))
        await settle()
        await look()
        let area = try XCTUnwrap(try stored(session.area))
        XCTAssertEqual(area.name, "Cabin")
        XCTAssertEqual(held.map(\.name), [area.serverImage])
        let plan = try DrawnPlanFile.read(XCTUnwrap(area.drawing))
        XCTAssertEqual(plan.paper.width, 6 + 2 * 0.6096, accuracy: 0.001, "the paper is cut to the drawing")
        // Opened again there is nothing unfinished.
        XCTAssertEqual(DrawnPlanSession(opening: session.area, in: layout)?.resumed, false)
        XCTAssertNil(DrawnPlanDrafts(demo: false).draft(of: session.area))
    }

    func testOnlyADrawingOpens() async throws {
        try await begin(by: .kid)
        XCTAssertNil(DrawnPlanSession(opening: areaID, in: layout))
        XCTAssertNil(DrawnPlanSession(opening: UUID(), in: layout))
    }

    func testDoneWithoutAChangeSendsNothing() async throws {
        let id = try await makePlan()
        let count = saves.count
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        let outcome = await session.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(outcome, .saved(note: nil))
        await settle()
        XCTAssertEqual(saves.count, count)
        XCTAssertEqual(held.count, 1)
    }

    func testAPictureThatCouldNotBeSentIsSentNextTime() async throws {
        let id = try await makePlan()
        let first = layout.area(id)?.serverImage
        sends = false
        var session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Den", at: point(3, 3))
        guard case .saved(let note) = await session.finish(in: layout, using: indigo, pictures: pictures) else { return XCTFail() }
        XCTAssertNotNil(note)
        await settle()
        await deliver()
        XCTAssertEqual(try stored(id)?.serverImage, first)
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored(id)?.drawing)).rooms.count, 1)
        sends = true
        session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        XCTAssertFalse(session.hasChanges)
        let outcome = await session.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(outcome, .saved(note: nil))
        await settle()
        XCTAssertEqual(try stored(id)?.serverImage, session.editor.plan.pictureName(id))
        XCTAssertNotEqual(try stored(id)?.serverImage, first)
    }

    func testSomeoneElsesChangeDuringTheUploadIsAskedAbout() async throws {
        let id = try await makePlan()
        var other = try DrawnPlanFile.read(XCTUnwrap(layout.drawing(in: id)))
        try other.addRoom("Theirs", at: point(1, 1))
        meanwhile = { [unowned self] in
            try self.someoneSaves(as: .kid) { json in
                var plan = try JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8))
                let at = try XCTUnwrap(plan.areas.firstIndex { $0.id == id })
                plan.areas[at].storedDrawing = DrawnPlanFile.write(other, picture: plan.areas[at].serverImage)
                return String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
            }
            await self.deliver()
        }
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Mine", at: point(2, 2))
        let asked = await session.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(asked, .changedByOthers)
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored(id)?.drawing)).rooms.map(\.name), ["Theirs"])
        meanwhile = nil
        // Closed and opened again: the question is still there to be answered, not forgotten.
        let again = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        XCTAssertTrue(again.resumed)
        XCTAssertEqual(again.editor.plan.rooms.map(\.name), ["Mine"])
        let still = await again.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(still, .changedByOthers)
        let outcome = await again.finish(in: layout, using: indigo, pictures: pictures, replacing: true)
        XCTAssertEqual(outcome, .saved(note: nil))
        await settle()
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored(id)?.drawing)).rooms.map(\.name), ["Mine"])
    }

    func testUnfinishedChangesAreThereNextTime() async throws {
        let id = try await makePlan()
        let first = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        first.editor.addRoom("Den", at: point(3, 3))
        first.keepDraft()
        let second = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        XCTAssertTrue(second.resumed && second.hasChanges)
        second.startOver()
        XCTAssertTrue(second.editor.plan.rooms.isEmpty)
        XCTAssertFalse(second.hasChanges)
        XCTAssertEqual(DrawnPlanSession(opening: id, in: layout)?.resumed, false)

        // A new plan left unfinished.
        let new = DrawnPlanSession(name: "Shed", in: layout)
        draw(new)
        let left = DrawnPlanDrafts(demo: false).unstored(Set(layout.layout.areas.map(\.id.uuidString)))
        XCTAssertEqual(left.map(\.name), ["Shed"])
        let on = DrawnPlanSession(name: "Shed", draft: left[0], in: layout)
        XCTAssertEqual(on.area, new.area)
        XCTAssertEqual(on.editor.plan, new.editor.plan)
        on.discard()
        XCTAssertTrue(DrawnPlanDrafts(demo: false).unstored([]).isEmpty)
    }

    func testThePictureToTraceStaysHere() async throws {
        try await begin(by: .kid)
        me = .kid
        let session = DrawnPlanSession(name: "Cabin", in: layout)
        let wide = try XCTUnwrap(DrawnPlanPicture.image(DrawnPlan(paper: CGSize(width: 20, height: 10)), longest: 400))
        let data = try XCTUnwrap(FloorplanImageLoader.encode(wide, type: "public.png"))
        let bad = await session.trace(Data([1, 2, 3]))
        XCTAssertFalse(bad)
        let good = await session.trace(data)
        XCTAssertTrue(good)
        XCTAssertEqual(session.editor.plan.paper.width / session.editor.plan.paper.height, 2, accuracy: 0.01)
        XCTAssertEqual(session.editor.trace?.width ?? 0, session.editor.plan.paper.width, accuracy: 0.01)
        draw(session)
        _ = await session.finish(in: layout, using: indigo, pictures: pictures)
        await settle()
        let json = try rules.stored(shared).json
        XCTAssertFalse(json.contains("trace") || json.contains("strength"))
        XCTAssertEqual(held.count, 1)
        await look()
        // And is there the next time, where it lay.
        let again = try XCTUnwrap(DrawnPlanSession(opening: session.area, in: layout))
        XCTAssertNotNil(again.tracePicture)
        XCTAssertEqual(again.editor.trace, session.editor.trace)
        XCTAssertFalse(again.resumed)

        // Another picture instead, and Cancel: the first one is back. Undo brings it back too.
        let first = try XCTUnwrap(again.editor.trace)
        XCTAssertFalse(again.hasChanges)
        let other = await again.trace(data)
        XCTAssertTrue(other)
        XCTAssertTrue(again.hasChanges, "Cancel asks")
        XCTAssertNotEqual(again.editor.trace?.file, first.file)
        XCTAssertFalse(again.tracePicture === session.tracePicture)
        again.editor.undo()
        XCTAssertEqual(again.editor.trace, first)
        XCTAssertNotNil(again.tracePicture)
        again.editor.redo()
        let second = try XCTUnwrap(again.editor.trace?.file), drafts = DrawnPlanDrafts(demo: false)
        again.discard()
        XCTAssertNil(drafts.trace(second, of: session.area))
        let third = try XCTUnwrap(DrawnPlanSession(opening: session.area, in: layout))
        XCTAssertEqual(third.editor.trace, first)
        XCTAssertFalse(third.resumed)

        // Kept for later with nothing else changed: still there.
        _ = await third.trace(data)
        third.keepForLater()
        let later = try XCTUnwrap(DrawnPlanSession(opening: session.area, in: layout))
        XCTAssertTrue(later.resumed)
        XCTAssertNotEqual(later.editor.trace?.file, first.file)

        // Removed, and Done: the photo is gone from this device.
        later.removeTrace()
        XCTAssertNotNil(drafts.trace(first.file, of: session.area), "until then Undo can bring it back")
        _ = await later.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertNil(drafts.trace(first.file, of: session.area))
        XCTAssertNil(try XCTUnwrap(DrawnPlanSession(opening: session.area, in: layout)).editor.trace)
    }

    // MARK: Keep Mine over a change of the paper

    /// Someone else's change of a stored drawing, through this build's models.
    private func theirs(_ id: UUID, as who: RealPluginRules.Who = .kid, _ change: (inout DrawnPlan, inout Area) throws -> Void) throws {
        try someoneSaves(as: who) { json in
            var house = try JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8))
            let at = try XCTUnwrap(house.areas.firstIndex { $0.id == id })
            var plan = try DrawnPlanFile.read(XCTUnwrap(house.areas[at].drawing))
            try change(&plan, &house.areas[at])
            house.areas[at].storedDrawing = DrawnPlanFile.write(plan, picture: house.areas[at].serverImage)
            return String(decoding: try JSONEncoder().encode(house), as: UTF8.self)
        }
    }

    /// Items at a wall's corner and beyond it are at that corner still, on whichever paper wins.
    func testKeepingMineOverTheirPaperLeavesEveryItemWhereItWas() async throws {
        let id = try await makePlan()
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        XCTAssertTrue(moreToTheLeft(session.editor, 1.5))
        XCTAssertTrue(session.editor.setScale(session.editor.plan.walls[0].id, is: 9))
        // Meanwhile they add paper on other sides, and place items on it.
        try theirs(id) { plan, area in
            try self.moreAtTheTop(&plan, 3)
            let corner = plan.walls[0].b, far = plan.walls[1].b, paper = plan.paper
            func x(_ point: CGPoint) -> Double { point.x / paper.width }
            func y(_ point: CGPoint) -> Double { point.y / paper.height }
            area.placements = [Placement(kind: .device, objectId: 5, x: x(corner), y: y(corner)),
                               Placement(kind: .shadeGroup, objectId: 0, x: x(corner), y: y(corner), endX: x(far), endY: y(far),
                                         path: [[x(corner), y(corner)], [x(far), y(far)]])]
        }
        await deliver()
        let asked = await session.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(asked, .changedByOthers)
        let kept = await session.finish(in: layout, using: indigo, pictures: pictures, replacing: true)
        XCTAssertEqual(kept, .saved(note: nil))
        await settle()
        let area = try XCTUnwrap(try stored(id)), plan = try DrawnPlanFile.read(XCTUnwrap(area.drawing))
        XCTAssertEqual(plan, session.editor.plan)
        func at(_ x: Double?, _ y: Double?, _ point: CGPoint, line: UInt = #line) {
            XCTAssertEqual((x ?? 0) * plan.paper.width, point.x, accuracy: 0.002, line: line)
            XCTAssertEqual((y ?? 0) * plan.paper.height, point.y, accuracy: 0.002, line: line)
        }
        let corner = plan.walls[0].b, far = plan.walls[1].b
        at(area.placements[0].x, area.placements[0].y, corner)
        at(area.placements[1].endX, area.placements[1].endY, far)
        at(area.placements[1].path?[0][0], area.placements[1].path?[0][1], corner)
        at(area.placements[1].path?[1][0], area.placements[1].path?[1][1], far)
    }

    /// Their item lies on paper mine doesn't have: refused in words, and nothing moves.
    func testKeepingMineIsRefusedWhereAnItemWouldBeOffMyPaper() async throws {
        let id = try await makePlan()
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Mine", at: point(2, 2))
        try theirs(id) { plan, area in
            try self.moreAtTheTop(&plan, 3)
            area.placements = [Placement(kind: .device, objectId: 5, x: 0.5, y: 0.05)]
        }
        await deliver()
        _ = await session.finish(in: layout, using: indigo, pictures: pictures)
        let count = saves.count
        let kept = await session.finish(in: layout, using: indigo, pictures: pictures, replacing: true)
        guard case .failed(let why) = kept else { return XCTFail("\(kept)") }
        XCTAssertFalse(why.isEmpty)
        await settle()
        XCTAssertEqual(saves.count, count)
        XCTAssertEqual(try stored(id)?.placements.first?.y, 0.05)
    }

    // MARK: Old pictures

    /// The stored plan's own picture stays, however many saves after it never got there.
    func testThePictureIndigoNamesIsNeverTidiedAway() async throws {
        let id = try await makePlan()
        let named = try XCTUnwrap(try stored(id)?.serverImage)
        line = .requestLost
        for index in 1...7 {
            let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
            session.editor.addRoom("Room \(index)", at: point(1 + Double(index) / 10, 2))
            _ = await session.finish(in: layout, using: indigo, pictures: pictures)
            await settle()
        }
        XCTAssertEqual(try stored(id)?.serverImage, named)
        XCTAssertTrue(held.contains { $0.name == named }, "\(held.map(\.name))")
    }

    // MARK: A drawing that lost

    func testADrawingThatLostIsOfferedAgain() async throws {
        let id = try await makePlan()
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Mine", at: point(2, 2))
        session.keepDraft()
        // An admin's save that hasn't reached this device: the plugin keeps theirs.
        try theirs(id, as: .admin) { plan, _ in try plan.addRoom("Theirs", at: self.point(1, 1)) }
        let outcome = await session.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(outcome, .saved(note: nil))
        await settle()
        await deliver()
        XCTAssertNotNil(layout.keptNotice)
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(layout.drawing(in: id))).rooms.map(\.name), ["Theirs"])
        await look()
        XCTAssertNotNil(DrawnPlanSession(opening: id, in: layout)?.lost, "asked about, not opened by itself")
        let again = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        XCTAssertEqual(again.editor.plan.rooms.map(\.name), ["Theirs"])
        again.keepDraft()
        again.discard()                                     // Not Now
        XCTAssertNotNil(DrawnPlanSession(opening: id, in: layout)?.lost)
        again.openLost()
        XCTAssertEqual(again.editor.plan.rooms.map(\.name), ["Mine"])
        let asked = await again.finish(in: layout, using: indigo, pictures: pictures)
        XCTAssertEqual(asked, .changedByOthers)
        me = .admin
        let kept = await again.finish(in: layout, using: indigo, pictures: pictures, replacing: true)
        XCTAssertEqual(kept, .saved(note: nil))
        await settle()
        await deliver()
        await look()
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored(id)?.drawing)).rooms.map(\.name), ["Mine"])
        // Somebody's change of it afterwards is no loss.
        try theirs(id) { plan, _ in try plan.addRoom("Later", at: self.point(1, 1)) }
        await deliver()
        let last = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        XCTAssertNil(last.lost)
        XCTAssertFalse(last.resumed)
    }

    /// Opened again before the save has arrived, and closed: the drawing handed over is still looked after.
    func testLookingAgainBeforeItArrivedForgetsNothing() async throws {
        let id = try await makePlan()
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Mine", at: point(2, 2))
        holdAnswers = true
        _ = await session.finish(in: layout, using: indigo, pictures: pictures)
        await settle()
        await look()
        for change in [false, true] {
            let again = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
            XCTAssertNil(again.lost)
            XCTAssertFalse(again.resumed)
            if change {
                again.editor.addRoom("No", at: point(3, 3))
                again.keepDraft()
            }
            again.discard()
            let draft = try XCTUnwrap(DrawnPlanDrafts(demo: false).draft(of: id))
            XCTAssertTrue(draft.finished)
            XCTAssertEqual(draft.drawing?.rooms.map(\.name), ["Mine"])
        }
        await release()
        await look()
        XCTAssertNil(DrawnPlanDrafts(demo: false).draft(of: id))
    }

    // MARK: A picture that couldn't be sent

    func testThisDeviceSendsThePictureItOwes() async throws {
        let id = try await makePlan()
        let first = try XCTUnwrap(try stored(id)?.serverImage)
        drop()
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Den", at: point(3, 3))
        guard case .saved(let note?) = await session.finish(in: layout, using: indigo, pictures: nil) else { return XCTFail() }
        XCTAssertTrue(note.contains("plugin isn\u{2019}t answering"), note)
        await settle()
        await look()
        let count = uploads
        await reconnect()
        await look()
        await deliver()
        await look()
        let name = session.editor.plan.pictureName(id)
        XCTAssertNotEqual(name, first)
        XCTAssertEqual(try stored(id)?.serverImage, name)
        XCTAssertNotNil(try stored(id)?.drawing)
        XCTAssertEqual(uploads, count + 1)
        XCTAssertTrue(DrawnPlanDrafts(demo: false).owed().isEmpty)
        // Once: nothing goes round and round.
        let sent = saves.count
        for _ in 0..<5 { await look() }
        XCTAssertEqual(uploads, count + 1)
        XCTAssertEqual(saves.count, sent)
        // A drawing open on another device since before the picture came isn't somebody's change.
        let opened = DrawnPlanFile.write(session.editor.plan, picture: first)
        XCTAssertTrue(DrawnPlanFile.same(opened, layout.drawing(in: id)))
        XCTAssertNil(layout.conflict)
    }

    /// Refused for good (300 images): said in the plugin's words, tried once for each connection, and not where plans
    /// can't be changed, while they are being edited, or with the feature off.
    func testARefusedPictureIsSaidAndTriedOnceForEachConnection() async throws {
        let id = try await makePlan()
        sends = false
        refusal = CompanionPlugin.PluginError.refused(status: 413, message: "There are already 300 floorplan images; delete one first.")
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Den", at: point(3, 3))
        guard case .saved(let note?) = await session.finish(in: layout, using: indigo, pictures: pictures) else { return XCTFail() }
        XCTAssertTrue(note.contains("There are already 300 floorplan images; delete one first."), note)
        await settle()
        await deliver()
        let before = uploads
        for _ in 0..<4 { await look() }
        XCTAssertEqual(uploads, before + 1)
        sends = true
        drop()
        await reconnect()
        await look(allowed: false)
        edit(shared)
        await look()
        layout.cancelEditing(using: indigo)
        TestingFeatures.shared.set(.drawnPlans, false)
        await look()
        XCTAssertEqual(uploads, before + 1)
        TestingFeatures.shared.set(.drawnPlans, true)
        await look()
        XCTAssertEqual(uploads, before + 2)
        XCTAssertEqual(try stored(id)?.serverImage, session.editor.plan.pictureName(id))
    }

    /// Another device that has the feature on leaves it to the one that owes it.
    func testOnlyTheDeviceThatOwesItSendsIt() async throws {
        let id = try await makePlan()
        try theirs(id) { plan, _ in try plan.addRoom("Theirs", at: self.point(1, 1)) }
        await deliver()
        let before = uploads
        await look()
        XCTAssertEqual(uploads, before)
    }

    /// Changed again by someone else while it was being sent: theirs stays as it is.
    func testAnOwedPictureNeverGoesOverALaterDrawing() async throws {
        let id = try await makePlan()
        sends = false
        let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
        session.editor.addRoom("Den", at: point(3, 3))
        _ = await session.finish(in: layout, using: indigo, pictures: pictures)
        await settle()
        await deliver()
        sends = true
        meanwhile = { [unowned self] in
            try self.theirs(id) { plan, area in
                try plan.addRoom("Theirs", at: self.point(1, 1))
                area.serverImage = "theirs.png"
            }
            self.meanwhile = nil
            await self.deliver()
        }
        let count = saves.count
        await look()
        XCTAssertEqual(saves.count, count)
        XCTAssertEqual(try stored(id)?.serverImage, "theirs.png")
    }

    // MARK: Plans that are gone

    func testAFinishedPlanThatWasDeletedIsNotLeftUnfinished() async throws {
        let id = try await makePlan()
        try someoneSaves(as: .kid) { json in
            var house = try JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8))
            house.areas.removeAll { $0.id == id }
            return String(decoding: try JSONEncoder().encode(house), as: UTF8.self)
        }
        await deliver()
        await look()
        XCTAssertNil(layout.area(id))
        XCTAssertEqual(DrawnPlanDrafts(demo: false).unstored([]), [])
    }

    /// The device was reset while the drawing was open, or while its picture was on its way.
    func testNothingIsKeptOrStoredAfterAReset() async throws {
        let id = try await makePlan()
        for during in [false, true] {
            let session = try XCTUnwrap(DrawnPlanSession(opening: id, in: layout))
            session.editor.addRoom("Mine", at: point(2, 2))
            let count = saves.count
            func reset() {
                layout.forgetHouse()
                DrawnPlanDrafts(demo: false).forgetHouse()
            }
            if during { meanwhile = { reset() } } else { reset() }
            let outcome = await session.finish(in: layout, using: indigo, pictures: pictures)
            guard case .failed = outcome else { return XCTFail("\(outcome)") }
            XCTAssertTrue(session.isOfAnotherHouse)
            session.keepDraft()
            session.keepForLater()
            session.discard()
            await settle()
            XCTAssertEqual(saves.count, count)
            XCTAssertNil(DrawnPlanDrafts(demo: false).draft(of: id))
            XCTAssertTrue(layout.layout.areas.isEmpty)
            meanwhile = nil
            hear()                      // the same house again, for the second way
            await settle()
        }
    }

    private func moreToTheLeft(_ editor: DrawnPlanEditor, _ meters: Double) -> Bool {
        editor.change { try $0.addPaper(.left, meters) }
    }
    private func moreAtTheTop(_ plan: inout DrawnPlan, _ meters: Double) throws {
        try plan.addPaper(.top, meters)
    }
}
#endif
