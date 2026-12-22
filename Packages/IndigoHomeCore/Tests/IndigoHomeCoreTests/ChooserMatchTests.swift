import XCTest
@testable import IndigoHomeCore

/// A chooser's row matches what is typed as Find and Edit's search does: every word, against its name, Indigo's own
/// name and its folder (owner, build 88: "office" in Add Widget's device chooser).
final class ChooserMatchTests: XCTestCase {
    private let row = ["Desk Lamp", "Office Plug North", "Office"]

    func testTheFolderFindsEverythingInIt() {
        XCTAssertTrue(FindSearch.matches("office", in: row))
        XCTAssertFalse(FindSearch.matches("kitchen", in: row))
    }

    func testIndigosOwnNameUnderAnAlias() {
        XCTAssertTrue(FindSearch.matches("plug", in: row))
        XCTAssertTrue(FindSearch.matches("north", in: row))
    }

    func testEveryWordMustMatch() {
        XCTAssertTrue(FindSearch.matches("office lamp", in: row))
        XCTAssertFalse(FindSearch.matches("office fan", in: row))
    }

    func testPrefixesPluralsAndATypo() {
        XCTAssertTrue(FindSearch.matches("off", in: row))
        XCTAssertTrue(FindSearch.matches("lamps", in: row))
        XCTAssertTrue(FindSearch.matches("ofice", in: row))
        XCTAssertTrue(FindSearch.matches("  ", in: row))
    }
}
