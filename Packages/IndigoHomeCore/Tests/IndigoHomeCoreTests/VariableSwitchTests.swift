import XCTest
@testable import IndigoHomeCore

final class VariableSwitchTests: XCTestCase {
    func testTrueFalseWordsInAnyCapitals() {
        for word in ["true", "True", "TRUE", "on", "On", "yes", "YES", "1", " true "] { XCTAssertEqual(VariableSwitch.isOn(word), true, word) }
        for word in ["false", "False", "OFF", "no", "No", "0"] { XCTAssertEqual(VariableSwitch.isOn(word), false, word) }
        for word in ["", "Home", "45", "mixed", "2", "truely"] { XCTAssertNil(VariableSwitch.isOn(word), word) }
    }

    func testTheOtherValueKeepsTheWordStyle() {
        XCTAssertEqual(VariableSwitch.flipped("true"), "false")
        XCTAssertEqual(VariableSwitch.flipped("False"), "True")
        XCTAssertEqual(VariableSwitch.flipped("TRUE"), "FALSE")
        XCTAssertEqual(VariableSwitch.flipped("on"), "off")
        XCTAssertEqual(VariableSwitch.flipped("OFF"), "ON")
        XCTAssertEqual(VariableSwitch.flipped("Yes"), "No")
        XCTAssertEqual(VariableSwitch.flipped("no"), "yes")
        XCTAssertEqual(VariableSwitch.flipped("1"), "0")
        XCTAssertEqual(VariableSwitch.flipped("0"), "1")
        XCTAssertNil(VariableSwitch.flipped("Home"))
    }

    func testSettingOnOrOff() {
        XCTAssertEqual(VariableSwitch.value(true, like: "false"), "true")
        XCTAssertEqual(VariableSwitch.value(true, like: "True"), "True")
        XCTAssertEqual(VariableSwitch.value(false, like: "ON"), "OFF")
        XCTAssertNil(VariableSwitch.value(true, like: "Home"))
    }

    func testTheAppsOwnVariables() {
        XCTAssertTrue(VariableSwitch.isAppVariable("floorplan_layout"))
        XCTAssertTrue(VariableSwitch.isAppVariable("indigo_home_changes"))
        XCTAssertFalse(VariableSwitch.isAppVariable("guestMode"))
    }
}
