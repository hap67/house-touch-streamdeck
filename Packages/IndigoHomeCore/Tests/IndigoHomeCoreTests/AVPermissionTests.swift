import XCTest
@testable import IndigoHomeCore

/// Only A/V equipment needs the A/V permission: the companion plugin's other devices (Panic Lights, owner,
/// 17 December 2026) are tapped like any on/off device.
@MainActor
final class AVPermissionTests: XCTestCase {
    func testOnlyAVTypesNeedTheAVPermission() {
        let indigo = IndigoStore(settings: ServerSettings())
        func device(_ id: Int, _ name: String, _ type: String) -> JSONValue {
            .object(["id": .number(Double(id)), "name": .string(name), "class": .string("indigo.RelayDevice"),
                     "folderId": .number(0), "enabled": .bool(true), "errorState": .string(""), "onState": .bool(false),
                     "pluginId": .string(CompanionPlugin.pluginID), "deviceTypeId": .string(type)])
        }
        indigo.loadDemo(devices: [device(1, "Den Receiver", "receiver"), device(2, "Panic Everything", "panicLights")],
                        variables: [], actions: [], deviceFolders: [:], log: [])
        let layout = LayoutStore(demo: true)
        let receiver = DeviceFacts.make(1, indigo: indigo, layout: layout)
        let panic = DeviceFacts.make(2, indigo: indigo, layout: layout)
        XCTAssertEqual(receiver.flatMap { OperateRules.permission(for: $0) }, .operateAV)
        XCTAssertNotNil(panic)
        XCTAssertNil(panic.flatMap { OperateRules.permission(for: $0) })
    }
}
