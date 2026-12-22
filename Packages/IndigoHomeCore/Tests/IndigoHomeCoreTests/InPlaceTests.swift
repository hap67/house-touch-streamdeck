import XCTest
@testable import IndigoHomeCore

/// One rule for "as it should be": a Stream Deck action group key and the dashboard's On / Off widget (owner,
/// 17 December 2026).
@MainActor
final class InPlaceTests: XCTestCase {
    private let lamp = 1, shade = 2, plug = 3
    private var indigo: IndigoStore!

    override func setUp() async throws {
        indigo = IndigoStore(settings: ServerSettings())
        load(lampLevel: 60, shadeLevel: 51, plugOn: true)
    }

    private func load(lampLevel: Int, shadeLevel: Int, plugOn: Bool, shadeError: String = "", shadeEnabled: Bool = true) {
        func device(_ id: Int, _ name: String, _ kind: String, _ more: [String: JSONValue]) -> JSONValue {
            var raw: [String: JSONValue] = ["id": .number(Double(id)), "name": .string(name), "class": .string("indigo.\(kind)Device"),
                                            "folderId": .number(0), "enabled": .bool(true), "errorState": .string("")]
            raw.merge(more) { _, new in new }
            return .object(raw)
        }
        indigo.loadDemo(devices: [
            device(lamp, "Reading Lamp", "Dimmer", ["brightness": .number(Double(lampLevel)), "onState": .bool(lampLevel > 0)]),
            device(shade, "Den East Shade", "Dimmer", ["brightness": .number(Double(shadeLevel)), "onState": .bool(shadeLevel > 0),
                                                       "errorState": .string(shadeError), "enabled": .bool(shadeEnabled)]),
            device(plug, "Den Plug", "Relay", ["onState": .bool(plugOn)]),
        ], variables: [], actions: [], deviceFolders: [:], log: [])
    }

    private func facts(_ id: Int) -> DeviceFacts? {
        guard var facts = DeviceFacts.make(id, indigo: indigo, layout: LayoutStore(demo: true)) else { return nil }
        if id == shade {
            facts = DeviceFacts(fixture: facts.fixture, device: facts.device, style: .shade, invert: false, look: facts.look)
        }
        return facts
    }

    func testALevelCountsWithinFive() {
        XCTAssertTrue(InPlace.isInPlace(WantedState(id: lamp, level: 60), facts(lamp)))
        XCTAssertTrue(InPlace.isInPlace(WantedState(id: lamp, level: 55), facts(lamp)))
        XCTAssertFalse(InPlace.isInPlace(WantedState(id: lamp, level: 54), facts(lamp)))
        XCTAssertTrue(InPlace.isInPlace(WantedState(id: shade, level: 50), facts(shade)))
        XCTAssertFalse(InPlace.isInPlace(WantedState(id: shade, level: 100), facts(shade)))
    }

    func testOffAndOnDifferForALightButNotForAShade() {
        load(lampLevel: 3, shadeLevel: 3, plugOn: false)
        XCTAssertFalse(InPlace.isInPlace(WantedState(id: lamp, level: 0), facts(lamp)), "a lamp at 3% is on")
        XCTAssertTrue(InPlace.isInPlace(WantedState(id: shade, level: 0), facts(shade)), "a closed shade may report 3")
    }

    func testWithoutALevelOnlyOnOrOffCounts() {
        XCTAssertTrue(InPlace.isInPlace(WantedState(id: plug, on: true), facts(plug)))
        XCTAssertTrue(InPlace.isInPlace(WantedState(id: shade, on: true), facts(shade)), "a shade part of the way up is up")
        XCTAssertTrue(InPlace.isOn(facts(lamp), wanted: nil))
        XCTAssertFalse(InPlace.isOff(facts(lamp)))
    }

    func testADeviceThatDoesntAnswerOrIsDisabledIsNeverInPlace() {
        load(lampLevel: 60, shadeLevel: 0, plugOn: true, shadeError: "no ack")
        XCTAssertFalse(InPlace.isInPlace(WantedState(id: shade, level: 0), facts(shade)))
        XCTAssertFalse(InPlace.isOff(facts(shade)), "nor surely off")
        load(lampLevel: 60, shadeLevel: 0, plugOn: true, shadeEnabled: false)
        XCTAssertFalse(InPlace.isInPlace(WantedState(id: shade, level: 0), facts(shade)))
        XCTAssertFalse(InPlace.isInPlace(WantedState(id: 99, on: false), nil))
    }

    func testHowTheyAreNow() {
        XCTAssertEqual(InPlace.asItIs(facts(shade)!), WantedState(id: shade, level: 50), "a shade to the nearest 5")
        XCTAssertEqual(InPlace.asItIs(facts(lamp)!), WantedState(id: lamp, level: 60))
        XCTAssertEqual(InPlace.asItIs(facts(plug)!), WantedState(id: plug, on: true))
    }

    func testStoredAsTheStreamDeckStoresIt() {
        let json: JSONValue = .array([.object(["id": .number(2), "level": .number(140)]), .object(["id": .number(3), "on": .bool(false)]),
                                      .object(["id": .number(2), "on": .bool(true)]), .object(["id": .number(4)]), .number(5)])
        let list = WantedState.list(json)
        XCTAssertEqual(list, [WantedState(id: 2, level: 100), WantedState(id: 3, on: false)])
        XCTAssertEqual(WantedState.list(.array(list.map(\.json))), list)
    }
}
