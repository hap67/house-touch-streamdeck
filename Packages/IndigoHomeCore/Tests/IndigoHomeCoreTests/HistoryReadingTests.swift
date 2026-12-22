import XCTest
@testable import IndigoHomeCore

/// Graph history: the plugin's `history` reply with and without `since`, and the reading keys.
final class HistoryReadingTests: XCTestCase {
    private func device(_ fields: [String: JSONValue]) -> IndigoDevice {
        var raw: [String: JSONValue] = ["id": .number(7), "name": .string("Thing")]
        raw.merge(fields) { _, new in new }
        return IndigoDevice(raw: .object(raw))
    }

    func testSinceIsRead() throws {
        let data = Data(#"{"start": 100, "end": 200, "since": 50, "points": [[100, 1.5], [200, 2]]}"#.utf8)
        let history = try CompanionPlugin.History.decode(data)
        XCTAssertEqual(history.since, 50)
        XCTAssertEqual(history.points.map(\.value), [1.5, 2])
    }

    func testAnOlderPluginWithoutSinceStillDecodes() throws {
        let data = Data(#"{"start": 100, "end": 200, "points": [[150, NaN], [200, 3]]}"#.utf8)
        let history = try CompanionPlugin.History.decode(data)
        XCTAssertNil(history.since)
        XCTAssertEqual(history.points.map(\.value), [3])        // the NaN is left out
    }

    func testNothingRecordedYetIsNull() throws {
        let data = Data(#"{"start": 100, "end": 200, "since": null, "points": []}"#.utf8)
        XCTAssertNil(try CompanionPlugin.History.decode(data).since)
    }

    func testReadingKeysMatchThePlugin() {
        XCTAssertEqual(HistoryReading.allCases.map(\.rawValue), ["", "humidity", "power", "level", "battery", "var"])
        XCTAssertEqual(HistoryReading(setting: nil), .main)
        XCTAssertEqual(HistoryReading(setting: "humidity"), .humidity)
        XCTAssertEqual(HistoryReading(setting: "var"), .variable)
        XCTAssertEqual(HistoryReading(setting: "colour"), .main)     // from a newer build: the main reading
    }

    func testAvailableReadings() {
        let thermostat = device(["class": .string("indigo.ThermostatDevice"), "temperatures": .array([.number(68)]),
                                 "humidities": .array([.number(38)]), "batteryLevel": .number(90)])
        XCTAssertEqual(HistoryReading.available(for: thermostat), [.main, .humidity, .battery])
        XCTAssertEqual(HistoryReading.mainUnit(of: thermostat), "\u{00B0}")
        let plug = device(["energyCurLevel": .number(142), "onState": .bool(true)])
        XCTAssertEqual(HistoryReading.available(for: plug), [.power])
        XCTAssertEqual(HistoryReading.power.value(of: plug), 142)
        let shade = device(["class": .string("indigo.DimmerDevice"), "brightness": .number(40)])
        XCTAssertEqual(HistoryReading.available(for: shade), [.level])
        let multi = device(["sensorValue": .number(71), "displayStateValUi": .string("71 \u{00B0}F"),
                            "states": .object(["humidityInput1": .number(55)])])
        XCTAssertEqual(HistoryReading.available(for: multi), [.main, .humidity])
        XCTAssertEqual(HistoryReading.humidity.value(of: multi), 55)
        XCTAssertEqual(HistoryReading.mainUnit(of: multi), "\u{00B0}")
        XCTAssertEqual(HistoryReading.available(for: device(["onState": .bool(false)])), [])
        XCTAssertEqual(HistoryReading.power.unit, "W")
        XCTAssertEqual(HistoryReading.level.unit, "%")
    }

    func testVariableNumbers() {
        XCTAssertEqual(HistoryReading.number(" 21.5 "), 21.5)
        XCTAssertNil(HistoryReading.number("open"))
        XCTAssertNil(HistoryReading.number(""))
        XCTAssertNil(HistoryReading.number("nan"))
        XCTAssertNil(HistoryReading.number("inf"))
    }

    func testPluginVersions() {
        XCTAssertFalse(HistoryReading.pluginRecordsAll(nil))
        XCTAssertFalse(HistoryReading.pluginRecordsAll("0.14.2"))
        XCTAssertFalse(HistoryReading.pluginRecordsAll("0.9.9"))
        XCTAssertTrue(HistoryReading.pluginRecordsAll("0.14.3"))
        XCTAssertTrue(HistoryReading.pluginRecordsAll("0.15"))
        XCTAssertTrue(HistoryReading.pluginRecordsAll("1.0.0"))
    }
}
