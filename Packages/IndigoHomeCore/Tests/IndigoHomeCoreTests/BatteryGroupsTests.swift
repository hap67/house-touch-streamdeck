import XCTest
@testable import IndigoHomeCore

final class BatteryGroupsTests: XCTestCase {
    func testAGroupComesFromTheChoiceThenTheKindThenTheModel() {
        XCTAssertEqual(BatteryGroups.group(chosen: "Weather Stations", style: .shade, model: "X"), "Weather Stations")
        XCTAssertEqual(BatteryGroups.group(chosen: nil, style: .blind, model: "CRZB"), "Shades and Blinds")
        XCTAssertEqual(BatteryGroups.group(chosen: nil, style: .temperature, model: "Protect Sensor"), "Protect Sensor")
        XCTAssertEqual(BatteryGroups.group(chosen: "", style: .generic, model: "  "), BatteryGroups.other)
    }

    func testTheGroupWithTheLowestBatteryComesFirst() {
        let arranged = BatteryGroups.arrange([
            (group: "Shades and Blinds", level: 80, id: 1, name: "Kitchen"),
            (group: "Protect Sensor", level: 9, id: 2, name: "Back Door"),
            (group: "Shades and Blinds", level: 30, id: 3, name: "Foyer"),
            (group: "Protect Sensor", level: 95, id: 4, name: "Garage"),
        ])
        XCTAssertEqual(arranged.map(\.name), ["Protect Sensor", "Shades and Blinds"])
        XCTAssertEqual(arranged[1].ids, [3, 1], "lowest first within a group")
    }
}
