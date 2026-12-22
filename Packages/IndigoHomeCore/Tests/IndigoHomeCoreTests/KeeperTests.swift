import XCTest
@testable import IndigoHomeCore

/// Keeper in the app: the checks as the plugin takes them, saving beside other people, and the demo house.
@MainActor
final class KeeperTests: XCTestCase {
    // MARK: The checks

    /// `Server/tests/keeper_app_checks.json`: what the app writes, which `test_keeper.py` gives to the plugin's rules.
    func testTheAppsChecksAreWhatThePluginIsTestedWith() throws {
        var variable = KeeperCondition(.variable)
        variable.object = 3002
        variable.comparison = "notEqual"
        variable.value = "Away"
        var device = KeeperCondition(.device)
        device.object = 1001
        device.comparison = "off"
        var days = KeeperCondition(.days)
        days.days = ["sun", "mon"]
        var inner = KeeperCondition(.group)
        inner.group.conditions = [variable, device, KeeperCondition(.daylight), days]
        var evening = KeeperCheck(name: "Evening", tags: ["evening", "light"], should: .level,
                                  when: KeeperGroup([KeeperCondition(.time), inner]))
        evening.raw["id"] = .string("A")
        evening.matchAll = true
        evening.except = ["outdoor"]
        evening.level = 30
        evening.putBack = true
        var locked = KeeperCheck(name: "Locked", tags: ["security"], should: .level)
        locked.raw["id"] = .string("B")
        locked.should = .locked                     // the level goes with it
        locked.mode = .off
        var document = try KeeperDocument(json: "")
        document.checks = [evening, locked]

        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Server/tests/keeper_app_checks.json").standardized
        XCTAssertEqual(document, try KeeperDocument(json: String(contentsOf: file, encoding: .utf8)))
        XCTAssertEqual(try KeeperDocument(json: document.json), document)
        XCTAssertEqual(evening.summary, "evening and light: 30%")
        XCTAssertEqual(inner.kind, .group)
    }

    func testWhatANewerBuildAddedIsKept() throws {
        let json = #"{"checks":[{"future":7,"id":"x","mode":"report","name":"N","should":{"state":"warm","tint":2},"tags":["a"],"when":{"conditions":[{"phase":"full","type":"moon"}],"match":"all"}}],"later":true}"#
        var document = try KeeperDocument(json: json)
        XCTAssertNil(document.checks[0].should)
        XCTAssertNil(document.checks[0].when.conditions[0].kind)
        XCTAssertEqual(document.checks[0].shouldWords, "warm")
        document.checks[0].name = "M"
        XCTAssertEqual(try document.json, json.replacingOccurrences(of: #""N""#, with: #""M""#))
        XCTAssertThrowsError(try KeeperDocument(json: "[]"))
    }

    /// Review, 12 December 2026: the editor said "is on or open" for a lock, where Indigo's on means locked.
    func testALocksConditionSaysLocked() throws {
        let indigo = IndigoStore(settings: ServerSettings())
        DemoHouse.load(into: indigo)
        func device(_ name: String) throws -> IndigoDevice {
            try XCTUnwrap(indigo.devices.values.first { $0.name == name }, name)
        }
        let plain = ["on": "is on or open", "off": "is off or closed"]
        let lock = ["on": "is locked", "off": "is unlocked"]
        func words(_ device: IndigoDevice?, _ layout: FloorplanLayout = FloorplanLayout()) -> [String: String] {
            Dictionary(uniqueKeysWithValues: KeeperCondition.deviceChoices(for: device, layout: layout).map { ($0.value, $0.words) })
        }
        for name in ["Front Door Lock", "Side Entry"] { XCTAssertEqual(words(try device(name)), lock, name) }
        for name in ["Two-Car Garage Door", "Front Porch Lights", "Back Porch Shade"] { XCTAssertEqual(words(try device(name)), plain, name) }
        XCTAssertEqual(words(nil), plain)
        // A plan that says this lock reports the other way round turns the words round too.
        let id = try device("Front Door Lock").id
        func plan(_ inverts: [Bool]) -> FloorplanLayout {
            FloorplanLayout(areas: [Area(name: "Main", placements: inverts.map { Placement(kind: .device, objectId: id, x: 0, y: 0, invert: $0) })])
        }
        XCTAssertEqual(words(try device("Front Door Lock"), plan([false])), lock)
        XCTAssertEqual(words(try device("Front Door Lock"), plan([true])), ["on": "is unlocked", "off": "is locked"])
        XCTAssertEqual(words(try device("Front Door Lock"), plan([true, false])), ["on": "is on", "off": "is off"])
        // Where a plan's word differs from Indigo's, "open" or "locked" could be the wrong way round: only on and off.
        let door = try device("Two-Car Garage Door"), bare = ["on": "is on", "off": "is off"]
        func shown(_ device: IndigoDevice, invert: Bool = false, style: DeviceStyle = .auto) -> FloorplanLayout {
            FloorplanLayout(areas: [Area(name: "Main", placements: [Placement(kind: .device, objectId: device.id, x: 0, y: 0, style: style, invert: invert)])])
        }
        XCTAssertEqual(words(door, shown(door)), plain)
        XCTAssertEqual(words(door, shown(door, invert: true)), bare)
        let lights = try device("Front Porch Lights")
        XCTAssertEqual(words(lights, shown(lights, style: .lock)), bare)
        XCTAssertEqual(words(lights, shown(door, invert: true)), plain, "another device's plan item")
        // What the plugin is sent stays Indigo's on and off.
        XCTAssertEqual(KeeperCondition(.device).comparison, "on")
    }

    func testTimes() {
        XCTAssertEqual(KeeperCondition.minutes("23:05"), 1385)
        XCTAssertEqual(KeeperCondition.clock(1385), "23:05")
        for wrong in ["24:00", "12", "12:60", "", "a:b", "-1:00"] { XCTAssertNil(KeeperCondition.minutes(wrong), wrong) }
    }

    func testThePluginsReply() throws {
        let json = #"""
        {"version": 3, "now": 5.5, "fix": {"available": false, "why": "Not yet."}, "checks": [
         {"id": "a", "name": "Night", "state": "applies", "since": 100.0, "next": 900.5, "refused": null, "problem": null,
          "report": {"at": 280.0, "problem": null, "counts": {"missed": 1}, "leftOut": [{"id": 4, "name": "Shade", "why": "cover", "reason": "a shade or blind"}],
           "devices": [{"id": 1, "name": "Lamp", "verdict": "missed", "words": "on: …", "right": false, "neverActs": false},
                       {"id": 2, "name": "Cans", "verdict": "asItShouldBe", "words": "off", "right": true, "neverActs": false},
                       {"id": 3, "name": "New", "verdict": "somethingNew", "words": "?", "right": null, "neverActs": false, "overruledBy": {"id": "p", "name": "Panic"}}]}},
         {"id": null, "name": "A check", "state": "unreadable", "since": null, "next": null, "report": null, "problem": "it has no id"}]}
        """#
        let reply = try JSONDecoder().decode(CompanionPlugin.KeeperReply.self, from: Data(json.utf8))
        let report = try XCTUnwrap(reply.checks[0].report)
        XCTAssertEqual(report.summary, "1 missed a command, 1 can\u{2019}t tell, 1 as it should be")
        XCTAssertEqual(report.worst, .missed)
        XCTAssertEqual(report.devices[2].overruledBy?.name, "Panic")
        XCTAssertEqual(reply.checks[0].stateWords { "\($0)" }, "Applies since 100.0")
        XCTAssertEqual(reply.checks[1].stateWords { "\($0)" }, "Can\u{2019}t be used: it has no id")
        XCTAssertEqual(KeeperReport(at: 0, problem: "no device has its tags", devices: []).summary, "Nothing to check: no device has its tags")
    }

    // MARK: Saving

    private final class Shared {
        var version = 1, json = ""
        var beforeSave: (() -> Void)?
        var reply: CompanionPlugin.SaveResult?
        var saves = 0
    }

    private func store(_ shared: Shared) -> KeeperStore {
        KeeperStore(.init(read: { (shared.version, shared.json) },
                          results: { .init(version: shared.version, fix: .init(available: false, why: "Not yet."), checks: []) },
                          save: { json, base in
                              shared.saves += 1
                              shared.beforeSave?()
                              shared.beforeSave = nil
                              if let reply = shared.reply { return reply }
                              guard base == shared.version else { return .conflict(version: shared.version, json: shared.json) }
                              shared.version += 1
                              shared.json = json
                              return .saved(version: shared.version)
                          },
                          preview: { _ in throw CompanionPlugin.PluginError.notConnected }))
    }

    private func put(_ checks: [KeeperCheck], in shared: Shared) throws {
        var document = try KeeperDocument(json: "")
        document.checks = checks
        shared.json = try document.json
        shared.version += 1
    }

    func testAddingChangingAndDeleting() async throws {
        let shared = Shared(), store = store(shared)
        var check = KeeperCheck(name: "One", tags: ["light"])
        let early = await store.save(check, from: nil)
        XCTAssertNotNil(early, "nothing is saved before the stored checks were read")
        await store.load()
        XCTAssertEqual(store.actingWords, "Not yet.")
        let added = await store.save(check, from: nil)
        XCTAssertNil(added)
        let before = check
        check.name = "Two"
        let changed = await store.save(check, from: before)
        XCTAssertNil(changed)
        XCTAssertEqual(store.checks.map(\.name), ["Two"])
        XCTAssertEqual(try KeeperDocument(json: shared.json).checks, [check])
        let deleted = await store.delete(check)
        XCTAssertNil(deleted)
        XCTAssertEqual(try KeeperDocument(json: shared.json).checks, [])
        XCTAssertEqual(shared.saves, 3)
    }

    func testSomeoneElsesOtherCheckIsKept() async throws {
        let shared = Shared(), store = store(shared)
        let mine = KeeperCheck(name: "Mine", tags: ["light"]), theirs = KeeperCheck(name: "Theirs", tags: ["fan"])
        try put([mine], in: shared)
        await store.load()
        shared.beforeSave = { try? self.put([mine, theirs], in: shared) }
        var changed = mine
        changed.name = "Mine, changed"
        let problem = await store.save(changed, from: mine)
        XCTAssertNil(problem)
        XCTAssertEqual(try KeeperDocument(json: shared.json).checks, [changed, theirs])
    }

    func testTheSameCheckChangedByBothKeepsTheirs() async throws {
        let shared = Shared(), store = store(shared)
        let check = KeeperCheck(name: "Night", tags: ["light"])
        var theirs = check, mine = check
        theirs.name = "Theirs"
        mine.name = "Mine"
        try put([check], in: shared)
        await store.load()
        shared.beforeSave = { try? self.put([theirs], in: shared) }
        let problem = await store.save(mine, from: check)
        XCTAssertEqual(problem, "Someone else changed this check meanwhile. Theirs is kept.")
        XCTAssertEqual(store.checks, [theirs])
        XCTAssertEqual(try KeeperDocument(json: shared.json).checks, [theirs])
        // Deleted by someone meanwhile: not brought back.
        try put([], in: shared)
        await store.load()
        let gone = await store.save(mine, from: theirs)
        XCTAssertNotNil(gone)
        XCTAssertEqual(try KeeperDocument(json: shared.json).checks, [])
    }

    func testThePluginsOwnDecisionAndWords() async throws {
        let shared = Shared(), store = store(shared)
        await store.load()
        shared.reply = .kept(version: 9, json: #"{"checks":[]}"#, reason: "An admin changed this.")
        let kept = await store.save(KeeperCheck(name: "N", tags: ["a"]), from: nil)
        XCTAssertEqual(kept, "An admin changed this.")
        XCTAssertEqual(store.checks, [])
    }

    func testChecksThatCantBeReadAreNeverSavedOver() async throws {
        let shared = Shared(), store = store(shared)
        shared.json = "{"
        await store.load()
        XCTAssertNotNil(store.problem)
        let refused = await store.save(KeeperCheck(name: "N", tags: ["a"]), from: nil)
        XCTAssertNotNil(refused)
        XCTAssertEqual(shared.saves, 0)
    }

    func testWhatThePluginNeeds() {
        XCTAssertFalse(CompanionPlugin.version("0.21.0", atLeast: [0, 22, 0]))
        XCTAssertTrue(CompanionPlugin.version("0.22.0", atLeast: [0, 22, 0]))
        XCTAssertTrue(CompanionPlugin.checkedActions.contains("keeper_preview"), "carries who is asking")
    }

    // MARK: The demo house

    func testTheDemoHousesChecks() async throws {
        let settings = ServerSettings()
        let before = settings.clockOverride
        defer { settings.clockOverride = before; settings.isDemoSession = false }
        settings.clockOverride = 12 * 60
        let session = AppSession(settings: settings, demo: true)
        let plugin = CompanionPlugin(indigo: session.indigo)
        let states = session.indigo.devices.mapValues(\.raw)
        let store = KeeperStore()
        XCTAssertNil(store.use(indigo: session.indigo, layout: session.layout, plugin: plugin))
        await store.load()
        XCTAssertEqual(store.results.map(\.state), ["applies", "notNow", "off"])
        let outdoor = try XCTUnwrap(store.results[0].report)
        XCTAssertEqual(Set(outdoor.devices.map(\.found)), [.missed, .onPurpose, .asItShouldBe])
        // Seen as if they had to be locked now. Only the one Indigo says is a lock; a name isn't enough, as in the plugin.
        var locked = store.checks[1]
        locked.when = KeeperGroup()
        let preview = try await store.preview(locked)
        XCTAssertEqual(preview.applies, true)
        XCTAssertEqual(preview.report.devices.map(\.name), ["Front Door Lock"])
        XCTAssertEqual(preview.report.devices.map(\.neverActs), [true])
        XCTAssertEqual(preview.report.leftOut.map(\.name), ["Master Bedroom Patio Door Lock", "Two-Car Garage Door"])
        // Changes stay for this run only, and nothing in the house moved.
        let saved = await store.save(locked, from: store.checks[1])
        XCTAssertNil(saved)
        XCTAssertEqual(store.results.map(\.state), ["applies", "applies", "off"])
        XCTAssertEqual(session.indigo.devices.mapValues(\.raw), states)
        _ = AppSession(settings: settings, demo: true)
        XCTAssertEqual(DemoKeeper.checks, DemoKeeper.samples)
    }
}
