import Observation
import XCTest
@testable import IndigoHomeCore

/// What is worked out once and kept (19 December 2026) must never be out of date: folders, A/V equipment, the plugin's
/// status and the dates read from Indigo's text.
@MainActor
final class KeptCopiesTests: XCTestCase {
    private func device(_ id: Int, _ name: String, folder: Int, on: Bool = false, plugin: Bool = false) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .number(Double(id)), "name": .string(name), "class": .string("indigo.DimmerDevice"),
            "folderId": .number(Double(folder)), "onState": .bool(on), "supportsOnState": .bool(true), "brightness": .number(on ? 100 : 0)]
        if plugin {
            fields["pluginId"] = .string(CompanionPlugin.pluginID)
            fields["deviceTypeId"] = .string("receiver")
        }
        return .object(fields)
    }

    private func patch(_ indigo: IndigoStore, _ id: Int, _ key: String, _ old: JSONValue, _ new: JSONValue) {
        indigo.receiveForTests(.object(["message": .string("patch"), "objectType": .string("indigo.Device"), "objectId": .number(Double(id)),
                                        "patch": .array([.array([.string("change"), .string(key), .array([old, new])])])]))
    }

    private func store() -> IndigoStore {
        let indigo = IndigoStore(settings: ServerSettings())
        indigo.loadForTests(devices: [device(1, "Lamp", folder: 10), device(2, "Receiver", folder: 10, plugin: true)], tags: [])
        return indigo
    }

    func testFoldersFollowEveryChange() {
        let indigo = store()
        XCTAssertEqual(RoomList.folders(indigo).map(\.activeCount), [0])
        let scans = indigo.folderScans
        _ = RoomList.folders(indigo)
        _ = RoomList.room(10, indigo)
        XCTAssertEqual(indigo.folderScans, scans, "nothing changed, so nothing is worked out again")
        patch(indigo, 1, "onState", .bool(false), .bool(true))
        XCTAssertEqual(RoomList.folders(indigo).map(\.activeCount), [1])
        patch(indigo, 1, "folderId", .number(10), .number(11))
        XCTAssertEqual(Set(RoomList.folders(indigo).map(\.id)), [10, 11])
        indigo.receiveForTests(.object(["message": .string("refresh"), "objectType": .string("indigo.Device.Folder"),
                                        "list": .array([.object(["id": .number(11), "name": .string("Den")])])]))
        XCTAssertEqual(RoomList.room(11, indigo)?.name, "Den")
    }

    func testANewNameIsShownEverywhere() {
        let indigo = store()
        addTeardownBlock { @MainActor in DeviceAliases.set([:]) }
        XCTAssertEqual(indigo.avDevices.map(\.name), ["Receiver"])
        DeviceAliases.set([2: "Denon"])
        indigo.namesChanged()
        XCTAssertEqual(indigo.avDevices.map(\.name), ["Denon"])
        patch(indigo, 2, "deviceTypeId", .string("receiver"), .string("other"))
        XCTAssertEqual(indigo.avDevices.count, 0)
    }

    /// Who only got the kept copy is still told when it changes.
    func testAReaderOfTheKeptCopyIsTold() {
        let indigo = store()
        _ = RoomList.folders(indigo)
        _ = indigo.avDevices
        for read in [{ _ = RoomList.folders(indigo) }, { _ = indigo.avDevices }] {
            let told = expectation(description: "told")
            withObservationTracking(read) { told.fulfill() }
            let now = indigo.devices[1]?.onState ?? false
            patch(indigo, 1, "onState", .bool(now), .bool(!now))
            wait(for: [told], timeout: 1)
            read()
        }
    }

    func testThePluginsStatusFollowsItsVariable() {
        let indigo = store()
        let plugin = CompanionPlugin(indigo: indigo)
        func publish(_ text: String?) {
            indigo.setForTests(.idle, variables: text.map { [.object(["id": .number(5), "name": .string(CompanionPlugin.changesVariable),
                                                                     "value": .string($0)])] } ?? [])
        }
        XCTAssertNil(plugin.status)
        publish(#"{"plugin":"0.26.0","versions":{"people":1}}"#)
        XCTAssertEqual(plugin.status?.versions["people"], 1)
        publish(#"{"plugin":"0.27.0","versions":{"people":2}}"#)
        XCTAssertEqual(plugin.status?.plugin, "0.27.0")
        XCTAssertEqual(plugin.status?.versions["people"], 2)
        publish("not readable")
        XCTAssertNil(plugin.status)
        publish(nil)
        XCTAssertNil(plugin.status)
    }

    func testNamesAndDatesReadTheSameTwice() {
        for _ in 1...2 {
            XCTAssertEqual(DeviceStyle.result(fromName: "Back Porch Lamp"), .porch)
            XCTAssertNil(DeviceStyle.result(fromName: "Pump"))
            XCTAssertEqual(DeviceStyle.safety(fromName: "Front Door"), .door)
            XCTAssertEqual(DeviceStyle.safety(fromName: "Front Door", model: "Door Lock"), .lock)
            XCTAssertNotNil(AlertsModel.date("2026-12-19T00:33:20.123"))
            XCTAssertNil(AlertsModel.date("never"))
        }
    }
}
