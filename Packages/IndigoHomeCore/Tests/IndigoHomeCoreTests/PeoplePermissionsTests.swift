import XCTest
@testable import IndigoHomeCore

/// Round 1 review of People: the plugin's growing pauses in words, the household's "the Indigo Mac checks
/// permissions" flag read from the plugin and kept in the cache, and the web requests that carry who is
/// asking.
final class PeoplePermissionsTests: XCTestCase {
    func testPausesInWords() {
        XCTAssertEqual(CompanionPlugin.waitWords(1), "1 second")
        XCTAssertEqual(CompanionPlugin.waitWords(60), "60 seconds")
        XCTAssertEqual(CompanionPlugin.waitWords(300), "5 minutes")
        XCTAssertEqual(CompanionPlugin.waitWords(1800), "30 minutes")
        XCTAssertEqual(CompanionPlugin.waitWords(7200), "2 hours")
        XCTAssertEqual(CompanionPlugin.waitWords(7140), "119 minutes")
    }

    func testEnforcePermissionsIsReadAndKept() throws {
        let json = #"{"version": 3, "adminPinSet": true, "owner": null, "profiles": [], "devices": [], "enforcePermissions": true}"#
        let copy = try JSONDecoder().decode(PeopleCopy.self, from: Data(json.utf8))
        XCTAssertTrue(copy.enforcePermissions)
        let again = try JSONDecoder().decode(PeopleCopy.self, from: JSONEncoder().encode(copy))
        XCTAssertTrue(again.enforcePermissions)
        // An older plugin sends nothing: the Indigo Mac checks nothing.
        let older = try JSONDecoder().decode(PeopleCopy.self, from: Data(#"{"version": 1, "adminPinSet": false}"#.utf8))
        XCTAssertFalse(older.enforcePermissions)
    }

    func testChangingRequestsCarryWhoIsAsking() {
        for action in ["layout_save", "doc_save", "doc_delete", "image_save", "image_delete", "stylize", "shade_group",
                       "schedule_skip", "av_command", "activity_run", "system_volume", "ir_power", "ir_believe",
                       "av_add", "av_settings_save", "atv_pair", "ir_learn", "ir_test"] {
            XCTAssertTrue(CompanionPlugin.checkedActions.contains(action), action)
        }
        XCTAssertFalse(CompanionPlugin.checkedActions.contains("people_save"))
        XCTAssertFalse(CompanionPlugin.checkedActions.contains("alerts"))
    }
}
