import XCTest
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// Faults a review of the first version found, and checks nothing had covered.
@MainActor
final class ReviewTests: XCTestCase {
    typealias H = TestHouse

    private func pressTwice(_ house: H, _ key: DeckEvent.Place, after seconds: Double = 0.55) async {
        await house.press(key)
        await house.settle(seconds)
        await house.press(key)
    }

    // MARK: - H1: a door behind an action group

    func testAnActionGroupThatWorksALockAsksForASecondPress() async {
        let house = withPlugin(groups: #"{"groups":{"103":[1,6]}}"#)
        await house.settle(0.1)
        // The devices chosen for the light don't hide the lock.
        let key = house.key(["what": "group", "group": H.lampsOn, "lit": [["id": H.lamp, "on": true]]])
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .confirm("run it"))
        await house.settle(0.55)
        await house.press(key)
        XCTAssertEqual(house.orders, [.run(group: H.lampsOn)])
    }

    /// "Ask before running" can't let a group the House Touch plugin knows works a lock run on one press.
    func testRunOnOnePressDoesntOverrideALock() async {
        let house = withPlugin(groups: #"{"groups":{"103":[1,6]}}"#)
        await house.settle(0.1)
        await house.press(house.key(["what": "group", "group": H.lampsOn, "askFirst": false]))
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .confirm("run it"))
    }

    /// Plain Indigo: nobody can tell what a group works, so the name decides, and the person can say otherwise.
    func testWithoutThePluginAGroupNamedForADoorAsks() async {
        let house = H(connected: false, shadesKnown: false)
        house.engine.house.forget()
        house.connect()
        XCTAssertTrue(House.soundsLikeADoor("Unlock Front Door"))
        XCTAssertTrue(House.soundsLikeADoor("Garage: Open"))
        XCTAssertFalse(House.soundsLikeADoor("Lamps On"))
        XCTAssertFalse(House.soundsLikeADoor("Block Party Lights"), "a word starting with lock, not one containing it")
        let lamps = house.key(["what": "group", "group": H.lampsOn], "lamps")
        await house.press(lamps)
        XCTAssertEqual(house.orders, [.run(group: H.lampsOn)], "a name that opens nothing runs at once")
        let asked = house.key(["what": "group", "group": H.lampsOff, "askFirst": true], "asked")
        await house.press(asked)
        XCTAssertEqual(house.orders, [.run(group: H.lampsOn)])
        XCTAssertEqual(house.face("asked").banner, .confirm("run it"), "Ask for a second press")
        await house.settle(0.55)
        await house.press(asked)
        XCTAssertEqual(house.orders, [.run(group: H.lampsOn), .run(group: H.lampsOff)])
    }

    func testAChosenDoorCountsToo() async {
        let house = H()
        let key = house.key(["what": "group", "group": H.lampsOn, "lit": [["id": H.door, "on": true]]])
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        // It never waits for a connection, and isn't run from a multi-action.
        house.lose()
        await house.settle(0.1)
        await house.press(house.key(["what": "group", "group": H.lampsOn, "lit": [["id": H.door, "on": true]]], "away"))
        XCTAssertTrue(house.engine.waiting.isEmpty)
        house.connect()
        var place = H.place("m", ["what": "group", "group": H.lampsOn, "lit": [["id": H.door, "on": true]]])
        place.inMultiAction = true
        await pressTwice(house, place)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.deck.events("showAlert", "m").count, 2)
    }

    /// The plugin is there but didn't say what its groups work: a lock could be among it.
    func testUntilTheGroupsDevicesAreReadEveryGroupAsks() async {
        let house = withPlugin(groups: nil)
        await house.settle(0.1)
        let key = house.key(["what": "group", "group": H.lampsOn])
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        house.answer(#"{"aliases":{},"kinds":{}}"#, #"{"groups":{"103":[1]}}"#)
        house.engine.house.retrySeconds = 0
        house.engine.refresh()
        await house.settle(1.1)
        await house.press(key)
        XCTAssertEqual(house.orders, [.run(group: H.lampsOn)], "and it is asked for again soon")
    }

    // MARK: - H2: a relay the family said is a lock

    func testUntilTheHousesNamesAreReadAnOrdinaryRelayAsks() async {
        let house = withPlugin(names: nil)
        await house.settle(0.1)
        let key = house.key(["devices": [H.plug]])
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .confirm("turn on"))
        house.answer(#"{"aliases":{},"kinds":{"4":"lock"}}"#, #"{"groups":{}}"#)
        house.engine.house.retrySeconds = 0
        house.engine.refresh()
        await house.settle(0.2)
        await house.press(house.key(["devices": [H.plug]], "again"))
        XCTAssertEqual(house.orders, [.set(device: H.plug, active: true)], "read now, and it is no lock")
        await house.press(house.key(["devices": [H.plainFan]], "lock"))
        XCTAssertEqual(house.orders.count, 1, "this one is")
    }

    /// While they are being read a press waits for them.
    func testNothingIsWorkedBeforeThePlansAreRead() async {
        let house = H(connected: false)
        house.engine.house.forget()
        house.indigo.setForTests(.connected(.local))
        XCTAssertFalse(house.engine.house.knowsDevices)
        await house.press(house.key(["devices": [H.lamp]]))
        XCTAssertEqual(house.orders, [])
    }

    // MARK: - M1: every way to a shade variable

    func testAnActionGroupThatWorksARoomsShadesKeepsTheGuard() async {
        let house = withPlugin(groups: #"{"groups":{"102":[11,12],"101":[11,12],"103":[13]}}"#, shades: #"{"variables":{"officeDesiredShadeState":{"open":[11,12],"closed":[11,12]}},"rooms":{}}"#)
        await house.settle(0.1)
        let closed = house.key(["what": "group", "group": H.closed], "closed"), open = house.key(["what": "group", "group": H.open], "open")
        let variable = house.key(["what": "variable", "variable": H.office, "value": "open"], "variable"), direct = house.key(["what": "group", "group": H.lampsOn], "direct")
        await house.press(closed)
        await house.press(open)
        await house.press(variable)
        XCTAssertEqual(house.orders, [.run(group: H.closed)])
        XCTAssertEqual(house.face("open").hint, "Wait")
        XCTAssertEqual(house.face("variable").hint, "Wait")
        await house.press(direct)
        XCTAssertEqual(house.orders.last, .run(group: H.lampsOn), "a group whose shades no variable moves")
    }

    /// With the House Touch plugin there but not yet answered, the name counts: a press straight after a start waits.
    func testAShadeVariableIsKnownByItsNameUntilThePluginAnswers() async {
        let house = withPlugin(shades: #"{"variables":{},"rooms":{}}"#)
        house.engine.house.companion.answerForTests = { _ in throw URLError(.timedOut) }
        house.engine.house.shadeTriggers = [:]
        await house.press(house.key(["what": "variable", "variable": H.office, "value": "open"], "open"))
        await house.press(house.key(["what": "variable", "variable": H.office, "value": "closed"], "closed"))
        XCTAssertEqual(house.orders, [.variable(H.office, "open")])
    }

    /// Plain Indigo, no House Touch plugin: a name means nothing, so a variable is only a variable.
    func testWithoutThePluginANameIsOnlyAName() async {
        let house = H(shadesKnown: false)
        await house.press(house.key(["what": "variable", "variable": H.office, "value": "open"], "open"))
        await house.press(house.key(["what": "variable", "variable": H.office, "value": "closed"], "closed"))
        XCTAssertEqual(house.orders, [.variable(H.office, "open"), .variable(H.office, "closed")])
    }

    // MARK: - M2: the second press

    func testTwoTapsInARowDontUnlock() async {
        let house = H()
        let key = house.key(["devices": [H.lock]])
        await house.press(key)
        await house.press(key)
        await house.settle(0.2)
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .confirm("unlock"), "still asking")
        await house.settle(0.4)
        await house.press(key)
        XCTAssertEqual(house.orders, [.set(device: H.lock, active: false)])
    }

    func testTheSecondPressExpires() async {
        let house = H()
        house.engine.confirmSeconds = 0.6
        let key = house.key(["devices": [H.lock]])
        await pressTwice(house, key, after: 0.7)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .confirm("unlock"), "a new question")
    }

    // MARK: - M3: a level and then a toggle

    func testAToggleRightAfterALevelGoesTheRightWay() async {
        let house = H()
        house.change(H.lamp, ["onState": .bool(false), "brightness": .number(0)])
        let level = house.key(["devices": [H.lamp], "press": "level", "level": 70], "level"), toggle = house.key(["devices": [H.lamp]], "toggle")
        let both = house.key(["devices": [H.lamp, H.meter]], "both")
        await house.press(level)
        await house.press(toggle)
        XCTAssertEqual(house.orders, [.level(device: H.lamp, 70), .set(device: H.lamp, active: false)], "it is on by now")
        // Off takes the level with it.
        XCTAssertNil(house.engine.expectedLevel(H.lamp))
        await house.press(both)
        XCTAssertEqual(house.orders.suffix(2), [.set(device: H.lamp, active: true), .set(device: H.meter, active: true)])
        await house.press(toggle)
        XCTAssertEqual(house.orders.last, .set(device: H.lamp, active: false), "also after another key with the same lamp")
    }

    func testBrighterAfterOffStartsFromOff() async {
        let house = H()
        let off = house.key(["devices": [H.lamp], "press": "off"], "off"), brighter = house.key(["devices": [H.lamp], "press": "brighter", "step": 10], "brighter")
        await house.press(off)
        await house.press(brighter)
        XCTAssertEqual(house.orders.last, .level(device: H.lamp, 10))
    }

    // MARK: - M4: Indigo turns one of two down

    private func sending(_ house: H) -> () -> [String] {
        var ids: [String] = []
        house.engine.ordersTaken = nil
        house.indigo.commandForTests = { [weak house] _, _ in ids.append(house?.indigo.lastCommandID ?? ""); return true }
        return { ids }
    }

    func testARefusalGoesToItsOwnKey() async {
        let house = H()
        let ids = sending(house)
        await house.press(house.key(["devices": [H.lamp]], "lamp"))
        await house.press(house.key(["devices": [H.plug]], "plug"))
        XCTAssertEqual(Set(ids()).count, 2)
        // As Indigo writes it: the id that came with the command.
        house.indigo.receiveForTests(.object(["error": .string("device not found"), "id": .string(ids().first ?? "")]))
        house.engine.refresh()
        XCTAssertEqual(house.face("lamp").banner, .notSent)
        XCTAssertNil(house.face("plug").banner)
        XCTAssertEqual(house.deck.events("showAlert").compactMap { $0["context"] as? String }, ["lamp"])
        // The same words for the other one are another refusal.
        house.indigo.receiveForTests(.object(["error": .string("device not found"), "id": .string(ids().last ?? "")]))
        house.engine.refresh()
        XCTAssertEqual(house.face("plug").banner, .notSent)
    }

    func testARefusalWithoutAnIDLeavesAllOfThemUnsure() async {
        let house = H()
        _ = sending(house)
        await house.press(house.key(["devices": [H.lamp]], "lamp"))
        await house.press(house.key(["devices": [H.plug]], "plug"))
        house.key(["devices": [H.fan]], "fan")
        house.indigo.receiveForTests(.object(["error": .string("invalid JSON")]))
        house.engine.refresh()
        XCTAssertEqual(house.face("lamp").banner, .unsure)
        XCTAssertEqual(house.face("plug").banner, .unsure)
        XCTAssertNil(house.face("fan").banner)
    }

    // MARK: - M5: the API key only sealed

    func testAKeyInPlainTextIsTurnedDown() {
        let house = H()
        house.key([:])
        house.engine.take(.panelOpened(action: DeckAction.uuid, context: "k"))
        house.engine.take(.panelSaid(action: DeckAction.uuid, context: "k", payload: .object(["do": .string("connect"), "home": .string("indigo.example"), "key": .string("typed-in-the-open")])))
        XCTAssertEqual(house.engine.settings.apiKey, "made-up-key")
        XCTAssertTrue((house.deck.panel("refused")?["words"] as? String ?? "").contains("encrypted"))
    }

    // MARK: - Low

    func testAPressOfADialIsntLostInATurn() async {
        let house = H()
        let dial = house.key(["devices": [H.lamp]], dial: true)
        // Indigo takes a moment to answer, and the hand goes on turning a little after the press.
        house.engine.alive = { _ in try? await Task.sleep(for: .milliseconds(300)); return true }
        house.engine.take(.dialTurned(dial, ticks: 1))
        house.engine.take(.dialDown(dial))
        house.engine.take(.dialTurned(dial, ticks: 1))
        await house.settle(0.7)
        XCTAssertTrue(house.orders.contains(.set(device: H.lamp, active: false)), "\(house.orders)")
    }

    func testADisabledDeviceSaysSoAndIsLeftAlone() async {
        let house = H()
        house.change(H.lamp, ["enabled": .bool(false)])
        await house.press(house.key(["devices": [H.lamp]]))
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().state, "Disabled")
        XCTAssertEqual(house.face().lit, false)
        XCTAssertEqual(house.deck.events("showAlert").count, 1)
    }

    /// "mixed" first, and the value a second later: unless somebody else changed the variable in between.
    func testTheValueAfterMixed() async {
        func press() async -> (H, DeckEvent.Place) {
            let house = H()
            let key = house.key(["what": "variable", "variable": H.office, "value": "closed"])
            await house.press(key)
            XCTAssertEqual(house.orders, [.variable(H.office, "mixed")])
            return (house, key)
        }
        let (usual, _) = await press()
        usual.variable(H.office, "mixed")
        await usual.settle(1.2)
        XCTAssertEqual(usual.orders.last, .variable(H.office, "closed"))

        let (changed, _) = await press()
        changed.variable(H.office, "open")
        await changed.settle(1.2)
        XCTAssertEqual(changed.orders.count, 1, "a wall switch was pressed meanwhile: that one stands")

        // Away for longer than a press may wait: not sent any more, and the key says so.
        let (away, _) = await press()
        away.variable(H.office, "mixed")
        away.lose()
        await away.settle(3.3)
        away.connect()
        await away.settle(0.5)
        XCTAssertEqual(away.orders.count, 1)
        XCTAssertEqual(away.face().banner, .notSent)
        XCTAssertEqual(away.face().state, "mixed")

        // Back in time: still sent.
        let (back, _) = await press()
        back.variable(H.office, "mixed")
        back.lose()
        await back.settle(1.5)
        back.connect()
        await back.settle(0.6)
        XCTAssertEqual(back.orders.last, .variable(H.office, "closed"))
    }

    func testALockedKeychainLosesNothing() {
        var stored: String? = "saved-key", locked = true, saves: [String] = []
        let place = APIKeyPlace(read: { locked ? nil : stored }, save: { saves.append($0); stored = $0; return errSecSuccess }, isReadable: { !locked })
        do {
            let before = ServerSettings(keyPlace: APIKeyPlace(read: { stored }, save: { _ in errSecSuccess }, isReadable: { true }))
            before.commitConnection(host: "indigo.example", reflector: "", apiKey: "saved-key")
        }
        let settings = ServerSettings(keyPlace: place)
        let engine = Engine(line: Deck(), arguments: nil, settings: settings)
        engine.take(.appeared(H.place("k", ["devices": [1]])))
        XCTAssertEqual(engine.face("k")?.state, "Keychain locked")
        XCTAssertEqual(Panel.words(engine.house.indigo).words.contains("keychain"), true)
        XCTAssertEqual(saves, [])
        locked = false
        engine.refresh()
        XCTAssertEqual(settings.apiKey, "saved-key")
        XCTAssertNotNil(settings.keyGrant, "bound to its address as before")
    }

    // MARK: - Nothing had covered these

    func testAKeyGoesOfflineAfterAWhile() async {
        let house = H()
        house.engine.offlineAfter = 0.3
        house.key(["devices": [H.lamp]])
        house.key(["what": "group", "group": H.closed, "lit": [["id": H.eastShade, "level": 0]]], "group")
        XCTAssertEqual(house.face("group").lit, true)
        house.lose()
        XCTAssertEqual(house.face().link, .reconnecting)
        await house.settle(0.5)
        XCTAssertEqual(house.face().link, .offline)
        XCTAssertEqual(house.face().state, "Offline")
        XCTAssertEqual(house.face("group").lit, false)
        XCTAssertEqual(house.face("group").hint, "Offline")
    }

    /// Connected again, but what is known is still from before.
    func testListsFromBeforeAreNotGoneBy() async {
        let house = H()
        let key = house.key(["devices": [H.lamp]])
        house.lose()
        house.indigo.setForTests(.connected(.local))
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().link, .reconnecting)
        house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders.count, 1)
    }

    func testAStuckProgramIsNoticed() async {
        let stuck = expectation(description: "stuck")
        let fine = Watchdog(every: 0.05, patience: 0.4) { XCTFail("this one isn't stuck") }
        for _ in 0..<12 { try? await Task.sleep(for: .milliseconds(50)) }
        fine.stop()
        let watchdog = Watchdog(every: 0.05, patience: 0.3) { stuck.fulfill() }
        Thread.sleep(forTimeInterval: 0.8)
        await fulfillment(of: [stuck], timeout: 1)
        watchdog.stop()
    }

    // MARK: - The second review

    /// The house as it is just after the start: connected, with what was kept from last time, and only these lists read.
    private func starting(groups: [String: [Int]], devices: [Int] = [], variables: Bool = true) -> H {
        UserDefaults.standard.set(Data(#"{"aliases":{},"kinds":{}}"#.utf8), forKey: "houseNames")
        UserDefaults.standard.set(groups, forKey: "houseGroupDevices")
        let house = H(connected: false)
        house.indigo.loadForTests(devices: devices.compactMap { house.devices[$0] }, tags: [])
        house.indigo.setForTests(.connected(.local))
        if variables { list(house, "Variable", Array(house.variables.values)) }
        list(house, "ActionGroup", [H.lampsOn, H.lampsOff].map { .object(["id": .number(Double($0)), "name": .string("Group \($0)")]) })
        house.engine.refresh()
        return house
    }

    private func list(_ house: H, _ kind: String, _ all: [JSONValue]) {
        house.indigo.receiveForTests(.object(["message": .string("refresh"), "objectType": .string("indigo." + kind), "list": .array(all)]))
        house.engine.refresh()
    }

    override func tearDown() async throws {
        for name in ["houseNames", "houseGroupDevices"] { UserDefaults.standard.removeObject(forKey: name) }
    }

    func testAGroupWaitsForTheFirstListOfDevices() async {
        let house = starting(groups: ["103": [H.lamp, H.lock], "104": [H.lamp]], devices: [H.lamp])
        let locks = house.key(["what": "group", "group": H.lampsOn], "locks"), lamps = house.key(["what": "group", "group": H.lampsOff], "lamps")
        await house.press(locks)
        XCTAssertEqual(house.orders, [], "Indigo hasn't said yet what device 6 is")
        list(house, "Device", Array(house.devices.values))
        await house.settle(0.1)
        XCTAssertEqual(house.orders, [], "it was a lock after all")
        await house.press(locks)
        XCTAssertEqual(house.face("locks").banner, .confirm("run it"))
        await house.press(lamps)
        XCTAssertEqual(house.orders, [.run(group: H.lampsOff)])
        // After waking nothing waits for the devices: what they are is known.
        house.lose()
        house.indigo.setForTests(.connected(.local))
        await house.settle(1.1)
        list(house, "ActionGroup", [.object(["id": .number(104), "name": .string("Lamps Off")])])
        XCTAssertFalse(house.indigo.isFresh(.device))
        await house.press(lamps)
        XCTAssertEqual(house.orders.count, 2)
    }

    func testAGroupWithADeviceNobodyKnowsAsks() async {
        let house = starting(groups: ["103": [H.lamp, 999]])
        list(house, "Device", Array(house.devices.values))
        await house.press(house.key(["what": "group", "group": H.lampsOn]))
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .confirm("run it"))
    }

    /// The plans are in a variable, and say that a light is worked through its wall switch.
    func testADeviceWaitsUntilThePlansAreRead() async {
        let house = starting(groups: [:], variables: false)
        list(house, "Device", Array(house.devices.values))
        await house.press(house.key(["devices": [H.lamp]]))
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.engine.waiting.count, 1)
        list(house, "Variable", Array(house.variables.values))
        await house.settle(0.1)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: false)])
    }

    func testPressesKeepTheirOrder() async {
        let house = H()
        house.engine.alive = { _ in try? await Task.sleep(for: .milliseconds(150)); return true }
        await house.press(house.key(["devices": [H.plug]], "outlet"))
        await house.press(house.key(["what": "group", "group": H.lampsOn], "group"))
        await house.press(house.key(["devices": [H.lamp], "press": "off"], "off"))
        await house.settle(0.8)
        XCTAssertEqual(house.orders, [.set(device: H.plug, active: true), .run(group: H.lampsOn), .set(device: H.lamp, active: false)])
    }

    func testAnEarlierPressThatComesToNothingDoesntStopLaterOnes() async {
        let house = H(connected: false)
        house.indigo.setForTests(.connected(.local))
        for kind in ["Device", "Variable"] { list(house, kind, Array((kind == "Device" ? house.devices : house.variables).values)) }
        // No list of action groups: this one waits and expires.
        await house.press(house.key(["what": "group", "group": H.lampsOn], "group"))
        await house.settle(1.5)
        await house.press(house.key(["devices": [H.lamp]], "lamp"))
        XCTAssertEqual(house.orders, [])
        await house.settle(1.7)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: false)])
        XCTAssertEqual(house.deck.events("showAlert").compactMap { $0["context"] as? String }, ["group"])
        // One that is turned down.
        list(house, "ActionGroup", [])
        house.engine.alive = { _ in try? await Task.sleep(for: .milliseconds(100)); return true }
        await house.press(house.key(["what": "group", "group": 999], "gone"))
        await house.press(house.key(["devices": [H.plug]], "plug"))
        await house.settle(0.5)
        XCTAssertEqual(house.orders.last, .set(device: H.plug, active: true))
    }

    func testAShadeThatTurnsRoundIsntOpeningAnyMore() async {
        let house = H()
        await house.press(house.key(["devices": [H.eastShade]]))
        house.engine.refresh()
        XCTAssertEqual(house.face().state, "Opening\u{2026}", "Indigo still shows it down, because it hasn't heard from it")
        house.shades(100, 0, 0)
        house.engine.refresh()
        XCTAssertEqual(house.face().state, "Opening\u{2026}", "on its way there")
        house.shades(0, 0, 0)
        house.engine.refresh()
        XCTAssertEqual(house.face().state, "Down", "somebody closed it")
        XCTAssertEqual(house.face().hint, "Press: Up")
        // From half way, Indigo never showed it up before it went down.
        house.shades(50, 0, 0)
        await house.settle(1)
        await house.press(house.key(["devices": [H.eastShade], "press": "on"], "up"))
        house.shades(0, 0, 0)
        house.engine.refresh()
        XCTAssertEqual(house.face("up").state, "Down")
    }

    /// The wait for the house's triggers stays, whatever the shades do.
    func testAShadeThatTurnsRoundKeepsTheGuard() async {
        let house = H()
        house.engine.house.shadeTriggers = ["officeDesiredShadeState": ["open": [H.eastShade], "closed": [H.eastShade]]]
        let key = house.key(["devices": [H.eastShade]])
        await house.press(key)
        house.shades(100, 0, 0)
        house.engine.refresh()
        house.shades(0, 0, 0)
        house.engine.refresh()
        XCTAssertEqual(house.face().state, "Down")
        XCTAssertEqual(house.face().hint, "Wait")
        await house.settle(1)
        await house.press(key)
        XCTAssertEqual(house.orders.count, 1)
    }

    /// Paused for 75 seconds, by a debugger for example: at the first check its question is old, and it answers at once.
    func testAProgramThatWasOnlyPausedIsLeftAlone() async {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var ahead: UInt64 = 0, read = 0
            func now() -> UInt64 { lock.withLock { read += 1; return DispatchTime.now().uptimeNanoseconds + ahead } }
            func jump() -> Int { lock.withLock { ahead += 75_000_000_000; return read } }
            var reads: Int { lock.withLock { read } }
        }
        let clock = Clock()
        let watchdog = Watchdog(every: 0.2, patience: 60, now: { clock.now() }) { XCTFail("it was only paused") }
        Thread.sleep(forTimeInterval: 0.3)
        let before = clock.jump()
        while clock.reads == before { Thread.sleep(forTimeInterval: 0.001) }
        await withCheckedContinuation { go in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { go.resume() } }
        watchdog.stop()
    }

    func testAGroupChangedInIndigoIsAskedAboutAgain() async {
        let house = withPlugin(groups: #"{"groups":{"103":[1]}}"#)
        await house.settle(0.1)
        house.answer(#"{"aliases":{},"kinds":{}}"#, #"{"groups":{"103":[1,6]}}"#)
        house.indigo.receiveForTests(.object(["message": .string("add"), "objectType": .string("indigo.ActionGroup"),
                                              "objectDict": .object(["id": .number(103), "name": .string("Lamps On")])]))
        house.engine.refresh()
        await house.settle(0.1)
        await house.press(house.key(["what": "group", "group": H.lampsOn]))
        XCTAssertEqual(house.orders, [], "it works the lock now")
    }

    /// The plugin takes the question and never answers, at the very first connection.
    func testAPluginThatHangsDoesntStopTheKeys() async {
        let house = withPlugin()
        house.engine.house.forget()
        house.engine.house.answerSeconds = 0.3
        house.engine.house.companion.answerForTests = { _ in try await Task.sleep(for: .seconds(20)); throw URLError(.timedOut) }
        house.connect()
        XCTAssertFalse(house.engine.house.knowsDevices, "a moment is waited for the names")
        await house.settle(0.5)
        let lock = house.key(["devices": [H.plug]], "relay"), shade = house.key(["devices": [H.fan]], "fan")
        await house.press(shade)
        XCTAssertEqual(house.orders.count, 1, "a fan is a fan")
        await house.press(lock)
        XCTAssertEqual(house.orders.count, 1)
        XCTAssertEqual(house.face("relay").banner, .confirm("turn on"))
        await house.press(house.key(["what": "group", "group": H.lampsOn], "group"))
        XCTAssertEqual(house.face("group").banner, .confirm("run it"))
    }

    func testAnUnknownPressDoesNothingAndSaysSo() async {
        let house = H()
        for (name, press) in [("word", "explode" as Any), ("number", 7 as Any)] {
            await house.press(house.key(["devices": [H.lamp], "press": press], name))
            XCTAssertEqual(house.orders, [])
            XCTAssertEqual(house.face(name).state, "Set it again")
            XCTAssertEqual(house.deck.events("showAlert", name).count, 1)
        }
        await house.press(house.key(["devices": [H.lamp], "press": ""], "none"))
        XCTAssertEqual(house.orders.count, 1, "without one it is Toggle, as in the panel")
    }
}
