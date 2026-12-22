#if os(macOS)
import XCTest
@testable import IndigoHomeCore

/// Storing drawings, against the plugin's own storage and clash rules: what others do meanwhile stays, older apps lose
/// nothing, and no plan that wasn't drawn is touched.
@MainActor
final class DrawnPlanSavingTests: SharedHouseTestCase {
    private let cottage = UUID()

    private func drawn(_ json: String) throws -> Area? {
        try JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8)).areas.first { $0.id == cottage }
    }
    private func stored() throws -> Area { try XCTUnwrap(try drawn(rules.stored(shared).json)) }

    /// Another device's change, through this build's models, as an app would write it.
    private func changing(_ body: @escaping (inout FloorplanLayout) -> Void) -> (String) throws -> String {
        { json in
            var plan = try JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8))
            body(&plan)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return String(decoding: try encoder.encode(plan), as: UTF8.self)
        }
    }

    @discardableResult
    private func makeCottage() async throws -> JSONValue {
        try await begin(by: .kid)
        me = .kid
        XCTAssertEqual(layout.saveDrawing(.sample, picture: "one.png", in: cottage, name: "Cottage", opened: nil, using: indigo), .saved(cottage))
        await settle()
        await deliver()
        return try XCTUnwrap(layout.drawing(in: cottage))
    }

    private func add(_ item: Placement) { layout.layout.areas[1].placements.append(item) }

    private var changed: DrawnPlan {
        var plan = DrawnPlan.sample
        try! plan.renameRoom(plan.rooms[0].id, "Pantry")
        return plan
    }

    func testANewDrawingIsAPlanLikeAnyOther() async throws {
        try await begin(by: .kid)
        let before = try rules.stored(shared).json
        me = .kid
        XCTAssertEqual(layout.saveDrawing(.sample, picture: "one.png", in: cottage, name: "Cottage", opened: nil, using: indigo), .saved(cottage))
        XCTAssertNil(layout.editing)
        await settle()
        let area = try stored()
        XCTAssertEqual(area.name, "Cottage")
        XCTAssertEqual(area.serverImage, "one.png")
        XCTAssertEqual(area.darkMode, .invert)
        XCTAssertFalse(area.stylized)
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(area.drawing)), .sample)
        // The plan that was there is what it was, down to the fields this build doesn't know.
        func first(_ json: String) throws -> Area? {
            try JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8)).areas.first
        }
        XCTAssertEqual(try first(rules.stored(shared).json), try first(before))
    }

    func testAnImagePlanIsNeverTurnedIntoADrawing() async throws {
        try await begin(by: .kid)
        guard case .refused = layout.saveDrawing(.sample, picture: "one.png", in: areaID, opened: nil, using: indigo) else { return XCTFail() }
        guard case .refused = layout.saveDrawing(.sample, picture: "one.png", in: areaID, name: "X", opened: nil, replacing: true, using: indigo) else {
            return XCTFail()
        }
        await settle()
        XCTAssertTrue(saves.isEmpty)
        XCTAssertNil(layout.area(areaID)?.storedDrawing)
    }

    func testOthersChangesMeanwhileStay() async throws {
        let opened = try await makeCottage()
        // While it is drawn, someone adds an item to another plan and one to this plan, and renames it.
        try someoneSaves(as: .admin, changing {
            $0.areas[0].placements.append(Placement(kind: .text, objectId: 0, x: 0.5, y: 0.5, label: "Theirs"))
            $0.areas[1].placements.append(Placement(kind: .text, objectId: 0, x: 0.2, y: 0.5, label: "Lamp"))
            $0.areas[1].name = "Lake House"
        })
        await deliver()
        XCTAssertEqual(layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, using: indigo), .saved(cottage))
        await settle()
        XCTAssertNil(layout.conflict)
        XCTAssertEqual(try storedWords(shared), ["Theirs"])
        XCTAssertEqual(try stored().name, "Lake House")
        XCTAssertEqual(try stored().placements.count, 1)
        XCTAssertEqual(try stored().serverImage, "two.png")
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored().drawing)), changed)
    }

    /// Items being edited here, and someone's copy waiting for that edit to end: both are kept.
    func testAnEditOfTheItemsGoesOnAfterwards() async throws {
        let opened = try await makeCottage()
        edit(shared)
        try someoneSaves(as: .kid, adding("Theirs", to: shared))
        await deliver()
        XCTAssertTrue(layout.othersChanged)
        XCTAssertEqual(layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, using: indigo), .saved(cottage))
        XCTAssertEqual(layout.editing, .shared)
        await settle()
        XCTAssertNil(layout.conflict)
        XCTAssertEqual(try storedWords(shared), ["Theirs"])
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored().drawing)), changed)
    }

    func testTheSameDrawingChangedByTwoIsAQuestion() async throws {
        let opened = try await makeCottage()
        var theirs = DrawnPlan.sample
        try theirs.removeRoom(theirs.rooms[1].id)
        try someoneSaves(as: .kid, changing { $0.areas[1].storedDrawing = DrawnPlanFile.write(theirs, picture: "x.png"); $0.areas[1].serverImage = "x.png" })
        await deliver()
        XCTAssertEqual(layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, using: indigo), .changedByOthers)
        await settle()
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored().drawing)), theirs)
        XCTAssertEqual(layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, replacing: true, using: indigo), .saved(cottage))
        await settle()
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored().drawing)), changed)
    }

    func testADeletedPlanIsNotBroughtBack() async throws {
        let opened = try await makeCottage()
        try someoneSaves(as: .kid, changing { $0.areas.remove(at: 1) })
        await deliver()
        guard case .refused = layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, using: indigo) else { return XCTFail() }
        XCTAssertNil(layout.area(cottage))
    }

    func testOfflineItWaitsAndSendsItself() async throws {
        let opened = try await makeCottage()
        drop()
        XCTAssertEqual(layout.saveDrawing(changed, picture: nil, in: cottage, opened: opened, using: indigo), .saved(cottage))
        await settle()
        // The picture couldn't be sent: older apps go on showing the one they have, and it counts as a drawing still.
        XCTAssertEqual(layout.area(cottage)?.serverImage, "one.png")
        XCTAssertNotNil(layout.area(cottage)?.drawing)
        XCTAssertTrue(layout.unsentLayers.contains(shared))
        await reconnect()
        XCTAssertFalse(layout.unsentLayers.contains(shared))
        XCTAssertEqual(try DrawnPlanFile.read(XCTUnwrap(stored().drawing)), changed)
    }

    // MARK: Older apps, and devices with the feature off

    /// They know nothing of `drawn`, and write it back with every save, in any change to the plan.
    func testAnotherAppsSavesKeepTheDrawing() async throws {
        let opened = try await makeCottage()
        edit(shared)
        layout.updateArea(Area(id: cottage, name: "Renamed", serverImage: "one.png", darkMode: .none))
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(try stored().name, "Renamed")
        XCTAssertEqual(try stored().drawing, opened)
    }

    func testAnotherImageChosenThereIsRespected() async throws {
        let opened = try await makeCottage()
        try someoneSaves(as: .kid, changing { $0.areas[1].serverImage = "Scan.jpg" })
        await deliver()
        XCTAssertNil(layout.drawing(in: cottage))
        XCTAssertEqual(layout.area(cottage)?.storedDrawing, opened, "kept, though not in use")
        XCTAssertEqual(layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, using: indigo), .changedByOthers)
    }

    /// What was placed while another image showed isn't moved by guessing: Keep Mine is refused where the paper differs.
    func testKeepMineOverAnotherImageMovesNoItemByGuessing() async throws {
        let opened = try await makeCottage()
        try someoneSaves(as: .kid, changing {
            $0.areas[1].serverImage = "Scan.jpg"
            $0.areas[1].placements = [Placement(kind: .device, objectId: 5, x: 0.5, y: 0.5)]
        })
        await deliver()
        var wider = DrawnPlan.sample
        try wider.addPaper(.left, 2)
        guard case .refused = layout.saveDrawing(wider, picture: "two.png", in: cottage, opened: opened, replacing: true, using: indigo) else {
            return XCTFail()
        }
        // On the same paper nothing has to move.
        XCTAssertEqual(layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, replacing: true, using: indigo), .saved(cottage))
        await settle()
        XCTAssertEqual(try stored().placements.map(\.x), [0.5])
    }

    func testANewerDrawingIsNeverReplaced() async throws {
        let opened = try await makeCottage()
        try someoneSaves(as: .kid, changing { $0.areas[1].storedDrawing?["format"] = .number(2) })
        await deliver()
        for replacing in [false, true] {
            let answer = layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, replacing: replacing, using: indigo)
            XCTAssertNotEqual(answer, .saved(cottage))
        }
        XCTAssertEqual(try stored().storedDrawing?["format"], .number(2))
    }

    // MARK: Items and the paper

    func testItemsMoveWithThePaper() async throws {
        let opened = try await makeCottage()
        var plan = DrawnPlan.sample
        let corner = plan.walls[0].a
        edit(shared)
        add(Placement(kind: .device, objectId: 5, x: corner.x / plan.paper.width, y: corner.y / plan.paper.height))
        add(Placement(kind: .shadeGroup, objectId: 0, x: 0.5, y: 0.5, endX: 0.6, endY: 0.6, path: [[0.5, 0.5], [0.6, 0.6]]))
        layout.endEditing(using: indigo)
        await settle()
        try plan.addPaper(.left, 2)
        try plan.addPaper(.top, 1)
        XCTAssertNil(layout.paperProblem(in: cottage))
        XCTAssertEqual(layout.saveDrawing(plan, picture: "two.png", in: cottage, opened: opened, using: indigo), .saved(cottage))
        await settle()
        let moved = try stored().placements
        XCTAssertEqual(moved[0].x * plan.paper.width, plan.walls[0].a.x, accuracy: 0.001)
        XCTAssertEqual(moved[0].y * plan.paper.height, plan.walls[0].a.y, accuracy: 0.001)
        let at = PaperMove(from: .sample, to: plan).apply(CGPoint(x: 0.6, y: 0.6))
        XCTAssertEqual(moved[1].endX ?? 0, at.x, accuracy: 1e-9)
        XCTAssertEqual(moved[1].path?[1][1] ?? 0, at.y, accuracy: 1e-9)
    }

    func testThePaperStaysWhereSomeonesOwnItemsAre() async throws {
        let opened = try await makeCottage()
        try someoneSaves(robin, as: .kid) { json in
            var items = try JSONDecoder().decode(PersonalLayout.self, from: Data(json.utf8))
            items.placements[self.cottage.uuidString] = [Placement(kind: .device, objectId: 5, x: 0.5, y: 0.5)]
            return String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
        }
        await deliver()
        XCTAssertNotNil(layout.paperProblem(in: cottage))
        var plan = DrawnPlan.sample
        try plan.addPaper(.left, 2)
        guard case .refused = layout.saveDrawing(plan, picture: "two.png", in: cottage, opened: opened, using: indigo) else {
            return XCTFail()
        }
        // The walls can change all the same.
        XCTAssertEqual(layout.saveDrawing(changed, picture: "two.png", in: cottage, opened: opened, using: indigo), .saved(cottage))
    }

    func testAnItemIsNeverLeftOffThePaper() async throws {
        let opened = try await makeCottage()
        edit(shared)
        add(Placement(kind: .device, objectId: 5, x: 0.001, y: 0.5))
        layout.endEditing(using: indigo)
        await settle()
        var plan = DrawnPlan.sample
        try plan.addPaper(.left, -0.3)
        let count = saves.count
        guard case .refused = layout.saveDrawing(plan, picture: "two.png", in: cottage, opened: opened, using: indigo) else {
            return XCTFail()
        }
        await settle()
        XCTAssertEqual(saves.count, count)
        XCTAssertNil(layout.editing)
    }

    // MARK: Pictures on the Indigo Mac

    func testPicturesAreSentAndOldOnesGo() async throws {
        var held: [CompanionPlugin.ImageInfo] = [], gone: [String] = []
        let pictures = DrawnPlanPictures(
            upload: { name, data in
                XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
                held.append(.init(name: name, size: data.count, modified: held.count, sha1: ""))
            }, list: { held }, delete: { gone.append($0) })
        let name = try await pictures.send(.sample, of: cottage)
        XCTAssertEqual(name, DrawnPlan.sample.pictureName(cottage))
        held = [.init(name: "Main Floor.png", size: 1, modified: 0, sha1: ""),
                .init(name: "Drawn plan 00000000 0123456789ab.png", size: 1, modified: 0, sha1: "")]
        for index in 1...9 { held.append(.init(name: "\(DrawnPlan.picturePrefix(cottage))\(index).png", size: 1, modified: index, sha1: "")) }
        await pictures.tidy(cottage) { nil }
        XCTAssertEqual(gone, [], "not while it isn't certain what the plans name")
        await pictures.tidy(cottage) { ["\(DrawnPlan.picturePrefix(cottage))2.png"] }
        XCTAssertEqual(Set(gone), Set([1, 3, 4].map { "\(DrawnPlan.picturePrefix(cottage))\($0).png" }))
    }

    func testAnUploadThatHangsIsGivenUp() async throws {
        var pictures = DrawnPlanPictures(upload: { _, _ in try await Task.sleep(for: .seconds(60)) }, list: { [] }, delete: { _ in })
        pictures.patience = .milliseconds(50)
        do { _ = try await pictures.send(DrawnPlan(), of: cottage); XCTFail("should have given up") } catch {}
    }

    // MARK: Drafts

    func testADraftIsOfferedUntilItIsStored() async throws {
        let drafts = DrawnPlanDrafts(demo: false)
        XCTAssertNil(drafts.offer(for: cottage, stored: nil))
        drafts.keep(.init(area: cottage, name: "Cottage", opened: nil, plan: .sample, trace: nil, finished: true))
        XCTAssertEqual(drafts.unstored([]).map(\.area), [cottage])
        XCTAssertEqual(drafts.unstored([cottage.uuidString]), [])
        let opened = try await makeCottage()
        XCTAssertNil(drafts.offer(for: cottage, stored: opened), "it says what the plan shows")
        XCTAssertNotNil(drafts.draft(of: cottage), "which may be this device's copy, not Indigo's")
        drafts.settle(with: try XCTUnwrap(layout.settledPlan).areas, shown: [])
        XCTAssertNil(drafts.draft(of: cottage), "Indigo holds it")

        drafts.keep(.init(area: cottage, name: "Cottage", opened: opened, plan: changed, trace: nil, finished: true))
        for _ in 0..<2 {
            XCTAssertEqual(drafts.offer(for: cottage, stored: opened)?.drawing, changed, "it lost a clash")
            XCTAssertEqual(drafts.offer(for: cottage, stored: DrawnPlanFile.write(DrawnPlan(), picture: nil))?.drawing, changed, "to another drawing")
            drafts.settle(with: try XCTUnwrap(layout.settledPlan).areas, shown: [cottage])
        }
    }

    /// The picture to trace: one file each, gone with the last thing that uses it, and with its plan.
    func testPicturesToTraceGoWhenNothingUsesThem() async throws {
        let drafts = DrawnPlanDrafts(demo: false), other = UUID()
        func add(_ byte: UInt8, _ area: UUID) throws -> PlanTrace {
            PlanTrace(shape: 1, on: DrawnPlan().paper, file: try XCTUnwrap(drafts.keepTrace(Data([byte]), of: area)))
        }
        let placed = try add(1, cottage), drafted = try add(2, cottage), unused = try add(3, cottage), others = try add(4, other)
        drafts.keepPlace(placed, of: cottage)
        drafts.keep(.init(area: cottage, name: nil, opened: nil, plan: .sample, trace: drafted))
        drafts.tidyTraces(of: cottage)
        XCTAssertEqual(drafts.trace(placed.file, of: cottage), Data([1]))
        XCTAssertEqual(drafts.trace(drafted.file, of: cottage), Data([2]))
        XCTAssertNil(drafts.trace(unused.file, of: cottage))
        XCTAssertNotNil(drafts.trace(others.file, of: other))
        drafts.remove(cottage)
        drafts.tidyTraces(of: cottage)
        XCTAssertNotNil(drafts.trace(placed.file, of: cottage), "for the next time")
        XCTAssertNil(drafts.trace(drafted.file, of: cottage))
        XCTAssertNil(DrawnPlanDrafts(demo: true).trace(placed.file, of: cottage))
        // The plan is deleted, here or on another device. A new one being drawn has its draft, and stays.
        drafts.keepPlace(others, of: other)
        drafts.keep(.init(area: other, name: "Shed", opened: nil, plan: .sample, trace: others))
        drafts.settle(with: [], shown: [cottage])
        XCTAssertNotNil(drafts.trace(placed.file, of: cottage), "this device shows it still")
        drafts.settle(with: [], shown: [])
        XCTAssertNil(drafts.trace(placed.file, of: cottage))
        XCTAssertNil(drafts.place(of: cottage))
        XCTAssertNotNil(drafts.trace(others.file, of: other))
        drafts.forgetHouse()
        XCTAssertNil(drafts.trace(others.file, of: other))
    }

    func testADamagedDraftIsNoDraft() throws {
        let drafts = DrawnPlanDrafts(demo: false)
        var plan = DrawnPlan()
        plan.paper = CGSize(width: -4, height: 1e300)
        drafts.keep(.init(area: cottage, name: nil, opened: nil, plan: plan, trace: nil))
        XCTAssertNil(drafts.draft(of: cottage))
        var trace = PlanTrace(shape: 1, on: DrawnPlan().paper)
        trace.width = 1e200
        drafts.keep(.init(area: cottage, name: nil, opened: nil, plan: .sample, trace: trace))
        XCTAssertNotNil(drafts.draft(of: cottage))
        XCTAssertNil(drafts.draft(of: cottage)?.trace)
    }
}
#endif
