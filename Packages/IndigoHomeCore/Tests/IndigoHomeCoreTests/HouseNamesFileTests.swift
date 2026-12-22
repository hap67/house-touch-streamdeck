import XCTest
@testable import IndigoHomeCore

/// The shared names document: read leniently, fields this build doesn't know kept, unreadable copies refused.
final class HouseNamesFileTests: XCTestCase {
    private func read(_ json: String) -> HouseNames.File? { HouseNames.File(data: Data(json.utf8)) }

    func testMissingListsAndBadEntriesLoseOnlyThemselves() throws {
        let file = try XCTUnwrap(read(#"{"notRooms":[1, "x", 2.5, 3], "aliases":{"1":null,"2":"Tree"}, "hiddenVariables":["x"]}"#))
        XCTAssertEqual(file.notRooms, [1, 3])
        XCTAssertEqual(file.aliases, ["2": "Tree"])
        XCTAssertEqual(file.hiddenVariables, [])
        let bare = try XCTUnwrap(read(#"{"notRooms":[1]}"#))
        XCTAssertEqual(bare.aliases, [:])
        XCTAssertEqual(bare.notRooms, [1])
    }

    func testUnknownFieldsSurviveAndKnownOnesAreWrittenAsBefore() throws {
        let json = #"{"aliases":{"7":"Lamp"},"notRooms":[4],"tvVolume":[9],"kinds":{"5":"shade"},"future":{"a":[1,2]}}"#
        let file = try XCTUnwrap(read(json))
        XCTAssertEqual(file.extra["future"], .object(["a": .array([.number(1), .number(2)])]))
        let back = try JSONSerialization.jsonObject(with: JSONEncoder().encode(file)) as? NSDictionary
        let original = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary
        XCTAssertEqual(back, original)
    }

    func testNotAnObjectIsRefused() {
        XCTAssertNil(read("[1, 2]"))
        XCTAssertNil(read("\"names\""))
    }
}
