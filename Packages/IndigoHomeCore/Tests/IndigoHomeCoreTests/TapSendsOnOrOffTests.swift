import XCTest
@testable import IndigoHomeCore

/// A tap sends Turn On or Turn Off from the state shown, never Indigo's toggle (owner, 18 December 2026: a Virtual
/// On/Off Device without "Supports Toggle" ignored every tap, logging "toggle ignored").
@MainActor
final class TapSendsOnOrOffTests: XCTestCase {
    private func device(_ id: Int, _ cls: String, on: Bool?, name: String) -> JSONValue {
        var d: [String: JSONValue] = ["id": .number(Double(id)), "name": .string(name), "class": .string("indigo.\(cls)"),
                                      "folderId": .number(0), "enabled": .bool(true)]
        if let on { d["onState"] = .bool(on); d["supportsOnState"] = .bool(true) } else { d["supportsOnState"] = .bool(true) }
        return .object(d)
    }

    func testOnSendsOffAndOffOrUnknownSendsOn() {
        let indigo = IndigoStore(settings: ServerSettings())
        indigo.loadForTests(devices: [
            device(1, "RelayDevice", on: true, name: "Guest Mode Status"),
            device(2, "RelayDevice", on: false, name: "Porch Lamp"),
            device(3, "RelayDevice", on: nil, name: "Unknown Relay"),
            device(4, "DimmerDevice", on: true, name: "Den Lamp"),
        ], tags: [], demo: false)
        indigo.setForTests(.connected(.local))
        var sent: [String] = []
        indigo.commandForTests = { message, id in sent.append("\(message) \(id)"); return true }
        let layout = LayoutStore()
        for id in [1, 2, 3, 4] {
            indigo.toggle(DeviceFacts.make(id, indigo: indigo, layout: layout)!)
        }
        XCTAssertEqual(sent, ["indigo.device.turnOff 1", "indigo.device.turnOn 2", "indigo.device.turnOn 3", "indigo.device.turnOff 4"])
        XCTAssertFalse(sent.contains { $0.contains("toggle") })
    }
}
