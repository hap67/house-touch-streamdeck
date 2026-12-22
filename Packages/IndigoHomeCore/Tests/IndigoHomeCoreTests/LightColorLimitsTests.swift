import XCTest
@testable import IndigoHomeCore

/// A huge reported white temperature is held to what a light can be, instead of crashing `Int(_:)`.
final class LightColorLimitsTests: XCTestCase {
    private func light(kelvin: Double, max: Double? = nil) -> IndigoDevice {
        var raw: [String: JSONValue] = [
            "id": .number(1), "name": .string("Lamp"), "class": .string("indigo.DimmerDevice"),
            "onState": .bool(true), "brightness": .number(80),
            "supportsWhiteTemperature": .bool(true), "whiteTemperature": .number(kelvin),
        ]
        if let max { raw["pluginProps"] = .object(["WhiteTemperatureMax": .number(max)]) }
        return IndigoDevice(raw: .object(raw))
    }

    func testHugeKelvinIsHeldToTheLimits() {
        let device = light(kelvin: 1e20, max: 1e25)
        XCTAssertEqual(device.colorLevel("whiteTemperature"), 40000)
        XCTAssertEqual(device.lightColor?.name, "White, 40000 K")
        XCTAssertLessThanOrEqual(device.whiteTemperatureRange.upperBound, 40000)
        XCTAssertEqual(LightColor(kelvin: 1e30).name, "White, 1000000000000000 K")
    }

    func testRealKelvinIsUnchanged() {
        XCTAssertEqual(light(kelvin: 3100).colorLevel("whiteTemperature"), 3100)
        XCTAssertEqual(light(kelvin: 3100).lightColor?.name, "White, 3100 K")
        XCTAssertEqual(light(kelvin: 3100).whiteTemperatureRange, 2000...6500)
    }
}
