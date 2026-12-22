import SwiftUI

// What an Indigo thermostat reports, read into types. Every thermostat in Indigo, whether from Indigo's own
// Z-Wave or Insteon support or from a plugin (Ecobee, Nest, Honeywell…), is an `indigo.ThermostatDevice`
// with the same fields, so one reader covers them all.
//
// Names and spellings are Indigo's (docs.indigodomo.com/2026.1, "ThermostatDevice" and the WebSocket
// message formats, read 17 November 2026): the device's `hvacMode`, `fanMode`, `heatSetpoint`,
// `coolSetpoint`, `temperatures`, `humidities`, `heatIsOn`, `coolIsOn`, `fanIsOn` and `supports…`
// properties, with the states behind them (`hvacOperationMode`, `hvacFanMode`, `setpointHeat`,
// `setpointCool`, `hvacHeaterIsOn`, `hvacCoolerIsOn`, `hvacFanIsOn`) read when a property is missing, and
// the plugin capability flags (`SupportsHeatSetpoint`…, `ShowCoolHeatEquipmentStateUI`) when the device
// dictionary carries its props. Anything else a plugin adds (an Ecobee's hold or comfort setting) stays in
// the raw dictionary and shows in About.

/// Indigo's `indigo.kHvacMode`.
public enum HvacMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case heat = "Heat"
    case cool = "Cool"
    case heatCool = "HeatCool"
    case programHeat = "ProgramHeat"
    case programCool = "ProgramCool"
    case programHeatCool = "ProgramHeatCool"

    public var id: String { rawValue }

    /// Reads "indigo.kHvacMode.HeatCool" (how Indigo sends its enumerations) or a bare "HeatCool".
    public init?(indigo text: String) {
        let bare = text.replacingOccurrences(of: "indigo.kHvacMode.", with: "")
            .replacingOccurrences(of: " ", with: "").lowercased()
        if let mode = Self.allCases.first(where: { $0.rawValue.lowercased() == bare }) {
            self = mode
        } else if bare == "auto" {
            self = .heatCool
        } else {
            return nil
        }
    }

    /// The value `indigo.thermostat.setHvacMode` takes.
    public var indigoValue: String { "indigo.kHvacMode.\(rawValue)" }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .heat: return "Heat"
        case .cool: return "Cool"
        case .heatCool: return "Auto"
        case .programHeat: return "Program Heat"
        case .programCool: return "Program Cool"
        case .programHeatCool: return "Program Auto"
        }
    }

    /// The shape beside the word, so the mode never rests on color alone.
    public var symbol: String {
        switch self {
        case .off: return "power"
        case .heat, .programHeat: return "flame"
        case .cool, .programCool: return "snowflake"
        case .heatCool, .programHeatCool: return "arrow.up.arrow.down"
        }
    }

    public var usesHeat: Bool { [.heat, .heatCool, .programHeat, .programHeatCool].contains(self) }
    public var usesCool: Bool { [.cool, .heatCool, .programCool, .programHeatCool].contains(self) }
    public var isProgram: Bool { [.programHeat, .programCool, .programHeatCool].contains(self) }
}

/// Indigo's `indigo.kFanMode`.
public enum FanMode: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case alwaysOn = "AlwaysOn"

    public var id: String { rawValue }

    public init?(indigo text: String) {
        let bare = text.replacingOccurrences(of: "indigo.kFanMode.", with: "")
            .replacingOccurrences(of: " ", with: "").lowercased()
        guard let mode = Self.allCases.first(where: { $0.rawValue.lowercased() == bare }) else { return nil }
        self = mode
    }

    /// The value `indigo.thermostat.setFanMode` takes.
    public var indigoValue: String { "indigo.kFanMode.\(rawValue)" }
    public var label: String { self == .auto ? "Auto" : "On" }
    public var symbol: String { self == .auto ? "fan" : "fan.fill" }
}

/// Degrees Fahrenheit or Celsius: how far one tap moves a setpoint, the gap kept between the heat and
/// cool targets in Auto, and the range a setpoint is held to.
public enum TemperatureUnit {
    case fahrenheit, celsius

    public var symbol: String { self == .fahrenheit ? "\u{00B0}F" : "\u{00B0}C" }
    public var step: Double { self == .fahrenheit ? 1 : 0.5 }
    /// Most thermostats refuse heat and cool targets closer than about 3 °F (1.5 °C) in Auto.
    public var minimumGap: Double { self == .fahrenheit ? 3 : 1.5 }
    public var range: ClosedRange<Double> { self == .fahrenheit ? 40...95 : 5...35 }
    public var spoken: String { self == .fahrenheit ? "degrees Fahrenheit" : "degrees Celsius" }

    /// A temperature as people read it: whole degrees in Fahrenheit, halves in Celsius.
    public func text(_ value: Double, degree: Bool = true) -> String {
        let shown = self == .fahrenheit
            ? "\(Int(clampedValue: value))"
            : value.formatted(.number.precision(.fractionLength(0...1)))
        return degree ? shown + "\u{00B0}" : shown
    }

    public func spokenText(_ value: Double) -> String { "\(text(value, degree: false)) degrees" }
}

/// What the system is doing right now.
public enum HvacActivity {
    case heating, cooling, fanOnly, idle, off
    /// The thermostat doesn't report its equipment (`ShowCoolHeatEquipmentStateUI` off): only its mode is known.
    case unknown(HvacMode?)

    public var word: String {
        switch self {
        case .heating: return "Heating"
        case .cooling: return "Cooling"
        case .fanOnly: return "Fan only"
        case .idle: return "Idle"
        case .off: return "Off"
        case .unknown(let mode): return mode.map { "\($0.label) mode" } ?? "Thermostat"
        }
    }

    /// A different shape for every state: a flame, a snowflake, a fan, a pause, a power sign.
    public var symbol: String {
        switch self {
        case .heating: return "flame.fill"
        case .cooling: return "snowflake"
        case .fanOnly: return "fan.fill"
        case .idle: return "pause.fill"
        case .off: return "power"
        case .unknown: return "thermometer.medium"
        }
    }

    /// Heating is warm amber, cooling and a running fan blue, idle and off neutral. Never green, and
    /// never red, which means a problem.
    public var tone: StateTone {
        switch self {
        case .heating: return .warm
        case .cooling, .fanOnly: return .on
        case .idle, .off, .unknown: return .off
        }
    }
}

public enum SetpointKind {
    case heat, cool

    public var word: String { self == .heat ? "Heat to" : "Cool to" }
    /// The same target in words that don't say Heat or Cool, for a Thermostat widget with its mode buttons
    /// hidden (owner, 18 December 2026: "Cool" and "Heat" read as "turn it on until I say stop"): in Auto the
    /// heat target is the least the room is kept at and the cool target the most.
    public var plainWord: String { self == .heat ? "At least" : "At most" }
    public var symbol: String { self == .heat ? "flame.fill" : "snowflake" }
    public var tone: StateTone { self == .heat ? .warm : .on }
}

/// One thermostat's state, read from its device dictionary.
public struct ThermostatInfo {
    public let device: IndigoDevice

    public init(_ device: IndigoDevice) { self.device = device }

    private var raw: JSONValue { device.raw }
    /// A plugin capability flag, when the dictionary carries the device's props.
    private func prop(_ key: String) -> Bool? {
        raw["pluginProps"]?[key]?.bool ?? raw["ownerProps"]?[key]?.bool
    }
    /// A property, or the state behind it when the property isn't in the dictionary.
    private func field(_ key: String, state: String) -> JSONValue? {
        raw[key] ?? device.state(state)
    }

    public var mode: HvacMode? { field("hvacMode", state: "hvacOperationMode")?.string.flatMap(HvacMode.init(indigo:)) }

    public var fanMode: FanMode? {
        if let mode = field("fanMode", state: "hvacFanMode")?.string.flatMap(FanMode.init(indigo:)) { return mode }
        if let always = device.state("hvacFanIsAlwaysOn")?.bool { return always ? .alwaysOn : .auto }
        return nil
    }

    public var heatSetpoint: Double? { field("heatSetpoint", state: "setpointHeat")?.double }
    public var coolSetpoint: Double? { field("coolSetpoint", state: "setpointCool")?.double }

    public func setpoint(_ kind: SetpointKind) -> Double? { kind == .heat ? heatSetpoint : coolSetpoint }

    /// Every temperature sensor's reading, the thermostat's own first.
    public var temperatures: [Double] {
        if let list = raw["temperatures"]?.array { return list.compactMap(\.double) }
        return (1...3).compactMap { device.state("temperatureInput\($0)")?.double }
    }
    public var humidities: [Double] {
        if let list = raw["humidities"]?.array { return list.compactMap(\.double) }
        return (1...3).compactMap { device.state("humidityInput\($0)")?.double }
    }
    public var temperature: Double? { temperatures.first }
    public var humidity: Double? { humidities.first }

    public var heaterIsOn: Bool { field("heatIsOn", state: "hvacHeaterIsOn")?.bool ?? false }
    public var coolerIsOn: Bool { field("coolIsOn", state: "hvacCoolerIsOn")?.bool ?? false }
    public var fanIsOn: Bool { field("fanIsOn", state: "hvacFanIsOn")?.bool ?? false }

    /// Whether the thermostat says what its equipment is doing. Indigo keeps `heatIsOn` and the rest at
    /// false for thermostats that don't, and says which do in `ShowCoolHeatEquipmentStateUI`.
    public var reportsEquipment: Bool {
        if let shown = prop("ShowCoolHeatEquipmentStateUI") { return shown }
        return ["heatIsOn", "coolIsOn", "fanIsOn"].contains { raw[$0] != nil }
            || ["hvacHeaterIsOn", "hvacCoolerIsOn", "hvacFanIsOn"].contains { device.state($0) != nil }
    }

    public var supportsHeat: Bool {
        raw["supportsHeatSetpoint"]?.bool ?? prop("SupportsHeatSetpoint") ?? (heatSetpoint != nil)
    }
    public var supportsCool: Bool {
        raw["supportsCoolSetpoint"]?.bool ?? prop("SupportsCoolSetpoint") ?? (coolSetpoint != nil)
    }
    public var supportsMode: Bool {
        raw["supportsHvacOperationMode"]?.bool ?? prop("SupportsHvacOperationMode") ?? (mode != nil)
    }
    public var supportsFan: Bool {
        raw["supportsHvacFanMode"]?.bool ?? prop("SupportsHvacFanMode") ?? (fanMode != nil)
    }

    /// The modes to offer: only what the thermostat can do, so a heat-only one never offers Cool. Program
    /// modes can't be told from the fields, so one shows only while the thermostat is in it.
    public var modes: [HvacMode] {
        guard supportsMode else { return [] }
        var list: [HvacMode] = [.off]
        if supportsHeat { list.append(.heat) }
        if supportsCool { list.append(.cool) }
        if supportsHeat && supportsCool { list.append(.heatCool) }
        if let mode, !list.contains(mode) { list.append(mode) }
        return list
    }

    /// The setpoints the current mode works to, heat first. A thermostat with no mode shows what it has.
    public var activeSetpoints: [SetpointKind] {
        var list: [SetpointKind] = []
        let mode = self.mode
        if supportsHeat, heatSetpoint != nil, mode?.usesHeat ?? true { list.append(.heat) }
        if supportsCool, coolSetpoint != nil, mode?.usesCool ?? true { list.append(.cool) }
        return list
    }

    /// The one setpoint a small control works: in Auto, the one nearer the temperature now.
    public var primarySetpoint: SetpointKind? {
        let list = activeSetpoints
        guard list.count > 1 else { return list.first }
        guard let now = temperature, let heat = heatSetpoint, let cool = coolSetpoint else { return .heat }
        return abs(now - heat) <= abs(cool - now) ? .heat : .cool
    }

    public var activity: HvacActivity {
        let mode = self.mode
        if heaterIsOn { return .heating }
        if coolerIsOn { return .cooling }
        if fanIsOn { return .fanOnly }
        if mode == .off { return .off }
        return reportsEquipment ? .idle : .unknown(mode)
    }

    /// °F or °C, from the words Indigo or the plugin shows with the values; failing that, from the numbers
    /// themselves (a room at 21 with a target of 20 is Celsius).
    public var unit: TemperatureUnit {
        var texts = [device.displayText]
        for key in ["temperatureInput1.ui", "setpointHeat.ui", "setpointCool.ui", "temperature.ui"] {
            if let text = device.state(key)?.string { texts.append(text) }
        }
        for text in texts {
            let upper = text.uppercased()
            if upper.contains("\u{00B0}C") || upper.hasSuffix(" C") { return .celsius }
            if upper.contains("\u{00B0}F") || upper.hasSuffix(" F") { return .fahrenheit }
        }
        let numbers = [temperature, heatSetpoint, coolSetpoint].compactMap { $0 }
        if !numbers.isEmpty, numbers.allSatisfy({ $0 < 40 }) { return .celsius }
        return .fahrenheit
    }

    /// The readout in a sentence, for a marker or a list: "71°, Heating".
    public var summary: String {
        let words = activity.word
        guard let temperature else { return words }
        return "\(unit.text(temperature)), \(words)"
    }
}

extension IndigoDevice {
    public var thermostat: ThermostatInfo { ThermostatInfo(self) }
}

extension DeviceFacts {
    /// A thermostat's color is what it is doing: warm while heating, blue while cooling or running its fan.
    public var thermostatTone: StateTone { device.thermostat.activity.tone }
}

// MARK: - Commands

extension IndigoStore {
    /// Changes the mode; a setpoint the new mode uses is left as the thermostat has it.
    public func setHvacMode(_ id: Int, _ mode: HvacMode) { setHvacMode(id, mode.indigoValue) }

    public func setFanMode(_ id: Int, _ mode: FanMode) { setFanMode(id, mode.indigoValue) }

    public func setSetpoint(_ id: Int, _ kind: SetpointKind, _ value: Double) {
        switch kind {
        case .heat: setHeatSetpoint(id, value)
        case .cool: setCoolSetpoint(id, value)
        }
    }
}

/// A heat and a cool target together, and the rule for moving one of them: both stay in the unit's range,
/// and when the mode works to both (Auto) cool stays at least the minimum gap above heat; moving one into
/// the gap pushes the other along. Steppers, the range slider and VoiceOver all go through it.
public struct SetpointPair: Equatable, Sendable {
    public var heat: Double?
    public var cool: Double?

    public init(heat: Double?, cool: Double?) {
        self.heat = heat
        self.cool = cool
    }

    public func value(_ kind: SetpointKind) -> Double? { kind == .heat ? heat : cool }

    /// The pair after one target is moved to `target`; `both` when the mode works to both targets.
    public func moving(_ kind: SetpointKind, to target: Double, unit: TemperatureUnit, both: Bool) -> SetpointPair {
        let range = unit.range
        var target = min(max(target, range.lowerBound), range.upperBound)
        var pair = self
        if both {
            // Keep the pair inside the range: a heat target can't rise so far that cool would leave it.
            if kind == .heat { target = min(target, range.upperBound - unit.minimumGap) }
            else { target = max(target, range.lowerBound + unit.minimumGap) }
        }
        if kind == .heat { pair.heat = target } else { pair.cool = target }
        guard both else { return pair }
        if kind == .heat, let cool = pair.cool, cool < target + unit.minimumGap {
            pair.cool = target + unit.minimumGap
        } else if kind == .cool, let heat = pair.heat, heat > target - unit.minimumGap {
            pair.heat = target - unit.minimumGap
        }
        return pair
    }

    /// The span a slider shows: the temperatures people set (55 to 85 °F, 13 to 29 °C), widened to take
    /// in targets outside it. The whole range (40 to 95 °F) would leave each degree too small to hit, and
    /// the two thumbs, 3 °F apart at the least, on top of each other.
    public static func track(_ unit: TemperatureUnit, including values: [Double]) -> ClosedRange<Double> {
        let usual: ClosedRange<Double> = unit == .fahrenheit ? 55...85 : 13...29
        let low = min(usual.lowerBound, values.min() ?? usual.lowerBound)
        let high = max(usual.upperBound, values.max() ?? usual.upperBound)
        return max(low, unit.range.lowerBound)...min(high, unit.range.upperBound)
    }

    /// A point along a slider's track as a target: on the unit's steps, inside the track.
    public static func target(at fraction: Double, on track: ClosedRange<Double>, unit: TemperatureUnit) -> Double {
        let raw = track.lowerBound + min(max(fraction, 0), 1) * (track.upperBound - track.lowerBound)
        return min(max((raw / unit.step).rounded() * unit.step, track.lowerBound), track.upperBound)
    }

    /// "Keep between 62–65°", "Heat to 62°", "Cool to 65°", or nil with no target.
    public func words(_ kinds: [SetpointKind], unit: TemperatureUnit) -> String? {
        if kinds.count == 2, let heat, let cool {
            return "Keep between \(unit.text(heat, degree: false))\u{2013}\(unit.text(cool))"
        }
        guard let kind = kinds.first, let value = value(kind) else { return nil }
        return "\(kind.word) \(unit.text(value))"
    }
}

/// Setpoint taps held back until the person pauses (0.8 seconds), then sent once: ten taps on + make one
/// Z-Wave command, not ten. The target shown follows the taps at once; after sending, the drafted value is
/// kept a few seconds so the number doesn't jump back while Indigo reports the change.
@MainActor
@Observable
public final class SetpointDrafts {
    public static let shared = SetpointDrafts()
    public static let pause: Duration = .milliseconds(800)
    private static let keepAfterSending: Duration = .seconds(4)

    private struct Key: Hashable {
        let device: Int
        let heat: Bool
    }

    private var drafts: [Key: Double] = [:]
    @ObservationIgnored private var tasks: [Key: Task<Void, Never>] = [:]

    private init() {}

    /// The target to show: the one being chosen, else what the thermostat reports.
    public func value(_ info: ThermostatInfo, _ kind: SetpointKind) -> Double? {
        drafts[Key(device: info.device.id, heat: kind == .heat)] ?? info.setpoint(kind)
    }

    /// Moves a setpoint by a number of steps (negative lowers it). In Auto the other target is pushed along
    /// when the two would come closer than the thermostat allows, so cool always stays above heat.
    public func nudge(_ info: ThermostatInfo, _ kind: SetpointKind, steps: Int, indigo: IndigoStore) {
        let unit = info.unit
        guard let current = value(info, kind) else { return }
        // Start from the nearest step, so 70.4 goes to 71 rather than 71.4.
        let base = (current / unit.step).rounded() * unit.step
        let target = min(max(base + Double(steps) * unit.step, unit.range.lowerBound), unit.range.upperBound)
        set(info, kind, target, indigo: indigo)
    }

    public func set(_ info: ThermostatInfo, _ kind: SetpointKind, _ target: Double, indigo: IndigoStore) {
        let before = pair(info)
        let after = before.moving(kind, to: target, unit: info.unit, both: info.activeSetpoints.count == 2)
        if let value = after.value(kind) { draft(info.device.id, kind, value, indigo: indigo) }
        let other: SetpointKind = kind == .heat ? .cool : .heat
        if let value = after.value(other), value != before.value(other) {
            draft(info.device.id, other, value, indigo: indigo)
        }
    }

    /// Both targets as shown now (drafts first).
    public func pair(_ info: ThermostatInfo) -> SetpointPair {
        SetpointPair(heat: value(info, .heat), cool: value(info, .cool))
    }

    private func draft(_ device: Int, _ kind: SetpointKind, _ value: Double, indigo: IndigoStore) {
        let key = Key(device: device, heat: kind == .heat)
        drafts[key] = value
        tasks[key]?.cancel()
        tasks[key] = Task { [weak self, weak indigo] in
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled, let indigo else { return }
            indigo.setSetpoint(device, kind, value)
            try? await Task.sleep(for: Self.keepAfterSending)
            guard !Task.isCancelled, let self else { return }
            self.drafts[key] = nil
            self.tasks[key] = nil
        }
    }
}

// MARK: - Practice mode and the demo house

public enum ThermostatPractice {
    /// After a faked change, what the equipment would do: heat below the heat target, cool above the cool
    /// target, otherwise idle (with the fan running when it is set to always on).
    public static func settle(_ raw: inout JSONValue) {
        let info = ThermostatInfo(IndigoDevice(raw: raw))
        guard info.reportsEquipment else { return }
        let now = info.temperature
        let mode = info.mode
        var heat = false, cool = false
        if let now, let mode {
            if mode.usesHeat, let target = info.heatSetpoint, now < target { heat = true }
            if mode.usesCool, let target = info.coolSetpoint, now > target { cool = true }
        }
        let fan = cool || heat || info.fanMode == .alwaysOn
        raw["heatIsOn"] = .bool(heat)
        raw["coolIsOn"] = .bool(cool)
        raw["fanIsOn"] = .bool(fan)
        if raw["states"] != nil {
            raw["states"]?["hvacHeaterIsOn"] = .bool(heat)
            raw["states"]?["hvacCoolerIsOn"] = .bool(cool)
            raw["states"]?["hvacFanIsOn"] = .bool(fan)
        }
    }
}

/// The Thermostat widget's "Mode buttons" setting (owner, 18 December 2026: his wife read "Cool" and "Heat"
/// as "turn it on until I say stop"). Stored as `modes`: "hide" leaves the mode buttons off the widget at
/// every size, and its words say "Set to 70°" instead of "Heat to 70°"; "show", a missing key or any other
/// value shows them as before. Older builds don't know the key and simply show them. The device's own page
/// keeps its modes.
public enum ThermostatModeButtons {
    public static let key = "modes"
    public static let show = "show"
    public static let hide = "hide"

    /// Whether the widget shows its mode buttons.
    public static func shown(_ widget: ScreenWidget) -> Bool {
        widget.settings[key]?.string != hide
    }

    /// A widget's one target in plain words: "Set to 70°".
    public static func plainTarget(_ text: String) -> String { "Set to \(text)" }
}
