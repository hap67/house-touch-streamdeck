import XCTest
@testable import IndigoHomeCore

/// An Indigo Device Group shows its members, counted (owner, 22 December 2026: "All Door Chimes" said off while four of
/// its five members were on, because Indigo's group was "All On").
@MainActor
final class DeviceGroupTests: XCTestCase {
    private func relay(_ id: Int, on: Bool?, name: String, extra: [String: JSONValue] = [:]) -> JSONValue {
        var d: [String: JSONValue] = ["id": .number(Double(id)), "name": .string(name), "class": .string("indigo.RelayDevice"),
                                      "folderId": .number(0), "enabled": .bool(true), "supportsOnState": .bool(true)]
        if let on { d["onState"] = .bool(on) }
        for (k, v) in extra { d[k] = v }
        return .object(d)
    }

    /// As Indigo's feed sends a Device Group: members in `ownerProps.deviceList`, as text; `pluginProps` empty.
    private func group(_ id: Int, members: [Int], on: Bool, plugin: String = IndigoDevice.groupPluginID) -> JSONValue {
        relay(id, on: on, name: "All Door Chimes", extra: [
            "pluginId": .string(plugin), "deviceTypeId": .string("relayGroup"), "pluginProps": .object([:]),
            "ownerProps": .object(["deviceList": .array(members.map { .string(String($0)) }), "onOffType": .string("allOn")])])
    }

    private func house(_ members: [Bool?], groupOn: Bool = false, plugin: String = IndigoDevice.groupPluginID) -> IndigoStore {
        let indigo = IndigoStore(settings: ServerSettings())
        var list = members.enumerated().map { relay($0.offset + 1, on: $0.element, name: "Announce \($0.offset + 1)") }
        list.append(group(100, members: Array(1...members.count) + [999], on: groupOn, plugin: plugin))  // 999: not in Indigo
        indigo.loadForTests(devices: list, tags: [], demo: false)
        indigo.setForTests(.connected(.local))
        return indigo
    }

    private func facts(_ indigo: IndigoStore) -> DeviceFacts { DeviceFacts.make(100, indigo: indigo, layout: LayoutStore())! }

    func testFourOfFiveOnIsMixedNotOff() {
        let indigo = house([true, true, true, true, false])
        let f = facts(indigo)
        XCTAssertEqual(f.look.group, GroupCount(on: 4, count: 5))
        XCTAssertEqual(f.stateText, "4 of 5 on")
        XCTAssertEqual(f.look.badge, "4/5")
        XCTAssertEqual(f.tone, .off, "some on and some off is neutral, never red")
        XCTAssertEqual(f.toggleVerb, "Turn all on")
        XCTAssertEqual(InPlace.active(f), false)
        XCTAssertFalse(InPlace.isOff(f), "a mixed group is not off either")
        XCTAssertFalse(InPlace.isInPlace(WantedState(id: 100, on: false), f))
    }

    func testAllOnAndAllOffFollowTheMembersNotIndigosRule() {
        let on = facts(house([true, true, true], groupOn: false))     // Indigo late, or set otherwise: the members decide
        XCTAssertEqual(on.stateText, "All on")
        XCTAssertEqual(on.tone, .on)
        XCTAssertEqual(InPlace.active(on), true)
        XCTAssertEqual(on.toggleVerb, "Turn all off")
        let off = facts(house([false, false], groupOn: true))          // an "Any On" group can't be on with none on
        XCTAssertEqual(off.stateText, "All off")
        XCTAssertTrue(InPlace.isOff(off))
    }

    func testATapOnAMixedGroupTurnsItOnEvenWhenIndigoSaysOn() {
        let indigo = house([true, false], groupOn: true)               // an "Any On" group
        var sent: [String] = []
        indigo.commandForTests = { message, id in sent.append("\(message) \(id)"); return true }
        indigo.toggle(facts(indigo))
        XCTAssertEqual(sent, ["indigo.device.turnOn 100"])
        let all = house([true, true])
        var sentAll: [String] = []
        all.commandForTests = { message, id in sentAll.append("\(message) \(id)"); return true }
        all.toggle(facts(all))
        XCTAssertEqual(sentAll, ["indigo.device.turnOff 100"])
    }

    func testMembersThatCantBeReadLeaveIndigosOwnState() {
        let f = facts(house([nil, nil], groupOn: true))
        XCTAssertNil(f.look.group)
        XCTAssertEqual(f.stateText, "On")
    }

    func testOnlyIndigosDeviceGroupsAreGroups() {
        let f = facts(house([true, false], plugin: "com.example.other"))
        XCTAssertNil(f.look.group, "another plugin's deviceList setting may mean anything")
        XCTAssertFalse(f.stateText.contains(" of "))
    }

    func testMembersInTheGroupsOrderSkippingOnesIndigoDoesntList() {
        let indigo = house([true, false, true])
        XCTAssertEqual(indigo.groupMembers(indigo.devices[100]!).map(\.id), [1, 2, 3])
    }

    /// Indigo's feed puts a plugin's settings in `ownerProps`; a plugin lock read only `pluginProps` before.
    func testAPluginLockIsReadFromOwnerProps() {
        let lock = IndigoDevice(raw: relay(5, on: true, name: "Side Door", extra: [
            "pluginProps": .object([:]), "ownerProps": .object(["IsLockSubType": .bool(true)])]))
        XCTAssertTrue(lock.isLockSubType)
    }

    func testDoorInAGroupsNameDoesntMakeItADoorButGarageStillAsks() {
        let chimes = IndigoDevice(raw: group(100, members: [1], on: false))
        XCTAssertEqual(DeviceStyle.guess(for: chimes).style.semantics, .power)
        var garage = group(101, members: [1], on: false)
        garage["name"] = .string("All Garage Doors")
        XCTAssertTrue(DeviceStyle.guess(for: IndigoDevice(raw: garage)).style.needsConfirmation)
    }

    func testTheDemoHouseHasAMixedGroup() {
        let indigo = IndigoStore(settings: ServerSettings())
        DemoHouse.load(into: indigo)
        let group = indigo.devices.values.first { $0.name == "All Porch Lights" }!
        XCTAssertEqual(indigo.groupCount(group), GroupCount(on: 2, count: 4))
    }
}
