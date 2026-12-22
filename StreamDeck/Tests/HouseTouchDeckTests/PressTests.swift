import XCTest
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// What each press sends, and what each key says it will do.
@MainActor
final class PressTests: XCTestCase {
    typealias H = TestHouse

    // MARK: - Lights

    func testALightSwitchesAndCanBeSwitchedBackAtOnce() async {
        let house = H()
        let key = house.key(["devices": [H.lamp]])
        XCTAssertEqual(house.face().state, "60%")
        await house.press(key)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: false)])
        // Pressed by mistake: Indigo hasn't reported the first one yet, and the second still undoes it.
        await house.press(key)
        XCTAssertEqual(house.orders.last, .set(device: H.lamp, active: true))
    }

    func testOnlyWhatWasChosenIsSent() async {
        for (press, order) in [("on", Order.set(device: H.lamp, active: true)), ("off", .set(device: H.lamp, active: false)),
                               ("level", .level(device: H.lamp, 35)), ("brighter", .level(device: H.lamp, 70)), ("dimmer", .level(device: H.lamp, 50))] {
            let house = H()
            await house.press(house.key(["devices": [H.lamp], "press": press, "level": 35, "step": 10]))
            XCTAssertEqual(house.orders, [order], press)
        }
    }

    func testBrighterStopsAtFullAndCountsFromWhatWasJustSent() async {
        let house = H()
        let key = house.key(["devices": [H.lamp], "press": "brighter", "step": 25])
        for _ in 0..<3 { await house.press(key) }
        XCTAssertEqual(house.orders, [.level(device: H.lamp, 85), .level(device: H.lamp, 100), .level(device: H.lamp, 100)])
    }

    func testHoldingBrighterGoesOnUntilLetGo() async {
        let house = H()
        let key = house.key(["devices": [H.lamp], "press": "brighter", "step": 5])
        house.engine.take(.keyDown(key))
        await house.settle(0.95)
        house.engine.take(.keyUp(context: "k"))
        let sent = house.orders.count
        XCTAssertGreaterThanOrEqual(sent, 2)
        await house.settle(0.5)
        XCTAssertEqual(house.orders.count, sent)
    }

    func testASwitchHasNoLevel() async {
        let house = H()
        await house.press(house.key(["devices": [H.plug], "press": "level", "level": 40]))
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.deck.events("showAlert").count, 1)
    }

    func testALightBehindAWallSwitchIsWorkedThroughTheSwitch() async {
        let house = H()
        let plan = #"{"version":1,"areas":[{"id":"00000000-0000-4000-8000-000000000001","name":"Hall","placements":[{"id":"00000000-0000-4000-8000-000000000002","kind":"device","objectId":31,"x":0.5,"y":0.5,"controlledBy":30}]}]}"#
        house.variables[301] = .object(["id": .number(301), "name": .string("floorplan_layout"), "value": .string(plan)])
        house.connect()
        let key = house.key(["devices": [H.ceiling]])
        XCTAssertEqual(house.face().state, "On")
        XCTAssertEqual(house.engine.house.facts(H.ceiling)?.actingID, H.wallSwitch)
        await house.press(key)
        XCTAssertEqual(house.orders, [.set(device: H.ceiling, active: false)])
        // The switch gone from Indigo: the light itself is not worked instead.
        house.devices[H.wallSwitch] = nil
        house.load()
        house.orders = []
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().state, "Not in Indigo")
    }

    // MARK: - Doors and locks

    func testALockNeedsASecondPress() async {
        let house = H()
        let key = house.key(["devices": [H.lock]])
        XCTAssertEqual(house.face().state, "Locked")
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .confirm("unlock"))
        await house.settle(0.55)
        await house.press(key)
        XCTAssertEqual(house.orders, [.set(device: H.lock, active: false)])
        XCTAssertNil(house.face().banner)
    }

    func testTheSecondPressMustBeOnTheSameKey() async {
        let house = H()
        let lock = house.key(["devices": [H.lock]], "a"), other = house.key(["devices": [H.lock]], "b")
        await house.press(lock)
        await house.press(other)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face("b").banner, .confirm("unlock"))
        XCTAssertNil(house.face("a").banner)
    }

    func testADoorNeverWaitsForAConnection() async {
        let house = H()
        let key = house.key(["devices": [H.door]])
        house.lose()
        await house.press(key)
        XCTAssertEqual(house.deck.events("showAlert").count, 1)
        house.connect()
        await house.settle(0.2)
        XCTAssertEqual(house.orders, [])
        XCTAssertNil({ if case .confirm = house.face().banner { return "asks" } else { return nil } }() as String?)
    }

    func testADoorIsNeverWorkedFromAMultiActionOrAShadeKeyOrADial() async {
        let house = H()
        var place = H.place("m", ["devices": [H.lock]])
        place.inMultiAction = true
        await house.press(place)
        await house.press(place)
        await house.press(house.key(["devices": [H.door]], "s"))
        house.engine.take(.dialTurned(house.key(["devices": [H.lock]], "d", dial: true), ticks: 3))
        await house.settle()
        XCTAssertEqual(house.orders, [])
    }

    // MARK: - Fans

    func testAFanStepsThroughItsSpeeds() async {
        let house = H()
        let key = house.key(["devices": [H.fan], "press": "nextSpeed"])
        XCTAssertEqual(house.face().state, "Low")
        XCTAssertEqual(house.face().hint, "Press: Medium")
        for _ in 0..<4 { await house.press(key) }
        XCTAssertEqual(house.orders, [67, 100, 0, 33].map { .level(device: H.fan, $0) })
    }

    func testAFanKeyForOneSpeed() async {
        let house = H()
        await house.press(house.key(["devices": [H.fan], "press": "speed", "speed": 3]))
        XCTAssertEqual(house.orders, [.level(device: H.fan, 100)])
        XCTAssertEqual(house.face().hint, "Press: High")
    }

    func testAFanOnAPlainSwitchIsOnlyOnOrOff() async {
        let house = H()
        let key = house.key(["devices": [H.plainFan]])
        XCTAssertEqual(house.face().symbol, .fan(speed: 0, of: 1))
        await house.press(key)
        XCTAssertEqual(house.orders, [.set(device: H.plainFan, active: true)])
        await house.press(house.key(["devices": [H.plainFan], "press": "speed", "speed": 2], "x"))
        XCTAssertEqual(house.orders.count, 1)
    }

    func testEverySpeedKeepsItsOwnLevel() {
        for count in 1...8 {
            let speeds = FanSpeeds(count: count)
            for speed in 0...count { XCTAssertEqual(speeds.speed(level: speeds.level(speed)), speed) }
        }
        XCTAssertEqual(FanSpeeds(count: 3).speed(level: 1), 1, "running, however slowly, isn't off")
    }

    // MARK: - Sensors

    func testASensorIsNeverCommanded() async {
        let house = H()
        let key = house.key(["devices": [H.motion], "press": "on"])
        XCTAssertEqual(house.face().state, "No motion")
        await house.press(key)
        XCTAssertEqual(house.face().symbol, .reading("15%", unit: ""))
        XCTAssertEqual(house.face().state, "Battery low")
        await house.press(key)
        XCTAssertEqual(house.face().state, "No motion")
        await house.press(house.key(["devices": [H.motion, H.lamp]], "x"))
        await house.press(house.key(["devices": [H.motion]], "y"))
        XCTAssertEqual(house.orders, [])
    }

    func testReadingsWithTheirUnits() {
        let house = H()
        house.key(["devices": [H.outside]])
        XCTAssertEqual(house.face().symbol, .reading("72.5", unit: ""))
        XCTAssertEqual(house.face().state, "\u{00B0}F")
        house.key(["devices": [H.meter], "press": "read"], "m")
        XCTAssertEqual(house.face("m").symbol, .reading("412", unit: ""))
    }

    // MARK: - Shades

    func testTheOfficeAt100And100And50IsUp() async {
        let house = H()
        let key = house.key(["devices": [H.eastShade, H.westShade, H.northShade]])
        house.shades(50, 100, 100)
        XCTAssertEqual(house.face().state, "Up")
        XCTAssertEqual(house.face().hint, "Press: Down")
        let face = house.face()
        house.shades(51, 100, 100)
        XCTAssertEqual(house.face(), face, "51 for 50 changes nothing")
        await house.press(key)
        XCTAssertEqual(house.orders, [H.eastShade, H.westShade, H.northShade].map { .set(device: $0, active: false) })
        XCTAssertEqual(house.face().state, "Closing\u{2026}")
    }

    func testShadeStates() {
        let house = H()
        func state(_ heights: Int...) -> PressRules.Shown.State {
            house.shades(heights[0], heights[1], heights[2])
            return PressRules(house: house.engine.house).shown([H.eastShade, H.westShade, H.northShade].compactMap(house.engine.house.facts)).state
        }
        XCTAssertEqual(state(100, 100, 50), .on)
        XCTAssertEqual(state(100, 100, 51), .on)
        XCTAssertEqual(state(0, 0, 0), .off)
        XCTAssertEqual(state(2, 0, 5), .off, "a closed shade can report a little")
        XCTAssertEqual(state(100, 0, 50), .mixed)
    }

    func testMixedShadesSayTheyGoUpAndDo() async {
        let house = H()
        house.shades(0, 100, 50)
        let key = house.key(["devices": [H.eastShade, H.westShade, H.northShade]])
        XCTAssertEqual(house.face().state, "Mixed")
        XCTAssertEqual(house.face().hint, "Press: Up")
        await house.press(key)
        XCTAssertEqual(house.orders.first, .set(device: H.eastShade, active: true))
    }

    func testTheOppositePressActsAtOnceWhileShadesMove() async {
        let house = H()
        let up = house.key(["devices": [H.eastShade], "press": "on"], "up")
        let down = house.key(["devices": [H.eastShade], "press": "off"], "down", device: "another deck")
        let either = house.key(["devices": [H.eastShade]], "either")
        await house.press(up)
        XCTAssertEqual(house.orders, [.set(device: H.eastShade, active: true)])
        XCTAssertEqual(house.face("down").state, "Opening\u{2026}", "the key on the other deck says so too")
        XCTAssertEqual(house.face("either").hint, "Press: Down")
        await house.press(down)
        XCTAssertEqual(house.orders.last, .set(device: H.eastShade, active: false))
        XCTAssertEqual(house.face("up").state, "Closing\u{2026}")
        await house.press(either)
        XCTAssertEqual(house.orders.last, .set(device: H.eastShade, active: true), "the opposite of where they are going")
        XCTAssertEqual(house.orders.count, 3)
        XCTAssertEqual(house.deck.events("showAlert").count, 0)
    }

    func testABounceIsOnlyTheSameKeyWithinASecond() async {
        let house = H()
        let key = house.key(["devices": [H.eastShade]])
        await house.press(key)
        await house.press(key)
        XCTAssertEqual(house.orders, [.set(device: H.eastShade, active: true)])
        await house.settle(1)
        await house.press(key)
        XCTAssertEqual(house.orders.last, .set(device: H.eastShade, active: false))
    }

    /// Two opposite values of a shade variable close together can set the house's triggers off against each other.
    func testOnlyAKeyThatGoesThroughAVariableWaitsForTheShades() async {
        let house = H()
        house.engine.house.shadeTriggers = ["officeDesiredShadeState": ["open": [H.eastShade], "closed": [H.eastShade]]]
        let up = house.key(["devices": [H.eastShade], "press": "on"], "up"), down = house.key(["devices": [H.eastShade], "press": "off"], "down")
        let variable = house.key(["what": "variable", "variable": H.office, "value": "closed"], "variable")
        let group = house.key(["what": "group", "group": H.closed], "group")
        await house.press(up)
        XCTAssertEqual(house.orders, [.variable(H.office, "open")])
        XCTAssertEqual(house.face("down").hint, "Wait")
        XCTAssertEqual(house.face("variable").hint, "Wait")
        await house.press(down)
        await house.press(variable)
        XCTAssertEqual(house.orders.count, 1)
        XCTAssertEqual(house.deck.events("showAlert").count, 2)
        await house.press(group)
        XCTAssertEqual(house.orders.last, .run(group: H.closed))
    }

    func testAWholeRoomGoesThroughItsVariable() async {
        let house = H()
        let triggers = ["officeDesiredShadeState": ["open": [H.eastShade, H.westShade], "closed": [H.eastShade, H.westShade]],
                        "allDesiredShadeState": ["open": [H.eastShade, H.westShade, H.northShade], "closed": [H.eastShade, H.westShade, H.northShade]]]
        house.engine.house.shadeTriggers = triggers
        house.engine.house.wholeHouseVariables = ["allDesiredShadeState"]
        // Closed already says the variable: opening is an ordinary change; the third shade is in no room.
        await house.press(house.key(["devices": [H.eastShade, H.westShade, H.northShade]]))
        XCTAssertEqual(house.orders, [.variable(H.office, "open"), .set(device: H.northShade, active: true)])
    }

    func testAVariableThatAlreadySaysItGoesThroughMixed() async {
        let house = H()
        house.engine.house.shadeTriggers = ["officeDesiredShadeState": ["open": [H.eastShade], "closed": [H.eastShade]]]
        await house.press(house.key(["devices": [H.eastShade], "press": "off"]))
        XCTAssertEqual(house.orders, [.variable(H.office, "mixed")], "and the value a second later (ReviewTests)")
        let other = H()
        other.engine.house.shadeTriggers = ["officeDesiredShadeState": ["open": [H.eastShade], "closed": [H.eastShade], "mixed": [H.eastShade]]]
        await other.press(other.key(["devices": [H.eastShade], "press": "off"]))
        XCTAssertEqual(other.orders, [.variable(H.office, "closed")], "not where Indigo acts on mixed")
    }

    func testPartOfARoomIsMovedOneByOne() {
        let route = ShadeRules.route([11], up: true, triggers: ["a": ["open": [11, 12]]], skipping: [])
        XCTAssertEqual(route.variables, [])
        XCTAssertEqual(route.direct, [11])
    }

    func testAShadeVariableAsAKey() async {
        let house = H()
        house.engine.house.shadeTriggers = ["officeDesiredShadeState": ["open": [H.eastShade], "closed": [H.eastShade]]]
        let open = house.key(["what": "variable", "variable": H.office, "value": "open"], "open")
        let closed = house.key(["what": "variable", "variable": H.office, "value": "closed"], "closed")
        XCTAssertEqual(house.face("open").name, "Office shades")
        XCTAssertEqual(house.face("closed").lit, true)
        XCTAssertEqual(house.face("open").lit, false)
        // It already says so: "mixed" first, or no trigger in Indigo would start.
        await house.press(closed)
        XCTAssertEqual(house.orders, [.variable(H.office, "mixed")])
        let other = H()
        other.engine.house.shadeTriggers = house.engine.house.shadeTriggers
        await other.press(open)
        XCTAssertEqual(other.orders, [.variable(H.office, "open")])
    }

    func testAShadeMissingFromIndigoIsntLeftBehindInSilence() async {
        let house = H()
        await house.press(house.key(["devices": [H.eastShade, 999]]))
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().state, "Not in Indigo")
    }

    func testAShadeThatDoesntAnswerSaysSo() {
        let house = H()
        house.change(H.eastShade, ["errorState": .string("no ack")])
        house.key(["devices": [H.eastShade, H.westShade]])
        XCTAssertEqual(house.face().state, "1 of 2 silent")
        XCTAssertEqual(house.face().tone, .problem)
    }

    // MARK: - The office: three action groups, each lit while the shades are as it leaves them

    static let office = ["open": (H.open, [100, 100, 100]), "normal": (H.normal, [51, 100, 100]), "closed": (H.closed, [0, 0, 0])]

    static func officeKey(_ name: String) -> [String: Any] {
        let (group, heights) = office[name]!
        return ["what": "group", "group": group, "lit": zip([H.eastShade, H.westShade, H.northShade], heights).map { ["id": $0, "level": $1] }]
    }

    private func office(_ house: TestHouse, deck: String = "deck") -> [String: DeckEvent.Place] {
        Self.office.keys.reduce(into: [:]) { $0[$1] = house.key(Self.officeKey($1), $1 + (deck == "deck" ? "" : deck), device: deck) }
    }

    private func lit(_ house: TestHouse, _ deck: String = "") -> [String] { Self.office.keys.filter { house.face($0 + deck).lit == true }.sorted() }

    func testOneOfTheThreeIsLitAtMost() {
        let house = H()
        _ = office(house)
        for (east, west, north, expected) in [(100, 100, 100, ["open"]), (50, 100, 100, ["normal"]), (51, 100, 100, ["normal"]), (0, 0, 0, ["closed"]), (3, 0, 0, ["closed"]),
                                              (55, 96, 100, ["normal"]), (57, 100, 100, []), (75, 100, 100, []), (0, 100, 100, []), (100, 100, 94, [])] {
            house.shades(east, west, north)
            XCTAssertEqual(lit(house), expected, "\(east) \(west) \(north)")
        }
    }

    /// A scene may leave any shade anywhere: here one stands half open between two closed ones.
    func testASceneWithTheOthersClosedIsToldFromClosed() {
        let house = H()
        _ = office(house)
        let shades = [H.eastShade, H.westShade, H.northShade]
        house.key(["what": "group", "group": H.normal, "lit": zip(shades, [51, 0, 0]).map { ["id": $0, "level": $1] }], "normal")
        for (east, west, north, expected) in [(51, 0, 0, ["normal"]), (50, 0, 0, ["normal"]), (0, 0, 0, ["closed"]), (100, 100, 100, ["open"]), (51, 100, 100, []), (30, 0, 0, [])] {
            house.shades(east, west, north)
            XCTAssertEqual(lit(house), expected, "\(east) \(west) \(north)")
        }
        XCTAssertEqual(house.face("normal").symbol, .windows([51, 0, 0]))
    }

    /// A shade whose number was left empty says nothing of where the group leaves it, so it isn't drawn closed (owner,
    /// 17 December 2026: his Normal key showed one of three shades closed while its twin, East at 51, was right).
    func testAShadeWithoutAHeightIsNotDrawnClosed() {
        let house = H()
        house.key(["what": "group", "group": H.normal, "lit": [["id": H.eastShade, "level": 51], ["id": H.westShade, "level": 100], ["id": H.northShade, "on": false]]], "normal")
        XCTAssertEqual(house.face("normal").symbol, .windows([51, 100]))
        house.key(["what": "group", "group": H.normal, "lit": [["id": H.eastShade, "on": true], ["id": H.westShade, "on": false]]], "bare")
        guard case .system = house.face("bare").symbol else { return XCTFail("the plain symbol: \(house.face("bare").symbol)") }
    }

    /// The rule is Core's, the dashboard's On / Off widget's too: within 5, and a shade that doesn't answer or is disabled
    /// is never in place.
    func testADeviceThatDoesntAnswerOrIsDisabledIsNeverInPlace() {
        let house = H()
        _ = office(house)
        house.shades(51, 100, 100)
        XCTAssertEqual(lit(house), ["normal"])
        house.change(H.westShade, ["errorState": .string("no ack")])
        XCTAssertEqual(lit(house), [])
        house.change(H.westShade, ["errorState": .string(""), "enabled": .bool(false)])
        XCTAssertEqual(lit(house), [])
    }

    func testEachKeyShowsItsNameAndItsWindows() {
        let house = H()
        _ = office(house)
        for (name, heights) in [("open", [100, 100, 100]), ("normal", [51, 100, 100]), ("closed", [0, 0, 0])] {
            XCTAssertEqual(house.face(name).state, name.capitalized)
            XCTAssertEqual(house.face(name).name, "Office Shades")
            XCTAssertEqual(house.face(name).symbol, .windows(heights), "as the group leaves them, wherever they are now")
        }
        let key = Self.officeKey("normal").merging(["name": "Half"]) { $1 }
        house.key(key, "named")
        XCTAssertEqual(house.face("named").state, "Half")
    }

    func testAShadeThatDoesntAnswerLightsNothing() {
        let house = H()
        _ = office(house)
        house.shades(0, 0, 0)
        house.change(H.westShade, ["errorState": .string("no ack")])
        XCTAssertEqual(lit(house), [])
        XCTAssertEqual(house.face("closed").hint, "1 no answer")
        house.devices[H.westShade] = nil
        house.load()
        XCTAssertEqual(lit(house), [])
        XCTAssertEqual(house.face("closed").hint, "Device missing")
    }

    func testMovedFromElsewhereEveryDeckChanges() {
        let house = H()
        _ = office(house)
        _ = office(house, deck: "virtual")
        XCTAssertEqual(lit(house), ["closed"])
        house.engine.refresh()
        house.deck.messages = []
        house.shades(50, 100, 100)
        house.engine.refresh()
        XCTAssertEqual(lit(house), ["normal"])
        XCTAssertEqual(lit(house, "virtual"), ["normal"])
        XCTAssertEqual(Set(house.deck.events("setImage").compactMap { $0["context"] as? String }), ["normal", "closed", "normalvirtual", "closedvirtual"])
        house.lose()
        XCTAssertEqual(lit(house), ["normal"], "the last known state, dimmed")
        XCTAssertEqual(house.face("normal").link, .reconnecting)
    }

    func testOpenAndThenClosedRunsBothAtOnce() async {
        let house = H()
        let keys = office(house)
        await house.press(keys["open"]!)
        await house.press(keys["open"]!)
        await house.press(keys["closed"]!)
        XCTAssertEqual(house.orders, [.run(group: H.open), .run(group: H.closed)], "the bounce is left out, the opposite isn't")
        await house.press(keys["open"]!)
        XCTAssertEqual(house.orders.last, .run(group: H.open), "with another key in between it is no bounce")
        XCTAssertEqual(house.deck.events("showAlert").count, 0)
    }

    func testOpenAndThenClosedWhileItIsAwayIsClosed() async {
        let house = H()
        let keys = office(house)
        house.lose()
        await house.press(keys["open"]!)
        await house.press(keys["closed"]!)
        house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders, [.run(group: H.closed)])
    }

    // MARK: - Other action groups

    func testAGroupWithNothingElseRunsAndSaysSent() async {
        let house = H()
        let key = house.key(["what": "group", "group": H.lampsOn])
        XCTAssertNil(house.face().lit)
        await house.press(key)
        XCTAssertEqual(house.orders, [.run(group: H.lampsOn)])
        XCTAssertEqual(house.face().banner, .sent)
    }

    func testASceneOfLightsAndAFan() {
        let house = H()
        house.key(["what": "group", "group": H.lampsOn, "lit": [["id": H.lamp, "level": 60], ["id": H.plug, "on": false], ["id": H.fan, "level": 33]]])
        XCTAssertEqual(house.face().lit, true)
        XCTAssertEqual(house.face().state, "On")
        house.change(H.lamp, ["onState": .bool(false)])
        XCTAssertEqual(house.face().lit, false, "off, whatever brightness it remembers")
        house.change(H.lamp, ["onState": .bool(true)])
        house.change(H.plug, ["onState": .bool(true)])
        XCTAssertEqual(house.face().lit, false)
    }

    // MARK: - Lit, for the rest

    func testEveryKeyIsLitWhileThingsAreAsItMakesThem() {
        let house = H()
        func lit(_ settings: [String: Any]) -> Bool? { house.key(settings); return house.face().lit }
        XCTAssertEqual(["toggle", "on", "off"].map { lit(["devices": [H.lamp], "press": $0]) }, [true, true, false])
        XCTAssertEqual(["toggle", "on", "off"].map { lit(["devices": [H.plug], "press": $0]) }, [false, false, true])
        XCTAssertEqual(lit(["devices": [H.lamp], "press": "level", "level": 60]), true)
        XCTAssertEqual(lit(["devices": [H.lamp], "press": "level", "level": 80]), false)
        XCTAssertEqual(lit(["devices": [H.fan], "press": "speed", "speed": 1]), true)
        XCTAssertEqual(lit(["devices": [H.fan], "press": "speed", "speed": 2]), false)
        XCTAssertEqual(lit(["devices": [H.lamp, H.plug]]), false)
        XCTAssertEqual(lit(["what": "variable", "variable": H.guestMode, "value": "off"]), true)
        XCTAssertEqual(lit(["what": "variable", "variable": H.guestMode, "value": "on", "otherValue": "off"]), false)
        for settings: [String: Any] in [["devices": [H.motion]], ["devices": [H.meter], "press": "read"], ["what": "variable", "variable": H.guestMode], [:], ["devices": [999]]] {
            XCTAssertNil(lit(settings))
        }
        house.change(H.lamp, ["errorState": .string("no ack")])
        XCTAssertEqual(lit(["devices": [H.lamp]]), false)
        XCTAssertEqual(house.face().state, "No answer")
    }

    func testSeveralDevicesSwitchTogether() async {
        let house = H()
        let key = house.key(["devices": [H.lamp, H.plug]])
        XCTAssertEqual(house.face().state, "1 of 2 on")
        XCTAssertEqual(house.face().hint, "Press: On")
        await house.press(key)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: true), .set(device: H.plug, active: true)])
        await house.press(key)
        XCTAssertEqual(house.orders.suffix(2), [.set(device: H.lamp, active: false), .set(device: H.plug, active: false)])
    }

    // MARK: - Variables

    func testVariables() async {
        let house = H()
        await house.press(house.key(["what": "variable", "variable": H.guestMode], "show"))
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face("show").state, "off")
        await house.press(house.key(["what": "variable", "variable": H.guestMode, "value": "on"], "set"))
        await house.press(house.key(["what": "variable", "variable": H.guestMode, "value": "off", "otherValue": "on"], "swap"))
        XCTAssertEqual(house.orders, [.variable(H.guestMode, "on"), .variable(H.guestMode, "on")])
    }

    // MARK: - Dials

    func testTurningADialSetsTheNewestLevelAFewTimesASecond() async {
        let house = H()
        let dial = house.key(["devices": [H.lamp]], dial: true)
        for _ in 0..<20 {
            house.engine.take(.dialTurned(dial, ticks: 1))
            await house.settle(0.01)
        }
        await house.settle(0.3)
        XCTAssertEqual(house.orders.last, .level(device: H.lamp, 100))
        XCTAssertLessThanOrEqual(house.orders.count, 6)
        await house.press(dial)
        XCTAssertEqual(house.orders.last, .set(device: H.lamp, active: false))
    }

    func testTurningAloneNeverMovesShadesOrSwitches() async {
        let house = H()
        house.engine.take(.dialTurned(house.key(["devices": [H.eastShade]], "s", dial: true), ticks: 2))
        house.engine.take(.dialTurned(house.key(["devices": [H.plug]], "p", dial: true), ticks: 2))
        house.engine.take(.dialTurned(house.key(["devices": [H.eastShade]], "e", dial: true), ticks: 2))
        await house.settle(0.2)
        XCTAssertEqual(house.orders, [])
    }

    /// A shade's dial chooses a height while it turns, and its press sets it: nothing moves before.
    func testAShadeDialChoosesAndThePressSets() async {
        let house = H()
        let dial = house.key(["devices": [H.eastShade]], dial: true)
        house.engine.take(.dialTurned(dial, ticks: 3))
        await house.settle()
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().hint, "Press: 15%")
        XCTAssertEqual(house.face().level, 15)
        house.engine.take(.dialTurned(dial, ticks: 5))
        await house.settle()
        XCTAssertEqual(house.face().hint, "Press: 40%")
        await house.press(dial)
        XCTAssertEqual(house.orders, [.level(device: H.eastShade, 40)])
        XCTAssertNotEqual(house.face().hint, "Press: 40%", "the choice is used once")
    }

    /// All the way open or closed is an ordinary press: through the room's variable, where there is one.
    func testAShadeDialTurnedFullyOpenPressesOpen() async {
        let house = H()
        let dial = house.key(["devices": [H.eastShade]], dial: true)
        house.engine.take(.dialTurned(dial, ticks: 30))
        await house.settle()
        XCTAssertEqual(house.face().hint, "Press: 100%")
        await house.press(dial)
        XCTAssertEqual(house.orders, [.set(device: H.eastShade, active: true)])
    }

    /// A choice nobody pressed for is forgotten, and the press is the key's own again.
    func testAnUnpressedChoiceIsForgotten() async {
        let house = H()
        house.engine.aimSeconds = 0.2
        let dial = house.key(["devices": [H.eastShade]], dial: true)
        house.engine.take(.dialTurned(dial, ticks: 4))
        await house.settle(0.3)
        XCTAssertNotEqual(house.face().hint, "Press: 20%")
        await house.press(dial)
        XCTAssertEqual(house.orders, [.set(device: H.eastShade, active: true)])
    }

    /// A lamp can be set to choose first too; by default it changes at once.
    func testALampDialCanChooseFirst() async {
        let house = H()
        let dial = house.key(["devices": [H.lamp], "dialChooses": true], dial: true)
        house.engine.take(.dialTurned(dial, ticks: 5))
        await house.settle(0.3)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().hint, "Press: 70%")
        await house.press(dial)
        XCTAssertEqual(house.orders, [.level(device: H.lamp, 70)])
        let off = house.key(["devices": [H.lamp], "dialChooses": true], "off", dial: true)
        house.engine.take(.dialTurned(off, ticks: -50))
        await house.settle()
        await house.press(off)
        XCTAssertEqual(house.orders.last, .set(device: H.lamp, active: false), "turned right down is off")
    }

    func testAFanDialGoesOneSpeedAtATime() async {
        let house = H()
        let dial = house.key(["devices": [H.fan]], dial: true)
        house.engine.take(.dialTurned(dial, ticks: 1))
        await house.settle()
        XCTAssertEqual(house.orders, [.level(device: H.fan, 67)])
        XCTAssertEqual(house.face().state, "\u{2192} Medium")
    }

    // MARK: - Damaged settings

    func testDamagedSettingsDoNothing() async {
        let house = H()
        for (index, settings) in [["devices": "nonsense"], ["devices": [-4]], ["devices": [[1, 2]]], ["devices": [1e30]], ["group": "x", "what": "group"], ["press": 7], ["what": 5],
                                          ["what": "variable", "variable": true], ["what": "group", "lit": [["id": "x"], 5, ["level": 7]]]].enumerated() {
            let key = house.key(settings as [String: Any], "\(index)")
            await house.press(key)
            _ = house.face(key.context)
        }
        XCTAssertEqual(house.orders, [])
    }
}
