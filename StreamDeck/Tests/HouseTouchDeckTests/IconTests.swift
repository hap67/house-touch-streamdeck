import AppKit
import XCTest
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// The icon a person chose for a key, and the pictures of variables.
@MainActor
final class IconTests: XCTestCase {
    typealias H = TestHouse
    private let shades = [H.eastShade, H.westShade, H.northShade]

    private func face(_ house: H, _ settings: [String: Any], _ context: String = "k") -> KeyFace {
        house.key(settings, context)
        return house.face(context)
    }

    // MARK: - A chosen icon

    func testAChosenIconTakesTheShapeOfTheState() {
        let house = H()
        let lamp: [String: Any] = ["devices": [H.lamp], "icon": "ih.light.can"]
        XCTAssertEqual(face(house, lamp).symbol, .system("ih.light.can.lit"))
        house.change(H.lamp, ["onState": .bool(false), "brightness": .number(0)])
        XCTAssertEqual(face(house, lamp).symbol, .system("ih.light.can"))
        // Unlocked is the open shape.
        let lock: [String: Any] = ["devices": [H.lock], "icon": "lock"]
        XCTAssertEqual(face(house, lock).symbol, .system("lock"))
        house.change(H.lock, ["onState": .bool(false)])
        XCTAssertEqual(face(house, lock).symbol, .system("lock.open"))
        XCTAssertEqual(face(house, ["devices": [H.fan], "icon": "fan.ceiling"]).symbol, .system("fan.ceiling.fill"))
        // One shape: the state is still there in words.
        let star = face(house, ["devices": [H.plug], "icon": "calendar"])
        XCTAssertEqual(star.symbol, .system("calendar"))
        XCTAssertEqual(star.state, "Off")
    }

    /// For the office keys the windows are the automatic picture; a chosen icon shows how the shades are now.
    func testAChosenIconReplacesTheWindows() {
        let house = H()
        for name in ["open", "normal", "closed"] {
            let settings = PressTests.officeKey(name).merging(["icon": "curtains.closed"]) { $1 }
            house.shades(0, 0, 0)
            XCTAssertEqual(face(house, settings, name).symbol, .system("curtains.closed"), name)
            XCTAssertEqual(house.face(name).lit, name == "closed")
            house.shades(51, 100, 100)
            XCTAssertEqual(face(house, settings, name).symbol, .system("curtains.open"), name)
            XCTAssertEqual(house.face(name).lit, name == "normal")
        }
        XCTAssertEqual(face(house, ["devices": shades, "icon": "curtains.closed"]).symbol, .system("curtains.open"))
        // A group nothing is known of shows the first shape.
        XCTAssertEqual(face(house, ["what": "group", "group": H.lampsOn, "icon": "star"]).symbol, .system("star"))
    }

    func testTroubleIsStillSaid() {
        let house = H()
        house.change(H.lamp, ["errorState": .string("no ack")])
        let silent = face(house, ["devices": [H.lamp], "icon": "star"])
        XCTAssertEqual(silent.symbol, .system("exclamationmark.triangle"))
        XCTAssertEqual(silent.tone, .problem)
        XCTAssertEqual(silent.state, "No answer")
        XCTAssertEqual(face(house, ["devices": [999], "icon": "star"]).symbol, .system("questionmark"))
        house.change(H.plug, ["enabled": .bool(false)])
        XCTAssertEqual(face(house, ["devices": [H.plug], "icon": "star"]).symbol, .system("nosign"))
    }

    func testASensorKeepsItsNumber() {
        let house = H()
        let outside = face(house, ["devices": [H.outside], "icon": "thermometer.sun"])
        XCTAssertEqual(outside.symbol, .reading("72.5", unit: ""))
        XCTAssertEqual(outside.icon, "thermometer.sun")
        XCTAssertNil(face(house, ["devices": [H.outside]]).icon)
        XCTAssertEqual(face(house, ["devices": [H.motion], "icon": "figure.stand"]).symbol, .system("figure.stand"))
    }

    func testAnUnknownIconIsTheAutomaticOne() {
        let house = H()
        let usual = face(house, ["devices": [H.lamp]])
        for icon: Any in ["from.a.newer.version", 5, "", ["x"], "curtains.open", "ih.light.nothing"] {
            XCTAssertEqual(face(house, ["devices": [H.lamp], "icon": icon]), usual, "\(icon)")
        }
    }

    /// It is only a picture: a lock shown as a lamp still asks, a lamp shown as a lock doesn't, and the same is sent.
    func testAnIconChangesNothingAboutAPress() async {
        let keys: [[String: Any]] = [["devices": [H.lamp]], ["devices": [H.lock]], ["devices": [H.door]], ["devices": [H.fan], "press": "nextSpeed"], ["devices": [H.motion]], ["devices": shades],
                                     PressTests.officeKey("open"), ["what": "variable", "variable": H.office, "value": "open"], ["what": "variable", "variable": H.guestMode, "value": "on"]]
        for icon in ["lightbulb", "lock.fill", "door.garage.closed", "thermometer.medium", "roller.shade.closed"] {
            for key in keys {
                let plain = H(), dressed = H()
                await plain.press(plain.key(key))
                await dressed.press(dressed.key(key.merging(["icon": icon]) { $1 }))
                XCTAssertEqual(plain.orders, dressed.orders, "\(icon) \(key)")
                let (a, b) = (plain.face(), dressed.face())
                XCTAssertEqual(a.banner, b.banner)
                XCTAssertEqual([a.state, a.name, a.hint], [b.state, b.name, b.hint])
                XCTAssertEqual(a.lit, b.lit)
                XCTAssertEqual(a.tone, b.tone)
                let (one, other) = (KeySettings(TestHouse.place("k", key).settings), KeySettings(TestHouse.place("k", key.merging(["icon": icon]) { $1 }).settings))
                XCTAssertEqual(one.subject, other.subject)
                let rules = PressRules(house: plain.engine.house)
                XCTAssertEqual(rules.asks(one), rules.asks(other))
                XCTAssertEqual(rules.decide(one), rules.decide(other))
                XCTAssertEqual(rules.isReading(one), rules.isReading(other))
            }
        }
    }

    // MARK: - The app's own symbols

    func testEveryIconOfTheLibraryCanBeDrawn() throws {
        for icon in IconLibrary.groups.flatMap(\.icons) {
            for name in Set([icon.name, icon.active]) {
                let data = FaceDrawing.picture(width: 40, height: 40, scale: 1) { FaceDrawing.symbol(name, in: CGRect(x: 4, y: 4, width: 32, height: 32), color: CGColor(gray: 1, alpha: 1), $0) }
                let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(data)))
                let drawn = (0..<40).flatMap { x in (0..<40).map { (x, $0) } }.filter { (image.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 0) > 0.4 }
                XCTAssertGreaterThan(drawn.count, 20, name)
                XCTAssertTrue(drawn.allSatisfy { 3...36 ~= $0.0 && 3...36 ~= $0.1 }, "\(name) stays in its place")
            }
        }
        XCTAssertNil(OwnSymbol.named("lightbulb"))
        // A filled one keeps its holes, or a circle with a mark in it would be a plain disc.
        for name in ["power.circle.fill", "poweroutlet.type.b.fill", "sos.circle.fill", "exclamationmark.triangle.fill"] {
            let data = FaceDrawing.picture(width: 80, height: 80, scale: 1) { FaceDrawing.symbol(name, in: CGRect(x: 0, y: 0, width: 80, height: 80), color: CGColor(gray: 1, alpha: 1), $0) }
            let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(data)))
            let holes = (28..<52).flatMap { x in (25..<58).map { (x, $0) } }.filter { (image.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 0) < 0.3 }
            XCTAssertGreaterThan(holes.count, 30, name)
        }
    }

    /// OwnSymbols.swift is written from the app's asset catalog: both draw the same.
    func testTheOutlinesAreThoseOfTheApp() throws {
        let catalog = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../IndigoHome/Assets.xcassets")
        let names = try FileManager.default.contentsOfDirectory(atPath: catalog.path).filter { $0.hasPrefix("ih.") }.map { String($0.dropLast(".symbolset".count)) }
        XCTAssertEqual(Set(names), Set(OwnSymbols.layers.keys))
        for name in names {
            let text = try String(contentsOf: catalog.appending(path: "\(name).symbolset/\(name).svg"), encoding: .utf8)
            let paths = text.components(separatedBy: "<path ").dropFirst().compactMap { $0.components(separatedBy: " d=\"").last?.components(separatedBy: "\"").first }
            XCTAssertEqual(paths, OwnSymbols.layers[name], "run scripts/make_symbols.py")
        }
        // Can, lit: the ring is hollow, the lit one is full with rays.
        let off = try XCTUnwrap(OwnSymbol.named("ih.light.can")), on = try XCTUnwrap(OwnSymbol.named("ih.light.can.lit"))
        XCTAssertFalse(off.shape.contains(CGPoint(x: 46, y: -36)))
        XCTAssertTrue(off.shape.contains(CGPoint(x: 22, y: -36)))
        XCTAssertTrue(on.shape.contains(CGPoint(x: 46, y: -36)))
        XCTAssertEqual(off.box, on.box, "so it stays in place when it lights up")
        XCTAssertEqual(off.shape.boundingBoxOfPath.height, 56, accuracy: 0.5)
    }

    // MARK: - Variables

    /// The owner's office keys, made as variables: no "#", and the state is there.
    func testAShadeVariablesKeyShowsAWindow() {
        let house = H()
        func key(_ value: String?, _ other: String? = nil) -> KeyFace {
            face(house, ["what": "variable", "variable": H.office].merging([value.map { ("value", $0) }, other.map { ("otherValue", $0) }].compactMap { $0 }.reduce(into: [String: Any]()) { $0[$1.0] = $1.1 }) { $1 })
        }
        for (now, lit) in [("open", 0), ("normal", 1), ("closed", 2)] {
            // Changed from Indigo, not from a key.
            house.variable(H.office, now)
            for (index, (value, height)) in [("open", 100), ("normal", 50), ("closed", 0)].enumerated() {
                let face = key(value)
                XCTAssertEqual(face.symbol, .windows([height]), "\(value) while \(now)")
                XCTAssertEqual(face.lit, index == lit, "\(value) while \(now)")
                XCTAssertEqual(face.state, now, "the value now, in words")
            }
        }
        // Without a value it shows the variable as it is, and is neither lit nor unlit.
        XCTAssertEqual(key(nil).symbol, .windows([0]))
        XCTAssertNil(key(nil).lit)
        XCTAssertEqual(key(nil).state, "closed")
        // Two values: the picture follows the variable.
        XCTAssertEqual(key("open", "closed").symbol, .windows([0]))
        XCTAssertEqual(key("open", "closed").lit, false)
        house.variable(H.office, "open")
        XCTAssertEqual(key("open", "closed").symbol, .windows([100]))
        XCTAssertEqual(key("open", "closed").lit, true)
        XCTAssertEqual(key("open", "closed").hint, "Press: closed")
        house.variable(H.office, "mixed")
        XCTAssertEqual(key("open", "closed").symbol, .windows([50]))
        XCTAssertEqual(key("open").lit, false)
        house.variable(H.office, "")
        XCTAssertEqual(key(nil).symbol, .system("questionmark"))
        house.variable(H.office, "40")
        XCTAssertEqual(key(nil).symbol, .windows([40]))
    }

    func testOtherVariables() {
        let house = H()
        func symbol(_ now: String, _ more: [String: Any] = [:]) -> KeyFace.Symbol {
            house.variable(H.guestMode, now)
            return face(house, ["what": "variable", "variable": H.guestMode].merging(more) { $1 }).symbol
        }
        for (on, off) in [("on", "off"), ("true", "false"), ("Yes", "No")] {
            XCTAssertEqual(symbol(on), .toggle(true))
            XCTAssertEqual(symbol(off), .toggle(false))
            XCTAssertEqual(symbol(off, ["value": on]), .toggle(false), "as it is now")
        }
        XCTAssertEqual(symbol("12.5"), .system("number"))
        XCTAssertEqual(symbol("Sunny"), .system("textformat"))
        XCTAssertEqual(symbol("home", ["value": "home", "otherValue": "away"]), .toggle(true))
        XCTAssertEqual(symbol("away", ["value": "home", "otherValue": "away"]), .toggle(false))
        XCTAssertEqual(symbol("on", ["icon": "person"]), .system("person.fill"))
        XCTAssertEqual(symbol("off", ["icon": "person"]), .system("person"))
    }

    /// "Open" typed for Indigo's "open" left a key dark for ever, and one with two values stuck on the first.
    /// A group of cabinet plugs, as the Virtual Devices plugin makes it, is a light by its name. Three things make it show
    /// as a plug all the same, and each is something a person said.
    func testWhyCabinetLightsShowAsAPlug() {
        let house = H(), all = 50, north = 51, south = 52
        house.add(all, "Study Cabinet Lights", "Relay", ["onState": .bool(false), "subType": .string(""), "model": .string("Device Group")])
        for (id, name) in [(north, "Study Cabinet North"), (south, "Study Cabinet South")] { house.add(id, name, "Relay", ["onState": .bool(false), "model": .string("Smart Plug")]) }
        house.load()
        func symbol(_ devices: Int...) -> KeyFace.Symbol { face(house, ["devices": devices]).symbol }
        XCTAssertEqual(symbol(all), .system("lightbulb"), "by its name")
        XCTAssertEqual(symbol(north), .system("poweroutlet.type.b"), "nothing in its name says light")
        XCTAssertEqual(symbol(north, south), .system("power"), "two plugs on one key")
        // 1. Confirmed as an outlet in the app, where "Confirm All" takes every guess at once.
        DeviceKinds.set([all: .outlet])
        XCTAssertEqual(symbol(all), .system("poweroutlet.type.b"))
        DeviceKinds.set([all: .light, north: .light])
        XCTAssertEqual(symbol(all), .system("lightbulb"))
        XCTAssertEqual(symbol(north), .system("lightbulb"), "said once, for every key")
        DeviceKinds.set([:])
        // 2. Named otherwise in the app.
        DeviceAliases.set([all: "Study Cabinets"])
        XCTAssertEqual(symbol(all), .system("poweroutlet.type.b"))
        DeviceAliases.set([:])
        // 3. Shown as an outlet on a shared plan.
        let layout = FloorplanLayout(areas: [Area(name: "Main", placements: [Placement(kind: .device, objectId: all, x: 0.5, y: 0.5, style: .outlet)])])
        house.variables[300] = .object(["id": .number(300), "name": .string("floorplan_layout"), "value": .string(String(decoding: try! JSONEncoder().encode(layout), as: UTF8.self))])
        house.connect()
        XCTAssertEqual(symbol(all), .system("poweroutlet.type.b"))
    }

    func testCapitalsAndSpacesDontMatter() async {
        let house = H()
        house.variable(H.guestMode, "On ")
        XCTAssertEqual(face(house, ["what": "variable", "variable": H.guestMode, "value": "on"]).lit, true)
        XCTAssertEqual(face(house, ["what": "variable", "variable": H.guestMode, "value": "on", "otherValue": "off"]).hint, "Press: off")
        house.variable(H.office, "closed")
        await house.press(house.key(["what": "variable", "variable": H.office, "value": "Closed"]))
        XCTAssertEqual(house.orders, [.variable(H.office, "mixed")], "it has the value already")
        // The value a second later goes out while this house is still there, not into the next test.
        await house.settle(1.1)
    }

    /// Two values that differ only in capitals are two values all the same.
    func testTwoValuesThatDifferOnlyInCapitals() async {
        let house = H(), key: [String: Any] = ["what": "variable", "variable": H.guestMode, "value": "Guest", "otherValue": "guest"]
        house.variable(H.guestMode, "Guest")
        XCTAssertEqual(face(house, key).lit, true)
        XCTAssertEqual(face(house, key).symbol, .toggle(true))
        await house.press(house.key(key))
        XCTAssertEqual(house.orders.last, .variable(H.guestMode, "guest"))
        house.variable(H.guestMode, "guest")
        XCTAssertEqual(face(house, key).lit, false)
        XCTAssertEqual(face(house, key).symbol, .toggle(false))
        await house.press(house.key(key, "other"))
        XCTAssertEqual(house.orders.last, .variable(H.guestMode, "Guest"))
        house.variable(H.guestMode, "GUEST")
        XCTAssertEqual(face(house, key).lit, true, "neither of them exactly: the first")
    }

    /// With "Lit when" a variable's key follows the shades themselves.
    func testAVariablesKeyCanGoByTheShades() {
        let house = H()
        let key: [String: Any] = ["what": "variable", "variable": H.office, "value": "normal", "lit": zip(shades, [51, 100, 100]).map { ["id": $0, "level": $1] }]
        XCTAssertEqual(face(house, key).symbol, .windows([51, 100, 100]))
        house.variable(H.office, "normal")
        XCTAssertEqual(face(house, key).lit, false, "set, but the shades aren't there")
        house.shades(50, 100, 100)
        XCTAssertEqual(face(house, key).lit, true)
        house.variable(H.office, "mixed")
        XCTAssertEqual(face(house, key).lit, true)
        house.change(H.westShade, ["errorState": .string("no ack")])
        XCTAssertEqual(face(house, key).hint, "1 no answer")
        XCTAssertEqual(house.face().lit, false)
        // A lock among them is only looked at: a variable's press asks nothing, as before.
        let rules = PressRules(house: house.engine.house)
        XCTAssertFalse(rules.asks(KeySettings(H.place("k", key.merging(["lit": [["id": H.lock, "on": true]]]) { $1 }).settings)))
    }
}
