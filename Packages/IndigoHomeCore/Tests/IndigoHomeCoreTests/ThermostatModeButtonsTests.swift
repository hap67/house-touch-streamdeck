import XCTest
@testable import IndigoHomeCore

/// The Thermostat widget's "Mode buttons" setting (`modes`): Show unless it says exactly "hide".
final class ThermostatModeButtonsTests: XCTestCase {
    private func widget(_ settings: [String: JSONValue]) -> ScreenWidget {
        ScreenWidget(type: "device", target: .number(1), x: 0, y: 0, w: 3, h: 2, settings: settings)
    }

    func testAWidgetWithoutTheKeyShowsItsModeButtons() {
        XCTAssertTrue(ThermostatModeButtons.shown(widget([:])))
    }

    func testShowAndHide() {
        XCTAssertTrue(ThermostatModeButtons.shown(widget(["modes": .string("show")])))
        XCTAssertFalse(ThermostatModeButtons.shown(widget(["modes": .string("hide")])))
    }

    func testAnUnknownValueShowsThem() {
        XCTAssertTrue(ThermostatModeButtons.shown(widget(["modes": .string("Hidden")])))
        XCTAssertTrue(ThermostatModeButtons.shown(widget(["modes": .bool(false)])))
        XCTAssertTrue(ThermostatModeButtons.shown(widget(["modes": .number(0)])))
    }

    /// Saved and read back, the setting survives, and a dashboard that never had it decodes as Show.
    func testTheSettingSurvivesADashboardFile() throws {
        var document = ScreenDocument(name: "Climate", symbol: "thermometer.medium")
        document.widgets = [widget(["modes": .string("hide")]), widget([:])]
        let back = try XCTUnwrap(ScreenDocument(data: try document.encoded()))
        XCTAssertFalse(ThermostatModeButtons.shown(back.widgets[0]))
        XCTAssertTrue(ThermostatModeButtons.shown(back.widgets[1]))
    }

    func testPlainWords() {
        XCTAssertEqual(ThermostatModeButtons.plainTarget("70°"), "Set to 70°")
        XCTAssertEqual(SetpointKind.heat.plainWord, "At least")
        XCTAssertEqual(SetpointKind.cool.plainWord, "At most")
        XCTAssertFalse(SetpointKind.heat.plainWord.contains("Heat"))
        XCTAssertFalse(SetpointKind.cool.plainWord.contains("Cool"))
    }
}
