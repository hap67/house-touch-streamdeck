import Foundation

/// Which of a device's readings a graph shows, as the plugin records them (`history.py`, reading keys).
/// The raw values are what the plugin stores and the graph widget saves (setting `reading`): "" is the
/// main reading (a sensor's value, a thermostat's temperature), "var" a numeric Indigo variable.
public enum HistoryReading: String, CaseIterable, Sendable {
    case main = ""
    case humidity
    case power
    case level
    case battery
    case variable = "var"

    /// How often the plugin takes readings, and how long it keeps them (`history.py`).
    public static let sampleMinutes = 5
    public static let keepDays = 35

    /// The words in the Graph widget's "Reading" choice.
    public var words: String {
        switch self {
        case .main: return "Automatic"
        case .humidity: return "Humidity"
        case .power: return "Power"
        case .level: return "Level"
        case .battery: return "Battery"
        case .variable: return "Variable\u{2019}s value"
        }
    }

    /// The unit shown after numbers on the scale; nil for the main reading and variables, whose unit
    /// isn't known (a temperature's degree sign comes from `mainUnit`).
    public var unit: String? {
        switch self {
        case .humidity, .level, .battery: return "%"
        case .power: return "W"
        case .main, .variable: return nil
        }
    }

    /// A saved setting's reading; anything this build doesn't know is the main reading.
    public init(setting: String?) {
        self = setting.flatMap(HistoryReading.init(rawValue:)) ?? .main
    }

    /// This reading's value right now, or nil when the device doesn't report it. Mirrors the plugin's
    /// `readings_of`, so a reading listed here is one the plugin records.
    public func value(of device: IndigoDevice) -> Double? {
        let value: Double?
        switch self {
        case .main: value = device.sensorValue ?? device.temperature
        case .humidity: value = device.humidity ?? device.state("humidityInput1")?.double
        case .power: value = device.watts
        case .level: value = device.brightness.map(Double.init)
        case .battery: value = device.batteryLevel.map(Double.init)
        case .variable: value = nil
        }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    /// The readings a device can be graphed by, main first; empty when it reports no number at all.
    public static func available(for device: IndigoDevice) -> [HistoryReading] {
        allCases.filter { $0 != .variable && $0.value(of: device) != nil }
    }

    /// The unit of a device's main reading, when it can be told: a thermostat's temperature, or a sensor
    /// whose shown value ends in a unit ("73.7 °F", "38%", "12 W").
    public static func mainUnit(of device: IndigoDevice) -> String? {
        if device.sensorValue == nil, device.temperature != nil { return "\u{00B0}" }
        let shown = device.displayText.trimmingCharacters(in: .whitespaces)
        if shown.hasSuffix("\u{00B0}F") || shown.hasSuffix("\u{00B0}C") || shown.hasSuffix("\u{00B0}") { return "\u{00B0}" }
        if shown.hasSuffix("%") { return "%" }
        if shown.hasSuffix(" W") { return "W" }
        return nil
    }

    /// A variable's value as a number, when it is one; mirrors the plugin's `variable_reading`.
    public static func number(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite else { return nil }
        return value
    }

    /// True for a plugin version that records every reading and variables, and says `since`: 0.14.3 and later.
    public static func pluginRecordsAll(_ version: String?) -> Bool {
        guard let version else { return false }
        let parts = version.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let have = parts + Array(repeating: 0, count: max(0, 3 - parts.count))
        return have.lexicographicallyPrecedes([0, 14, 3]) == false
    }
}

extension CompanionPlugin {
    /// Whether the plugin records humidity, power, level, battery and variables (0.14.3 and later).
    public var recordsAllReadings: Bool { HistoryReading.pluginRecordsAll(status?.plugin) }
}
