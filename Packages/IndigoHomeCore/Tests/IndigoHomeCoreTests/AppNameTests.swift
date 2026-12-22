import XCTest
@testable import IndigoHomeCore

/// The app was called Indigo Home until December 2026. Triggers that write a "Log Event" line typed with the old
/// name still raise alerts, beside the new ones. (The rest of the new name: Server/tests/test_app_name.py.)
final class AppNameTests: XCTestCase {
    func testLogTypesWithEitherNameRaiseAlerts() {
        for (type, level) in [("House Touch Alert", IndigoAlert.Level.warning), ("House Touch Critical", .critical),
                              ("Indigo Home Alert", .warning), ("Indigo Home Critical", .critical),
                              (" house touch alert ", .warning), ("INDIGO HOME CRITICAL", .critical)] {
            let event = IndigoLogEvent(id: 1, raw: .object(["typeStr": .string(type), "message": .string("The closet is hot")]))
            let alert = IndigoAlert(logEvent: event)
            XCTAssertEqual(alert?.level, level, type)
            XCTAssertEqual(alert?.title, "The closet is hot", type)
        }
    }

    /// The plugin's own log lines carry its name as their type, and aren't alerts.
    func testThePluginsOwnLinesAreNotAlerts() {
        for type in ["House Touch", "House Touch Error", "House Touch Network", "Indigo Home", "Indigo Home Error", "Alert", ""] {
            XCTAssertNil(IndigoAlert.Level(logType: type), type)
        }
    }
}
