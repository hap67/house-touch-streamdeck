import XCTest
@testable import IndigoHomeCore

/// Devices of House Touch AV, the separate A/V plugin, are A/V equipment like the companion plugin's
/// (27 November 2026); other plugins' devices of the same type names are not.
final class AVPluginTests: XCTestCase {
    private func device(_ plugin: String, _ type: String) -> IndigoDevice {
        IndigoDevice(raw: .object(["id": .number(1), "name": .string("Den TV"), "class": .string("indigo.RelayDevice"),
                                   "pluginId": .string(plugin), "deviceTypeId": .string(type)]))
    }

    func testBothPluginsCount() {
        XCTAssertTrue(AVDevice.isAV(device(CompanionPlugin.pluginID, "tv")))
        XCTAssertTrue(AVDevice.isAV(device(CompanionPlugin.avPluginID, "tv")))
        XCTAssertTrue(AVDevice.isAV(device(CompanionPlugin.avPluginID, "receiver")))
        XCTAssertFalse(AVDevice.isAV(device("com.example.other", "tv")))
        XCTAssertFalse(AVDevice.isAV(device(CompanionPlugin.avPluginID, "shadeGroup")))
    }
}
