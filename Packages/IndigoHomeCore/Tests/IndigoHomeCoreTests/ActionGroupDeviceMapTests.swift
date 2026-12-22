import XCTest
@testable import IndigoHomeCore

/// The plugin's action group device map can't trap on two keys that read as the same number.
final class ActionGroupDeviceMapTests: XCTestCase {
    func testDuplicateKeysDoNotTrap() {
        let map = CompanionPlugin.actionGroupDeviceMap(["1": [5], "01": [5], "+1": [5], "2": [7, 8], "x": [9]])
        XCTAssertEqual(map, [1: [5], 2: [7, 8]])
    }
}
