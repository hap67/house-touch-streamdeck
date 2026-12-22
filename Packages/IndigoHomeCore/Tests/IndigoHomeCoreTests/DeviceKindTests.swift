import XCTest
@testable import IndigoHomeCore

/// "What is this?": a confirmed kind beats every guess, safety still wins, and the guess says why.
final class DeviceKindTests: XCTestCase {
    private func relay(_ id: Int, _ name: String, subType: String = "") -> IndigoDevice {
        IndigoDevice(raw: .object([
            "id": .number(Double(id)), "name": .string(name), "class": .string("indigo.RelayDevice"),
            "onState": .bool(false), "subType": .string(subType),
        ]))
    }

    override func tearDown() {
        DeviceKinds.set([:])
        super.tearDown()
    }

    func testGuessSaysWhereItCameFrom() {
        XCTAssertEqual(DeviceStyle.guess(for: relay(1, "Back Porch Lamp")).style, .porch)
        XCTAssertEqual(DeviceStyle.guess(for: relay(1, "Back Porch Lamp")).reason, "from its name")
        XCTAssertEqual(DeviceStyle.guess(for: relay(2, "Relay 7")).style, .outlet)
        XCTAssertTrue(DeviceStyle.guess(for: relay(2, "Relay 7")).reason.contains("relay"))
        XCTAssertTrue(DeviceStyle.isGeneric(relay(2, "Relay 7")))
    }

    func testConfirmedKindBeatsTheGuess() {
        let device = relay(3, "Relay 7")
        XCTAssertEqual(DeviceStyle.auto.resolved(for: device), .outlet)
        DeviceKinds.set([3: .shade])
        XCTAssertEqual(DeviceStyle.auto.resolved(for: device), .shade)
        // A plan item's own "Show as" still wins on that plan.
        XCTAssertEqual(DeviceStyle.fan.resolved(for: device), .fan)
    }

    func testIndigosLockStillAsksWhateverIsConfirmed() {
        DeviceKinds.set([4: .outlet])
        XCTAssertEqual(DeviceStyle.auto.resolved(for: relay(4, "Front Door", subType: "Lock")), .lock)
    }

    /// A plugin that says its device is a switch isn't overruled by "Door" in the name (the Utility Door
    /// Announce device showed as a door, "open for 11 minutes": owner, 29 November 2026).
    func testIndigosSwitchSubtypeBeatsADoorWordInTheName() {
        XCTAssertEqual(DeviceStyle.guess(for: relay(5, "Utility Door Announce")).style, .door)
        let announce = relay(5, "Utility Door Announce", subType: "kRelayDeviceSubType.Switch")
        XCTAssertEqual(DeviceStyle.guess(for: announce).style, .outlet)
        XCTAssertEqual(DeviceStyle.auto.resolved(for: announce), .outlet)
        // What it powers still shows: a switch named for its light is a light.
        XCTAssertEqual(DeviceStyle.guess(for: relay(6, "Front Door Light", subType: "Switch")).style, .light)
        // Indigo's lock is still a lock.
        XCTAssertEqual(DeviceStyle.guess(for: relay(7, "Utility Door", subType: "Lock")).style, .lock)
    }
}

/// A shade behind a wall switch stays a shade (owner, 29 November 2026: the Master Bedroom and Craft Room
/// shades showed as on/off switches); a light behind one is still worked through the switch.
@MainActor
final class BehindASwitchTests: XCTestCase {
    func testAShadeIsItselfALightIsTheSwitch() {
        let indigo = IndigoStore(settings: ServerSettings())
        DemoHouse.load(into: indigo)
        guard let shade = indigo.devices.values.first(where: { DeviceStyle.auto.resolved(for: $0).semantics == .position }),
              let light = indigo.devices.values.first(where: { $0.kind == .dimmer && DeviceStyle.auto.resolved(for: $0).semantics != .position }),
              let wall = indigo.devices.values.first(where: { $0.kind == .relay && $0.id != shade.id && $0.id != light.id }) else {
            return XCTFail("the demo house needs a shade, a light and a relay")
        }
        let shadeItem = Placement(kind: .device, objectId: shade.id, x: 0, y: 0, controlledBy: wall.id)
        XCTAssertEqual(shadeItem.actingDeviceID(in: indigo), shade.id)
        let lightItem = Placement(kind: .device, objectId: light.id, x: 0, y: 0, controlledBy: wall.id)
        XCTAssertEqual(lightItem.actingDeviceID(in: indigo), wall.id)
        XCTAssertEqual(Placement(kind: .device, objectId: light.id, x: 0, y: 0).actingDeviceID(in: indigo), light.id)
    }
}
