import XCTest
@testable import IndigoHomeCore

/// When an edit of a plan sends anything, on which version, and that what it sends still holds everything it
/// didn't touch. The plugin's answer and the variable's sending are stand-ins; the store, the plugin's
/// published versions and the arrival of each copy from Indigo are the app's own.
@MainActor
final class PlanSavingTests: XCTestCase {
    private var settings: ServerSettings!
    private var indigo: IndigoStore!
    private var plugin: CompanionPlugin!
    private var layout: LayoutStore!
    /// What went to the plugin, and what was written into a variable.
    private var saves: [(layer: String, json: String, base: Int, force: Bool)] = []
    private var sends: [(layer: String, json: String)] = []
    private var sendFailures: [@MainActor (String) -> Void] = []
    private var sendWorks = true
    /// The plugin's answers, in order; when they run out, saved as the next version.
    private var answers: [Result<CompanionPlugin.SaveResult, Error>] = []
    /// Holds the plugin's next answer back until `release`.
    private var gate: CheckedContinuation<Void, Never>?
    private var holdAnswers = false
    private var unsent: Any?
    private let shared = LayoutStore.variableName
    private let robin = "floorplan_user_robin"
    private let areaID = UUID(), lampID = UUID(), runID = UUID(), stringID = UUID(), strangeID = UUID()

    override func setUp() async throws {
        unsent = UserDefaults.standard.object(forKey: "layoutUnsentLayers")
        UserDefaults.standard.removeObject(forKey: "layoutUnsentLayers")
        LayoutStore.cacheFolderForTests = FileManager.default.temporaryDirectory.appending(path: "plans-\(UUID())")
        settings = ServerSettings()
        saves = []; sends = []; sendFailures = []; sendWorks = true; answers = []; holdAnswers = false; gate = nil
        start()
    }

    /// The app launched: a new store, reading the cached files; nothing heard from Indigo yet.
    private func start() {
        indigo = IndigoStore(settings: settings)
        plugin = CompanionPlugin(indigo: indigo)
        layout = LayoutStore()
        layout.plugin = plugin
        layout.pluginSaveForTests = { [unowned self] layer, json, base, force in
            self.saves.append((layer, json, base, force))
            if self.holdAnswers { await withCheckedContinuation { self.gate = $0 } }
            guard !self.answers.isEmpty else { return .saved(version: base + 1) }
            return try self.answers.removeFirst().get()
        }
        layout.variableSendForTests = { [unowned self] layer, json, failed in
            guard self.sendWorks else { return false }
            self.sends.append((layer, json))
            self.sendFailures.append(failed)
            return true
        }
    }

    override func tearDown() async throws {
        LayoutStore.cacheFolderForTests.map { try? FileManager.default.removeItem(at: $0) }
        LayoutStore.cacheFolderForTests = nil
        UserDefaults.standard.set(unsent, forKey: "layoutUnsentLayers")
    }

    /// Indigo's variables as they are now: the shared plan (nil: no such variable), Robin's items, and the
    /// plugin's published versions (nil: no plugin). The store hears of them as the app's shell tells it.
    private func variables(_ json: String?, robin items: String? = nil, versions: [String: Int]? = nil,
                           connected: Bool = true) {
        var list = [variable(1, "isDaylight", "true")]
        if let versions {
            let counts = versions.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ", ")
            list.append(variable(2, "indigo_home_changes", "{\"plugin\": \"0.20.4\", \"versions\": {\(counts)}}"))
        }
        if let json { list.append(variable(3, shared, json)) }
        if let items { list.append(variable(4, robin, items)) }
        indigo.setForTests(connected ? .connected(.local) : .offline("test"), variables: list)
        if let items { layout.applyRemotePeople([robin: items]) }
        layout.applyRemote(json, indigo: indigo)
    }

    private func variable(_ id: Int, _ name: String, _ value: String) -> JSONValue {
        let data = try! JSONSerialization.data(withJSONObject: ["id": id, "name": name, "value": value])
        return try! JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Lets the save tasks run to their end.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private func release() async {
        holdAnswers = false
        gate?.resume()
        gate = nil
        await settle()
    }

    /// Lets one answer through and holds the next save's back too.
    private func releaseOne() async {
        let waiting = gate
        gate = nil
        waiting?.resume()
        await settle()
    }

    private func moveLamp(_ x: Double) {
        layout.movePlacement(lampID, in: areaID, to: CGPoint(x: x, y: 0.25))
    }

    private var lampX: Double? { layout.placement(lampID, in: areaID)?.x }
    private var planName: String? { layout.area(areaID)?.name }

    private func person(_ device: Int) -> String {
        #"{"version":1,"placements":{"\#(areaID)":[{"id":"\#(lampID)","kind":"device","objectId":\#(device),"x":0.5,"y":0.5}]},"hidden":[]}"#
    }

    /// A shared plan from a newer build: an unknown field on an item, on the area, an item of an unknown
    /// kind, and an area this build can't read.
    private func plan(name: String = "Main Floor") -> String {
        """
        {"version":1,"areas":[
          {"id":"\(areaID)","name":"\(name)","darkMode":"dim","stylized":false,"season":"winter","placements":[
            {"id":"\(lampID)","kind":"device","objectId":5,"x":0.25,"y":0.5,"confirm":true,"glow":{"depth":3}},
            {"id":"\(runID)","kind":"shadeGroup","objectId":0,"x":0.1,"y":0.1,"label":"Bay","shades":[7,8],
             "path":[[0.1,0.1],[0.3,0.1]],"slats":2},
            {"id":"\(stringID)","kind":"device","objectId":6,"x":0.5,"y":0.5,"style":"string","endX":0.75,"endY":0.5,"hum":true},
            {"id":"\(strangeID)","kind":"hologram","objectId":9,"beam":"blue"}]},
          ["not an area"]]}
        """
    }

    private func objects(_ json: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
    }

    private func items(_ json: String) throws -> [[String: Any]] {
        let area = try XCTUnwrap((objects(json)["areas"] as? [Any])?.first as? [String: Any])
        return try XCTUnwrap(area["placements"] as? [[String: Any]])
    }

    // MARK: Nothing changed, nothing sent

    func testLookingSendsNothing() async {
        variables(plan(), versions: [shared: 4])
        layout.beginEditing(.shared)
        layout.save(using: indigo)          // an item's sheet, or Add to Plan, closed again
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertTrue(saves.isEmpty && sends.isEmpty)
        XCTAssertFalse(layout.isEditing)
    }

    /// Someone else saved while this device was only looking: theirs comes in, and isn't overwritten.
    func testLookingTakesInWhatOthersSavedMeanwhile() async {
        variables(plan(), versions: [shared: 4])
        layout.beginEditing(.shared)
        variables(plan(name: "Theirs"), versions: [shared: 5])
        XCTAssertEqual(planName, "Main Floor")
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertTrue(saves.isEmpty)
        XCTAssertEqual(planName, "Theirs")
    }

    /// A real edit goes out on the version it began from, not the newer one published since, so the plugin
    /// sees the clash.
    func testAnEditGoesOutOnTheVersionItBeganFrom() async {
        variables(plan(), versions: [shared: 4])
        layout.beginEditing(.shared)
        variables(plan(name: "Theirs"), versions: [shared: 5])
        moveLamp(0.5)
        answers = [.success(.conflict(version: 5, json: plan(name: "Theirs")))]
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [4])
        XCTAssertEqual(saves.map(\.force), [false])
        XCTAssertEqual(layout.conflict?.theirVersion, 5)
        XCTAssertEqual(lampX, 0.5)          // mine stays until it is answered
        layout.resolveConflict(keepMine: false, using: indigo)
        XCTAssertEqual(planName, "Theirs")
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    /// The order changed outside an edit, then saved in one of its own (`finishReordering`).
    func testAChangeMadeBeforeTheEditBeganIsSent() async {
        variables(plan(), versions: [shared: 4])
        layout.layout.areas.append(Area(name: "Porch"))
        layout.beginEditing(.shared)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [4])
    }

    /// Closing a sheet, then Done, with the plugin's answer still out, and again once it has come.
    func testAChangeIsSentOnceThroughThePlugin() async {
        variables(plan(), versions: [shared: 4])
        layout.beginEditing(.shared)
        moveLamp(0.5)
        holdAnswers = true
        layout.save(using: indigo)
        await settle()
        layout.save(using: indigo)
        await release()
        layout.save(using: indigo)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.count, 1)
        // Put back where it was: the stored copy is the moved one, so that is a change.
        layout.beginEditing(.shared)
        layout.movePlacement(lampID, in: areaID, to: CGPoint(x: 0.25, y: 0.5))
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [4, 5])
    }

    /// Moved, and put back before the first answer came: the second still has to go.
    func testPutBackWhileTheFirstSaveIsOutIsSentToo() async {
        variables(plan(), versions: [shared: 4])
        layout.beginEditing(.shared)
        moveLamp(0.5)
        holdAnswers = true
        layout.save(using: indigo)
        layout.movePlacement(lampID, in: areaID, to: CGPoint(x: 0.25, y: 0.5))
        layout.endEditing(using: indigo)
        await settle()
        await release()
        XCTAssertEqual(saves.map(\.base), [4, 5])
        XCTAssertEqual(lampX, 0.25)
    }

    // MARK: 1. Sent, then someone else saved on top

    func testDoneDoesntSendAgainOverSomeoneElsesLaterSave() async {
        variables(plan(), versions: [shared: 1])
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.save(using: indigo)
        await settle()
        variables(saves[0].json, versions: [shared: 2])                 // mine, back from Indigo
        variables(plan(name: "Theirs"), versions: [shared: 3])
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(planName, "Theirs")
    }

    /// The same when only the latest of the two copies was seen, before the plugin's answer.
    func testALaterSaveSeenBeforeTheAnswerComesInAfterIt() async {
        variables(plan(), versions: [shared: 1])
        layout.beginEditing(.shared)
        moveLamp(0.5)
        holdAnswers = true
        layout.save(using: indigo)
        await settle()
        variables(plan(name: "Theirs"), versions: [shared: 3])
        layout.endEditing(using: indigo)
        XCTAssertEqual(lampX, 0.5)
        await release()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(planName, "Theirs")
    }

    /// Two quick moves: the first one's copy coming back is this device's own, not someone else's.
    func testOwnEarlierSaveComingBackIsDropped() async {
        variables(plan(), versions: [shared: 1])
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.save(using: indigo)
        moveLamp(0.75)
        layout.save(using: indigo)
        await settle()
        variables(saves[0].json, versions: [shared: 2])
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.count, 2)
        XCTAssertEqual(lampX, 0.75)
        variables(saves[1].json, versions: [shared: 3])
        XCTAssertEqual(lampX, 0.75)
    }

    // MARK: 2. An edit begun before Indigo's data arrived

    /// A launch with the plan cached, as it was when last seen.
    private func startWithCachedPlan() {
        variables(plan(), robin: person(5), versions: [shared: 4, robin: 2])
        start()
        XCTAssertEqual(planName, "Main Floor")
    }

    func testLookingBeforeIndigosDataTakesInTheNewerPlan() async {
        startWithCachedPlan()
        layout.beginEditing(.shared)
        variables(plan(name: "Theirs"), versions: [shared: 9])
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertTrue(saves.isEmpty && sends.isEmpty)
        XCTAssertEqual(planName, "Theirs")
        // And with Done pressed before anything arrived.
        start()
        layout.beginEditing(.shared)
        layout.endEditing(using: indigo)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        variables(plan(name: "Later"), versions: [shared: 10])
        XCTAssertEqual(planName, "Later")
    }

    /// The plugin would let an admin's save on an old copy replace everyone's, so it isn't sent: it is asked.
    func testAnEditOfAnOldCopyIsAskedAboutNotSent() async {
        startWithCachedPlan()
        layout.beginEditing(.shared)
        variables(plan(name: "Theirs"), versions: [shared: 9])
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertTrue(saves.isEmpty && sends.isEmpty)
        XCTAssertEqual(layout.conflict?.theirVersion, 9)
        XCTAssertTrue(layout.conflict?.theirs.contains("Theirs") ?? false)
        XCTAssertEqual(lampX, 0.5)
        layout.resolveConflict(keepMine: true, using: indigo)
        await settle()
        // As the change on an older copy it is, so the plugin's clash rule applies, and never forced.
        XCTAssertEqual(saves.map(\.base), [0])
        XCTAssertEqual(saves.map(\.force), [false])
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    /// Nobody changed it since: no question, and the save is on the stored version.
    func testAnEditOfAnOldCopyThatIsStillTheStoredOneIsSent() async {
        startWithCachedPlan()
        layout.beginEditing(.shared)
        moveLamp(0.5)
        variables(plan(), versions: [shared: 9])
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertNil(layout.conflict)
        XCTAssertEqual(saves.map(\.base), [9])
        XCTAssertEqual(saves.map(\.force), [false])
        XCTAssertEqual(lampX, 0.5)
    }

    /// The plugin has a copy but the variable isn't there to compare with: base 0, which `home_store.py`
    /// takes only where nothing was ever stored.
    func testWithNothingToCompareTheBaseIsZero() async {
        startWithCachedPlan()
        layout.beginEditing(.shared)
        variables(nil, versions: [shared: 9])
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [0])
    }

    func testABrandNewHousesFirstPlanIsSent() async {
        variables(nil, versions: ["people": 1])
        layout.beginEditing(.shared)
        layout.addArea(name: "Porch", imageName: nil, imageURL: nil)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [0])
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    func testSomeonesOwnItemsEditedBeforeIndigosData() async {
        startWithCachedPlan()
        layout.beginEditing(.person(robin))
        variables(plan(), robin: person(6), versions: [shared: 4, robin: 7])
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertTrue(saves.isEmpty)
        XCTAssertEqual(layout.people[robin]?.placements[areaID.uuidString]?.first?.objectId, 6)

        start()
        layout.beginEditing(.person(robin))
        layout.toggleHidden(runID)
        variables(plan(), robin: person(8), versions: [shared: 4, robin: 9])
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertTrue(saves.isEmpty)
        XCTAssertEqual(layout.conflict?.layer, robin)
    }

    func testSomeonesOwnItemsTheSame() async {
        variables(plan(), robin: person(5), versions: [shared: 4, robin: 2])
        layout.beginEditing(.person(robin))
        variables(plan(), robin: person(6), versions: [shared: 4, robin: 3])
        layout.applyRemotePeople([robin: person(6), "floorplan_user_jordan": "{}"])      // someone else's changed too
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertTrue(saves.isEmpty)
        XCTAssertEqual(layout.people[robin]?.placements[areaID.uuidString]?.first?.objectId, 6)

        layout.beginEditing(.person(robin))
        layout.toggleHidden(runID)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.layer), [robin])
        XCTAssertEqual(saves.map(\.base), [3])
    }

    // MARK: Older copies arriving after the plugin's answer (second review)

    private var robinsDevice: Int? { layout.people[robin]?.placements[areaID.uuidString]?.first?.objectId }

    /// Robin's items: edited here while person(6), version 2, arrived; the answer comes before any echo.
    private func editRobinsItemsMeanwhileChanged(_ answer: CompanionPlugin.SaveResult) async {
        variables(plan(), robin: person(5), versions: [shared: 1, robin: 1])
        answers = [.success(answer)]
        layout.beginEditing(.person(robin))
        layout.toggleHidden(runID)
        variables(plan(), robin: person(6), versions: [shared: 1, robin: 2])
        holdAnswers = true
        layout.endEditing(using: indigo)
        await settle()
        await release()
    }

    /// 1a. This device's save won: its own copy coming back is taken in, over the older one held back.
    func testPersonalItemsFollowTheirOwnWinningSave() async {
        await editRobinsItemsMeanwhileChanged(.saved(version: 3))
        variables(plan(), robin: saves[0].json, versions: [shared: 1, robin: 3])
        XCTAssertEqual(robinsDevice, 5)
        XCTAssertEqual(layout.people[robin]?.hidden, [runID])
    }

    /// 1a, after the plugin kept someone else's.
    func testPersonalItemsFollowTheKeptCopy() async {
        await editRobinsItemsMeanwhileChanged(.kept(version: 3, json: person(7), reason: "First."))
        variables(plan(), robin: person(7), versions: [shared: 1, robin: 3])
        XCTAssertEqual(robinsDevice, 7)
    }

    /// 1b. Theirs was kept as version 3; version 2's copy comes late, and is edited before 3's arrives.
    func testAnEditOfALateOlderCopyAfterKeptIsntOnTheNewerVersion() async {
        variables(plan(), versions: [shared: 1])
        answers = [.success(.kept(version: 3, json: plan(name: "Third"), reason: "First."))]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(planName, "Third")
        variables(plan(name: "Second"), versions: [shared: 2])
        layout.beginEditing(.shared)
        moveLamp(0.75)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(planName, "Second")
        XCTAssertEqual(saves.map(\.base), [1, 2])
    }

    func testPersonalItemsLateOlderCopyAfterKeptIsntOnTheNewerVersion() async {
        variables(plan(), robin: person(5), versions: [shared: 1, robin: 1])
        answers = [.success(.kept(version: 3, json: person(7), reason: "First."))]
        layout.beginEditing(.person(robin))
        layout.toggleHidden(runID)
        layout.endEditing(using: indigo)
        await settle()
        variables(plan(), robin: person(6), versions: [shared: 1, robin: 2])
        layout.beginEditing(.person(robin))
        layout.toggleHidden(runID)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [1, 2])
    }

    /// 1c. The same after this device's own save won as version 3.
    func testAnEditOfAnOlderCopyAfterAWinIsntOnTheNewerVersion() async {
        variables(plan(), versions: [shared: 1])
        answers = [.success(.saved(version: 3))]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        variables(plan(name: "Second"), versions: [shared: 2])
        holdAnswers = true
        layout.endEditing(using: indigo)
        await settle()
        await release()
        XCTAssertEqual(planName, "Second")
        layout.beginEditing(.shared)
        moveLamp(0.75)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [1, 2])
    }

    func testPersonalItemsOlderCopyAfterAWinIsntOnTheNewerVersion() async {
        await editRobinsItemsMeanwhileChanged(.saved(version: 3))
        XCTAssertEqual(robinsDevice, 6)
        layout.beginEditing(.person(robin))
        layout.toggleHidden(runID)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.map(\.base), [1, 2])
    }

    // MARK: Two quick changes (second review)

    /// One change after another to a layer: the shared plan's lamp, or what Robin hides.
    private func change(_ layer: String, _ step: Int) {
        if layer == shared { moveLamp(Double(step) / 10) } else { layout.toggleHidden([runID, stringID, strangeID][step - 1]) }
    }

    private func beginTwoQuickChanges(_ layer: String, answers: [Result<CompanionPlugin.SaveResult, Error>]) async {
        saves = []
        start()
        variables(plan(), robin: person(5), versions: [shared: 4, robin: 4])
        self.answers = answers
        layout.beginEditing(layer == shared ? .shared : .person(robin))
        holdAnswers = true
        change(layer, 1)
        layout.save(using: indigo)
        change(layer, 2)
        layout.save(using: indigo)
        await settle()
    }

    private func stored(_ layer: String) -> String { layer == shared ? plan() : person(5) }
    private func theirs(_ layer: String) -> String { layer == shared ? plan(name: "Theirs") : person(6) }

    /// This device's copy, as a save of it reads.
    private func assertLastSaveIsWhatShows(_ layer: String, line: UInt = #line) throws {
        let data = Data(try XCTUnwrap(saves.last).json.utf8)
        if layer == shared {
            XCTAssertEqual(try JSONDecoder().decode(FloorplanLayout.self, from: data), layout.layout, line: line)
        } else {
            XCTAssertEqual(try JSONDecoder().decode(PersonalLayout.self, from: data), layout.people[robin], line: line)
        }
    }

    /// Only the number had moved: the later change goes out on it, once, and nothing is forced.
    func testTheLaterOfTwoQuickChangesLandsLast() async throws {
        for layer in [shared, robin] {
            await beginTwoQuickChanges(layer, answers: [.success(.conflict(version: 6, json: stored(layer)))])
            layout.endEditing(using: indigo)
            await release()
            XCTAssertEqual(saves.map(\.base), [4, 6])
            XCTAssertEqual(saves.map(\.force), [false, false])
            try assertLastSaveIsWhatShows(layer)
            XCTAssertNil(layout.conflict)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
        }
    }

    /// One change whose number had moved is sent again by itself, not forced, and only once.
    func testSendingAgainBecauseTheNumberMovedStops() async {
        for layer in [shared, robin] {
            saves = []
            start()
            variables(plan(), robin: person(5), versions: [shared: 4, robin: 4])
            answers = (5..<25).map { .success(.conflict(version: $0, json: stored(layer))) }
            layout.beginEditing(layer == shared ? .shared : .person(robin))
            change(layer, 1)
            layout.endEditing(using: indigo)
            await settle()
            XCTAssertEqual(saves.map(\.base), [4, 5])
            XCTAssertEqual(saves.map(\.force), [false, false])
            XCTAssertEqual(layout.unsentLayers, [layer])        // Send Again tries once more
            layout.forgetHouse()
        }
    }

    /// Keep Mine while the later change's save is still out: that one is what is kept.
    func testKeepMineKeepsTheLatestChange() async throws {
        for layer in [shared, robin] {
            let refused = Result<CompanionPlugin.SaveResult, Error>.success(.conflict(version: 5, json: theirs(layer)))
            await beginTwoQuickChanges(layer, answers: [refused, refused])
            await releaseOne()
            XCTAssertEqual(saves.count, 2)
            XCTAssertNotNil(layout.conflict)
            layout.resolveConflict(keepMine: true, using: indigo)
            await release()
            XCTAssertEqual(saves.map(\.base), [4, 4, 5])
            try assertLastSaveIsWhatShows(layer)
            XCTAssertNil(layout.conflict)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
        }
    }

    /// The same when the plugin takes the later one after all: the earlier isn't sent on top of it.
    func testKeepMineDoesntSendTheEarlierChangeOverTheLater() async throws {
        for layer in [shared, robin] {
            await beginTwoQuickChanges(layer, answers: [.success(.conflict(version: 5, json: theirs(layer))),
                                                        .success(.saved(version: 6))])
            await releaseOne()
            layout.resolveConflict(keepMine: true, using: indigo)
            await release()
            XCTAssertEqual(saves.count, 2)
            try assertLastSaveIsWhatShows(layer)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
        }
    }

    /// And one made while the question was open, with the one before it still out.
    func testKeepMineKeepsAChangeMadeWhileAsked() async throws {
        for layer in [shared, robin] {
            let refused = Result<CompanionPlugin.SaveResult, Error>.success(.conflict(version: 5, json: theirs(layer)))
            await beginTwoQuickChanges(layer, answers: [refused, refused])
            await releaseOne()
            change(layer, 3)
            layout.save(using: indigo)
            layout.resolveConflict(keepMine: true, using: indigo)
            await release()
            XCTAssertEqual(saves.map(\.base), [4, 4, 5])
            try assertLastSaveIsWhatShows(layer)
            XCTAssertNil(layout.conflict)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
        }
    }

    /// Use Theirs with the later change still out, whatever its answer turns out to be: theirs stays here, and
    /// ends up in Indigo.
    func testUseTheirsWhateverTheLaterAnswer() async throws {
        let later: [Result<CompanionPlugin.SaveResult, Error>] = [
            .success(.saved(version: 6)), .success(.conflict(version: 5, json: "")), .failure(URLError(.timedOut)),
            .failure(CompanionPlugin.PluginError.notConnected)]
        for layer in [shared, robin] {
            for answer in later {
                await beginTwoQuickChanges(layer, answers: [.success(.conflict(version: 5, json: theirs(layer))), answer])
                await releaseOne()
                XCTAssertEqual(saves.count, 2)
                layout.resolveConflict(keepMine: false, using: indigo)
                await release()
                XCTAssertTrue(sends.isEmpty)
                XCTAssertNil(layout.conflict)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
                XCTAssertEqual(layer == shared ? planName == "Theirs" : robinsDevice == 6, true)
                if case .success(.saved) = answer {
                    XCTAssertEqual(saves.map(\.base), [4, 4, 6])       // theirs again, over the one taken
                    try assertLastSaveIsWhatShows(layer)
                } else {
                    XCTAssertEqual(saves.count, 2)
                }
                layout.forgetHouse()
            }
        }
    }

    /// Discard My Change while it is being sent again.
    func testDiscardDropsAChangeBeingSentAgain() async throws {
        variables(plan(), versions: [shared: 4])
        answers = [.failure(URLError(.timedOut)), .success(.saved(version: 5))]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        await settle()
        holdAnswers = true
        layout.retryUnsent(using: indigo)
        await settle()
        layout.discardUnsent(using: indigo)
        XCTAssertEqual(lampX, 0.25)
        await release()
        XCTAssertEqual(saves.map(\.base), [4, 4, 5])
        try assertLastSaveIsWhatShows(shared)
        XCTAssertEqual(lampX, 0.25)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    // MARK: 3. Offline

    func testAnOfflineChangeIsKeptAndSentAgain() async {
        variables(plan(), versions: [shared: 4])
        sendWorks = false
        answers = [.failure(CompanionPlugin.PluginError.notConnected)]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(layout.unsentLayers, [shared])
        // Back, and nobody changed anything: no question, and Send Again sends it on the stored version.
        sendWorks = true
        variables(nil, versions: [shared: 4])
        variables(plan(), versions: [shared: 4])
        XCTAssertEqual(lampX, 0.5)
        XCTAssertNil(layout.conflict)
        layout.retryUnsent(using: indigo)
        await settle()
        XCTAssertEqual(saves.last?.base, 4)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    /// The same where there is no plugin, and after a relaunch, with someone else's change in between.
    func testAnOfflineChangeSurvivesARelaunchAndIsOfferedAsAClash() async {
        variables(plan())
        sendWorks = false
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        XCTAssertEqual(layout.unsentLayers, [shared])
        start()
        XCTAssertEqual(layout.unsentLayers, [shared])
        XCTAssertEqual(lampX, 0.5)
        sendWorks = true
        variables(plan(name: "Theirs"))
        XCTAssertEqual(lampX, 0.5)
        XCTAssertNotNil(layout.conflict)
        layout.resolveConflict(keepMine: true, using: indigo)
        XCTAssertEqual(sends.count, 1)
        variables(sends[0].json)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        XCTAssertEqual(lampX, 0.5)
    }

    /// Launched with no connection at all: Indigo's variables aren't known.
    func testAChangeMadeBeforeEverConnectingIsKept() async {
        startWithCachedPlan()
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        XCTAssertEqual(layout.unsentLayers, [shared])
        variables(plan(name: "Theirs"), versions: [shared: 9])
        XCTAssertEqual(lampX, 0.5)
        XCTAssertNotNil(layout.conflict)
    }

    /// No plugin and no variable: there is nowhere to send it, so nothing waits for ever.
    func testAHouseWithNoPlanVariableShowsNothingWaiting() {
        layout.beginEditing(.shared)
        layout.addArea(name: "Porch", imageName: nil, imageURL: nil)
        layout.endEditing(using: indigo)                    // not connected yet
        XCTAssertEqual(layout.unsentLayers, [shared])
        variables(nil)
        layout.indigoAnswered(indigo)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        layout.beginEditing(.shared)
        layout.addArea(name: "Attic", imageName: nil, imageURL: nil)
        layout.endEditing(using: indigo)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        XCTAssertEqual(layout.layout.areas.count, 2)
        // The variable made later, empty, gets the plan.
        variables("")
        XCTAssertEqual(sends.count, 1)
    }

    func testATimeoutKeepsTheChangeWaiting() async {
        variables(plan(), versions: [shared: 4])
        answers = [.failure(URLError(.timedOut))]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(layout.unsentLayers, [shared])
        // It had been taken after all: the copy comes back, and nothing waits.
        variables(saves[0].json, versions: [shared: 5])
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        XCTAssertEqual(lampX, 0.5)
    }

    /// Someone else's copy seen while the answer was out isn't lost, nor is mine, when the answer never comes.
    func testATimeoutWithSomeoneElsesCopySeenIsAsked() async {
        variables(plan(), versions: [shared: 4])
        answers = [.failure(URLError(.timedOut))]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        holdAnswers = true
        layout.endEditing(using: indigo)
        await settle()
        variables(plan(name: "Theirs"), versions: [shared: 5])
        await release()
        XCTAssertEqual(lampX, 0.5)
        XCTAssertNotNil(layout.conflict)
    }

    /// The plugin's rule kept theirs: theirs shows, its reason too, and a save queued behind mine is dropped
    /// with it (it would have gone out on their version and replaced theirs).
    func testKeptTheirsDropsWhatWasQueuedBehind() async {
        variables(plan(), versions: [shared: 4])
        answers = [.success(.kept(version: 5, json: plan(name: "Theirs"), reason: "Theirs was first."))]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.save(using: indigo)
        moveLamp(0.75)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(planName, "Theirs")
        XCTAssertEqual(layout.keptNotice, "Theirs was first.")
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    // MARK: 4. Through the variable

    /// Handed over isn't stored: until the copy comes back from Indigo, Done sends it again.
    func testWithoutThePluginDoneSendsAgainUntilTheCopyComesBack() {
        variables(plan())
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.save(using: indigo)
        layout.endEditing(using: indigo)
        XCTAssertEqual(sends.count, 2)
        XCTAssertEqual(sends[0].json, sends[1].json)
        variables(sends[1].json)
        layout.beginEditing(.shared)
        layout.endEditing(using: indigo)
        XCTAssertEqual(sends.count, 2)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        XCTAssertEqual(lampX, 0.5)
    }

    func testASendThatFailsAfterwardsWaits() {
        variables(plan())
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        sendFailures[0]("the connection was lost")
        XCTAssertEqual(layout.unsentLayers, [shared])
        XCTAssertEqual(layout.unsentReason, "the connection was lost")
        layout.retryUnsent(using: indigo)
        XCTAssertEqual(sends.count, 2)
        variables(sends[1].json)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    /// Lost without a word: after reconnecting Indigo still has the copy from before. Mine isn't replaced.
    func testASendLostWithoutAWordIsNoticedWhenTheOldCopyComesBack() {
        variables(plan())
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        variables(nil)
        variables(plan())
        XCTAssertEqual(lampX, 0.5)
        XCTAssertEqual(layout.unsentLayers, [shared])
        XCTAssertNil(layout.conflict)
    }

    func testThePluginTurnedOffSendsThroughTheVariable() async {
        variables(plan(), versions: [shared: 4])
        answers = [.failure(CompanionPlugin.PluginError.unavailable("off"))]
        layout.beginEditing(.shared)
        moveLamp(0.5)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(sends.count, 1)
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        variables(sends[0].json, versions: [shared: 5])
        XCTAssertEqual(lampX, 0.5)
    }

    // MARK: Nothing dropped

    /// Every kind of edit the mouse makes, on a plan from a newer build: only what was edited differs.
    func testEveryEditKeepsWhatItDidntTouch() throws {
        variables(plan())
        layout.beginEditing(.shared)

        let size = CGSize(width: 800, height: 600)
        // The lamp, dragged.
        let lamp = try XCTUnwrap(layout.placement(lampID, in: areaID))
        var drag = PlanDrag(start: .zero, origin: [PlanGeometry.shown(CGPoint(x: lamp.x, y: lamp.y), in: size, tilt: nil)])
        drag.move(to: CGPoint(x: 200, y: 0), in: size)
        layout.movePlacement(lampID, in: areaID, to: try XCTUnwrap(drag.units(replacing: [CGPoint(x: lamp.x, y: lamp.y)], in: size, tilt: nil)?.first))
        // A bend.
        var run = try XCTUnwrap(layout.placement(runID, in: areaID))
        run.addBend()
        layout.updatePlacement(run, in: areaID)
        // The string's far end.
        var string = try XCTUnwrap(layout.placement(stringID, in: areaID))
        string.endY = 0.75
        layout.updatePlacement(string, in: areaID)
        // A new device, and a copy of the lamp taken out again.
        layout.addPlacement(kind: .device, objectId: 11, to: areaID)
        let copy = try XCTUnwrap(layout.duplicatePlacement(lampID, in: areaID))
        layout.removePlacement(copy, from: areaID)
        layout.endEditing(using: indigo)

        let json = try XCTUnwrap(sends.last?.json)
        let before = try items(plan()), after = try items(json)
        func item(_ list: [[String: Any]], _ id: UUID) throws -> [String: Any] {
            try XCTUnwrap(list.first { $0["id"] as? String == id.uuidString })
        }
        XCTAssertEqual(after.count, before.count + 1)
        for (id, changed) in [(lampID, ["x"]), (runID, ["path"]), (stringID, ["endY"])] {
            let old = try item(before, id), new = try item(after, id)
            for (key, value) in old where !changed.contains(key) {
                XCTAssertEqual(new[key] as? NSObject, value as? NSObject, "\(key) of \(id)")
            }
        }
        XCTAssertEqual(try item(after, lampID)["x"] as? Double, 0.5)
        XCTAssertEqual(try item(after, runID)["path"] as? [[Double]], [[0.1, 0.1], [0.2, 0.1], [0.3, 0.1]])
        // The item and the area this build can't read, and the area's own new field.
        XCTAssertEqual(after.first { $0["kind"] as? String == "hologram" }?["beam"] as? String, "blue")
        let areas = try XCTUnwrap(objects(json)["areas"] as? [Any])
        XCTAssertEqual((areas.first as? [String: Any])?["season"] as? String, "winter")
        XCTAssertEqual(areas.last as? [String], ["not an area"])
    }
}
