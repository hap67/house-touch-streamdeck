import XCTest
@testable import IndigoHomeCore

/// Images for many states: the stored format survives a round trip on a plan item and in a widget's
/// settings, rules match as described, and Make Steps makes the ranges it says.
final class StateImagesTests: XCTestCase {
    private func dimmer(_ level: Int, on: Bool? = nil) -> IndigoDevice {
        IndigoDevice(raw: .object([
            "id": .number(7), "name": .string("Cans"), "class": .string("indigo.DimmerDevice"),
            "brightness": .number(Double(level)), "onState": .bool(on ?? (level > 0)),
        ]))
    }

    private func sample() -> StateImageSet { Self.fixed }

    private static let fixed = StateImageSet(rules: [
            StateImageRule(state: "brightness", test: .range, from: 0, to: 0,
                           look: StateImageLook(symbol: "lightbulb", tint: .gray)),
            StateImageRule(state: "brightness", test: .range, from: 1, to: 25,
                           look: StateImageLook(symbol: "lightbulb.fill", tint: .yellow, opacity: 0.4)),
            StateImageRule(state: "states.hvacOperationMode", test: .equals, text: "heating",
                           look: StateImageLook(symbol: "flame.fill", tint: .orange), name: "Heating"),
            StateImageRule(test: .on, look: StateImageLook(symbol: "ih.light.can.lit")),
        ], otherwise: StateImageLook(symbol: "questionmark.circle"))

    func testPlacementRoundTrip() throws {
        var placement = Placement(kind: .device, objectId: 7, x: 0.2, y: 0.3)
        placement.stateImages = sample()
        let data = try JSONEncoder().encode(placement)
        let back = try JSONDecoder().decode(Placement.self, from: data)
        XCTAssertEqual(back.stateImages, sample())
        XCTAssertEqual(back, placement)
        // Older plans without the field still read, with no state images.
        let old = try JSONDecoder().decode(Placement.self, from: Data(#"{"kind":"device","objectId":7,"x":0.5,"y":0.5}"#.utf8))
        XCTAssertNil(old.stateImages)
    }

    func testAreaRoundTripKeepsStateImages() throws {
        var placement = Placement(kind: .device, objectId: 7, x: 0.2, y: 0.3)
        placement.stateImages = sample()
        var area = Area(name: "Main")
        area.placements = [placement]
        let layout = FloorplanLayout(areas: [area])
        let back = try JSONDecoder().decode(FloorplanLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(back.areas.first?.placements.first?.stateImages, sample())
    }

    func testWidgetSettingRoundTrip() throws {
        var widget = ScreenWidget(type: "device", target: .number(7))
        widget.settings[StateImagesKey.widget] = sample().json
        var screen = ScreenDocument(name: "Test")
        screen.widgets = [widget]
        let back = ScreenDocument(json: screen.json)
        XCTAssertEqual(StateImageSet(json: back.widgets.first?.settings[StateImagesKey.widget]), sample())
    }

    func testStoredFormat() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(sample()))
        let first = json["rules"]?.array?.first
        XCTAssertEqual(first?["state"]?.string, "brightness")
        XCTAssertEqual(first?["test"]?.string, "range")
        XCTAssertEqual(first?["from"]?.double, 0)
        XCTAssertEqual(first?["symbol"]?.string, "lightbulb")
        XCTAssertEqual(first?["tint"]?.string, "gray")
        XCTAssertNil(json["rules"]?.array?.last?["state"], "on and off rules store no state")
        XCTAssertEqual(json["otherwise"]?["symbol"]?.string, "questionmark.circle")
    }

    func testLenientDecoding() throws {
        let text = #"""
        {"rules": [
            {"test": "range", "state": "brightness", "from": 0, "to": 50, "symbol": "a"},
            {"state": "brightness"},
            {"test": "between", "state": "brightness", "symbol": "b", "futureField": 1},
            {"test": "on", "tint": "green"}
        ]}
        """#
        let set = try JSONDecoder().decode(StateImageSet.self, from: Data(text.utf8))
        XCTAssertEqual(set.rules.count, 3, "a rule without a test is dropped")
        XCTAssertNil(set.rules[1].test, "an unknown test is kept but never matches")
        XCTAssertFalse(set.rules[1].matches(dimmer(10)))
        XCTAssertNil(set.rules[2].look.tint, "green is not a palette color")
        let again = try JSONDecoder().decode(StateImageSet.self, from: JSONEncoder().encode(set))
        XCTAssertEqual(again.rules[1].testName, "between", "an unknown test is written back as it came")
    }

    func testFirstMatchWins() {
        let set = sample()
        XCTAssertEqual(set.choice(for: dimmer(0))?.look.symbol, "lightbulb")
        XCTAssertEqual(set.choice(for: dimmer(25))?.look.symbol, "lightbulb.fill")
        XCTAssertEqual(set.choice(for: dimmer(25))?.name, "Brightness 1 to 25")
        XCTAssertEqual(set.choice(for: dimmer(60))?.look.symbol, "ih.light.can.lit", "the on rule")
        XCTAssertEqual(set.choice(for: dimmer(60, on: false))?.look.symbol, "questionmark.circle", "otherwise")
        XCTAssertNil(set.choice(for: dimmer(60, on: false))?.name)
    }

    func testTextStates() {
        let thermostat = IndigoDevice(raw: .object([
            "id": .number(9), "class": .string("indigo.ThermostatDevice"),
            "states": .object(["hvacOperationMode": .string("Heating")]),
        ]))
        let rule = sample().rules[2]
        XCTAssertTrue(rule.matches(thermostat), "ignores case")
        XCTAssertEqual(rule.spokenName, "Heating")
        let idle = StateImageRule(state: "states.hvacOperationMode", test: .equals, text: "idle")
        XCTAssertFalse(idle.matches(thermostat))
        XCTAssertEqual(idle.spokenName, "Hvac operation mode: idle")
    }

    func testMakeSteps() throws {
        let rules = try XCTUnwrap(StateImageSet.steps(state: "brightness", from: 0, to: 100, step: 5) { i, n in
            StateImageLook(symbol: "lightbulb.fill", opacity: 0.2 + 0.8 * Double(i) / Double(n - 1))
        })
        XCTAssertEqual(rules.count, 20)
        XCTAssertEqual(rules[8].spokenName, "Brightness 40 to 45")
        XCTAssertEqual(rules.last?.to, 100)
        XCTAssertEqual(StateImageSet(rules: rules).choice(for: dimmer(45))?.name, "Brightness 40 to 45",
                       "a boundary takes the lower range")
        XCTAssertNil(StateImageSet.steps(state: "brightness", from: 0, to: 100, step: 4) { _, _ in StateImageLook() },
                     "25 steps is more than 20")
        XCTAssertEqual(StateImageSet.steps(state: "temperature", from: 60, to: 80, step: 3) { _, _ in StateImageLook() }?.count, 7)
        XCTAssertNil(StateImageSet.steps(state: "brightness", from: 10, to: 0, step: 5) { _, _ in StateImageLook() })
    }

    func testAtMostTwentyRules() {
        let many = (0..<30).map { StateImageRule(from: Double($0), to: Double($0)) }
        XCTAssertEqual(StateImageSet(rules: many).rules.count, 20)
    }
}
