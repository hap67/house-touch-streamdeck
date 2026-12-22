import Foundation
import SwiftUI

/// Images for many states (owner, 18 November 2026): a plan item or a dashboard device widget can show a
/// different icon for each range or value of one of its device's states, instead of only on and off.
/// "Brightness 0 to 5" shows one icon, "5 to 10" another, and so on, up to 20 rules; "Running: Heating"
/// can show a flame. The first rule that matches wins; when none does, `otherwise` applies, or the usual
/// icon when it isn't set. What a tap does never changes.
///
/// Stored as one JSON object, on a plan item (`Placement.stateImages`) and in a widget's settings
/// (`settings["stateImages"]`):
///
///     { "rules": [
///         { "id": "…", "state": "brightness", "test": "range", "from": 0, "to": 5,
///           "symbol": "lightbulb", "tint": "gray" },
///         { "id": "…", "state": "hvacActivity", "test": "equals", "text": "Heating",
///           "symbol": "flame.fill", "tint": "orange", "name": "Heating" },
///         { "id": "…", "test": "on", "symbol": "lightbulb.fill", "tint": "yellow", "opacity": 0.6 } ],
///       "otherwise": { "symbol": "questionmark.circle", "tint": "gray" } }
///
/// `state` is a reading key as the Device widget's "Shows" list stores it (`brightness`, `temperature`,
/// `hvacActivity`, `states.<name>`…). `symbol` is an icon library name (an SF Symbol or one of the app's
/// own `ih.*`); missing or empty keeps the usual icon. `tint` is a palette color (never green); missing
/// keeps the usual colors. Decoding is lenient: a rule this build can't read is dropped, a test it doesn't
/// know never matches but is written back as it came.
public struct StateImageSet: Codable, Equatable {
    /// At most this many rules (20 steps of 5% on a 0 to 100 level).
    public static let maxRules = 20

    public var rules: [StateImageRule] = []
    /// What to show when no rule matches; nil keeps the usual icon.
    public var otherwise: StateImageLook? = nil

    public init(rules: [StateImageRule] = [], otherwise: StateImageLook? = nil) {
        self.rules = Array(rules.prefix(Self.maxRules))
        self.otherwise = otherwise
    }

    private enum CodingKeys: String, CodingKey { case rules, otherwise }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let entries = (try? c.decodeIfPresent([Lenient<StateImageRule>].self, forKey: .rules)) ?? []
        rules = Array(entries.compactMap(\.value).prefix(Self.maxRules))
        otherwise = try? c.decodeIfPresent(StateImageLook.self, forKey: .otherwise)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rules, forKey: .rules)
        try c.encodeIfPresent(otherwise, forKey: .otherwise)
    }

    /// Nothing set: the item shows its usual icon.
    public var isEmpty: Bool { rules.isEmpty && otherwise == nil }

    /// What to show for this device now: the first matching rule, else `otherwise`, else nil.
    public func choice(for device: IndigoDevice) -> StateImageChoice? {
        if let rule = rules.first(where: { $0.matches(device) }) {
            return StateImageChoice(look: rule.look, name: rule.spokenName)
        }
        return otherwise.map { StateImageChoice(look: $0, name: nil) }
    }

    // MARK: JSON in a widget's settings

    /// Read from a widget setting (or any JSON value); nil when missing, damaged or empty.
    public init?(json: JSONValue?) {
        guard let json, json.object != nil,
              let data = try? JSONEncoder().encode(json),
              let set = try? JSONDecoder().decode(StateImageSet.self, from: data),
              !set.isEmpty else { return nil }
        self = set
    }

    /// As a JSON value for a widget setting.
    public var json: JSONValue {
        guard let data = try? JSONEncoder().encode(self),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .object([:]) }
        return value
    }

    // MARK: Make Steps

    /// Even steps over a numeric state: `from` to `to` in `step`s, each a range rule ("0 to 5", "5 to 10"…;
    /// a value on a boundary takes the first, lower range, because the first match wins). The last step
    /// ends exactly at `to`. Nil when the numbers make no steps or more than `maxRules`.
    ///
    /// `look(i, n)` gives step `i` of `n` its icon (a growing symbol, or one symbol getting brighter).
    public static func steps(state: String, from: Double, to: Double, step: Double,
                             look: (Int, Int) -> StateImageLook) -> [StateImageRule]? {
        guard from.isFinite, to.isFinite, step.isFinite, step > 0, to > from else { return nil }
        let count = stepCount(from: from, to: to, step: step)
        guard count >= 1, count <= maxRules else { return nil }
        return (0..<count).map { i in
            let low = from + Double(i) * step
            let high = i == count - 1 ? to : from + Double(i + 1) * step
            return StateImageRule(state: state, test: .range, from: low, to: high, look: look(i, count))
        }
    }

    /// How many steps `steps` would make (any number; more than `maxRules` is refused there).
    public static func stepCount(from: Double, to: Double, step: Double) -> Int {
        guard from.isFinite, to.isFinite, step.isFinite, step > 0, to > from else { return 0 }
        let exact = (to - from) / step
        guard exact < 10_000 else { return 10_000 }
        // 0 to 100 in 5s is 20, not 21: a sliver left by rounding doesn't make a step of its own.
        return max(1, Int((exact - 1e-9).rounded(.up)))
    }
}

/// What one rule shows: an icon, a color and how strongly the icon is drawn.
public struct StateImageLook: Codable, Equatable {
    /// An icon library name; nil or empty keeps the usual icon.
    public var symbol: String?
    /// A palette color; nil keeps the usual colors.
    public var tint: StateImageTint?
    /// The icon's opacity, 0.15 to 1 (one symbol getting brighter step by step); nil is 1.
    public var opacity: Double?

    public init(symbol: String? = nil, tint: StateImageTint? = nil, opacity: Double? = nil) {
        self.symbol = symbol
        self.tint = tint
        self.opacity = opacity
    }

    private enum CodingKeys: String, CodingKey { case symbol, tint, opacity }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        symbol = try? c.decodeIfPresent(String.self, forKey: .symbol)
        tint = try? c.decodeIfPresent(StateImageTint.self, forKey: .tint)
        opacity = try? c.decodeIfPresent(Double.self, forKey: .opacity)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let symbol, !symbol.isEmpty { try c.encode(symbol, forKey: .symbol) }
        try c.encodeIfPresent(tint, forKey: .tint)
        if let opacity, opacity.isFinite, opacity < 1 { try c.encode(opacity, forKey: .opacity) }
    }

    /// The symbol to draw, when one is chosen.
    public var shownSymbol: String? { symbol.flatMap { $0.isEmpty ? nil : $0 } }
    /// The opacity to draw with, held to 0.15 to 1 so an icon never vanishes.
    public var shownOpacity: Double {
        guard let opacity, opacity.isFinite else { return 1 }
        return min(max(opacity, 0.15), 1)
    }
}

/// The app's state colors, the only tints a state image can have. Never green (the owner is color-blind,
/// and red next to green is the one pair to avoid).
public enum StateImageTint: String, Codable, CaseIterable, Identifiable {
    case yellow, blue, gray, red, orange

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .yellow: return "Yellow (lit)"
        case .blue: return "Blue (on, open)"
        case .gray: return "Gray (off)"
        case .red: return "Red (problem)"
        case .orange: return "Orange (heating)"
        }
    }
    public var tone: StateTone {
        switch self {
        case .yellow: return .lit
        case .blue: return .on
        case .gray: return .off
        case .red: return .problem
        case .orange: return .warm
        }
    }
}

/// One rule: which state, the test, and what to show when it passes.
public struct StateImageRule: Codable, Equatable, Identifiable {
    public enum Test: String, CaseIterable, Identifiable {
        /// A number from `from` to `to`, both included.
        case range
        /// The state's value is `text` (ignoring case and spaces at the ends).
        case equals
        /// The device is on (Indigo's on state).
        case on
        /// The device is off.
        case off

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .range: return "Number from \u{2026} to \u{2026}"
            case .equals: return "Value is"
            case .on: return "Device is on"
            case .off: return "Device is off"
            }
        }
    }

    public var id = UUID()
    /// A reading key (see `StateImageSet`); unused by on and off.
    public var state: String = "brightness"
    /// The test as stored; one this build doesn't know never matches but is kept.
    public var testName: String = Test.range.rawValue
    public var from: Double? = nil
    public var to: Double? = nil
    public var text: String? = nil
    public var look = StateImageLook()
    /// Words VoiceOver reads for this rule instead of the automatic "Brightness 40 to 45".
    public var name: String? = nil

    public var test: Test? {
        get { Test(rawValue: testName) }
        set { testName = (newValue ?? .range).rawValue }
    }

    public init(id: UUID = UUID(), state: String = "brightness", test: Test = .range, from: Double? = nil, to: Double? = nil,
                text: String? = nil, look: StateImageLook = StateImageLook(), name: String? = nil) {
        self.id = id
        self.state = state
        self.testName = test.rawValue
        self.from = from
        self.to = to
        self.text = text
        self.look = look
        self.name = name
    }

    private enum CodingKeys: String, CodingKey { case id, state, test, from, to, text, symbol, tint, opacity, name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "brightness"
        testName = try c.decode(String.self, forKey: .test)
        from = (try? c.decodeIfPresent(Double.self, forKey: .from)).flatMap { $0.isFinite ? $0 : nil }
        to = (try? c.decodeIfPresent(Double.self, forKey: .to)).flatMap { $0.isFinite ? $0 : nil }
        text = try? c.decodeIfPresent(String.self, forKey: .text)
        look = (try? StateImageLook(from: decoder)) ?? StateImageLook()
        name = try? c.decodeIfPresent(String.self, forKey: .name)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(testName, forKey: .test)
        if test == .range || test == .equals || test == nil { try c.encode(state, forKey: .state) }
        if let from, from.isFinite { try c.encode(from, forKey: .from) }
        if let to, to.isFinite { try c.encode(to, forKey: .to) }
        if let text { try c.encode(text, forKey: .text) }
        try look.encode(to: encoder)
        if let name, !name.isEmpty { try c.encode(name, forKey: .name) }
    }

    /// Whether the device passes this rule now.
    public func matches(_ device: IndigoDevice) -> Bool {
        switch test {
        case .on: return device.onState == true
        case .off: return device.onState == false
        case .range:
            guard let value = StateReadings.number(state, of: device) else { return false }
            let low = from ?? -.infinity, high = to ?? .infinity
            return value >= min(low, high) && value <= max(low, high)
        case .equals:
            let wanted = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wanted.isEmpty else { return false }
            if let number = Double(wanted), let value = StateReadings.number(state, of: device), value == number { return true }
            return StateReadings.texts(state, of: device).contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(wanted) == .orderedSame }
        case nil:
            return false
        }
    }

    /// The rule in words, for the list and for VoiceOver: "Brightness 40 to 45", "Running: Heating", "On".
    public var spokenName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return automaticName
    }

    public var automaticName: String {
        let what = StateReadings.name(state)
        switch test {
        case .on: return "On"
        case .off: return "Off"
        case .equals: return "\(what): \(text ?? "")"
        case .range:
            switch (from, to) {
            case let (low?, high?): return "\(what) \(StateReadings.words(low)) to \(StateReadings.words(high))"
            case let (low?, nil): return "\(what) \(StateReadings.words(low)) or more"
            case let (nil, high?): return "\(what) up to \(StateReadings.words(high))"
            default: return "\(what), any number"
            }
        case nil: return "A rule from a newer House Touch"
        }
    }
}

/// The rule that matched and what it shows.
public struct StateImageChoice: Equatable {
    public var look: StateImageLook
    /// The matching rule's name ("Brightness 40 to 45"); nil for `otherwise`.
    public var name: String?
}

/// A device's readings by the keys the Device widget's "Shows" list stores, as a number (for ranges) and
/// as the words a value can be compared with (for "Value is").
public enum StateReadings {
    /// The name a reading key goes by in words.
    public static func name(_ key: String) -> String {
        switch key {
        case "state": return "State"
        case "sensorValue": return "Reading"
        case "temperature": return "Temperature"
        case "humidity": return "Humidity"
        case "brightness": return "Brightness"
        case "battery": return "Battery"
        case "speedLevel": return "Speed"
        case "hvacActivity": return "Running"
        case "hvacMode": return "Mode"
        case "fanMode": return "Fan"
        case "heatSetpoint": return "Heat to"
        case "coolSetpoint": return "Cool to"
        case "lastChanged": return "Last changed"
        default:
            let raw = key.hasPrefix("states.") ? String(key.dropFirst("states.".count)) : key
            var out = ""
            for character in raw {
                if character.isUppercase, !out.isEmpty { out.append(" ") }
                out.append(out.isEmpty ? Character(character.uppercased()) : Character(character.lowercased()))
            }
            return out.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// A number as words: no ".0" on whole numbers.
    public static func words(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(format: "%g", value)
    }

    /// The reading as a number, or nil when the device doesn't report it or it isn't a number.
    public static func number(_ key: String, of device: IndigoDevice) -> Double? {
        switch key {
        case "state":
            return device.brightness.map(Double.init) ?? device.speedLevel.map(Double.init) ?? device.sensorValue
                ?? leadingNumber(device.displayText)
        case "sensorValue": return device.sensorValue
        case "temperature": return device.temperature
        case "humidity": return device.humidity
        case "brightness": return device.brightness.map(Double.init)
        case "speedLevel": return device.speedLevel.map(Double.init)
        case "battery": return device.batteryLevel.map(Double.init)
        case "heatSetpoint": return device.thermostat.heatSetpoint
        case "coolSetpoint": return device.thermostat.coolSetpoint
        default:
            guard key.hasPrefix("states.") else { return nil }
            let stateName = String(key.dropFirst("states.".count))
            guard let stored = device.state(stateName) else { return nil }
            if let value = stored.double, stored.string == nil { return value.isFinite ? value : nil }
            return stored.string.flatMap(leadingNumber)
        }
    }

    /// Every way the reading's value can be written, to compare a typed text with ("Heating", "heat").
    public static func texts(_ key: String, of device: IndigoDevice) -> [String] {
        var out: [String] = []
        switch key {
        case "state":
            out.append(device.displayText)
            if let on = device.onState { out.append(on ? "on" : "off") }
        case "hvacActivity" where device.kind == .thermostat:
            out.append(device.thermostat.activity.word)
        case "hvacMode":
            if let mode = device.thermostat.mode { out.append(mode.label) }
            if let raw = device.hvacMode { out.append(raw) }
        case "fanMode":
            if let fan = device.thermostat.fanMode { out.append(fan.label) }
        case "lastChanged":
            out.append(device.lastChanged)
        default:
            if key.hasPrefix("states.") {
                let stateName = String(key.dropFirst("states.".count))
                if let ui = device.state(stateName + ".ui")?.string { out.append(ui) }
                if let stored = device.state(stateName) {
                    if let text = stored.string { out.append(text) }
                    else if let flag = stored.bool { out += flag ? ["true", "yes", "on"] : ["false", "no", "off"] }
                }
            }
        }
        if let value = number(key, of: device) { out.append(words(value)) }
        return out.filter { !$0.isEmpty }
    }

    private static func leadingNumber(_ text: String) -> Double? {
        let scanner = Scanner(string: text)
        return scanner.scanDouble().flatMap { $0.isFinite ? $0 : nil }
    }
}

/// Decodes one entry of a list, giving nil instead of failing the whole list.
private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension MarkerLook {
    /// A plan marker with a state image's icon, color and strength. VoiceOver reads the matching rule's name
    /// (`stateImageName`) before the usual state ("Brightness 40 to 45, On"); the shown words don't change.
    public mutating func apply(_ choice: StateImageChoice) {
        let look = choice.look
        if let tint = look.tint {
            fill = tint.tone.fill
            iconColor = tint == .gray ? Self.offIcon : tint.tone.ink
        }
        if let symbol = look.shownSymbol {
            self.symbol = symbol
            spinning = false
            // The app's own symbols are drawn from the asset catalogue, which the marker does for a palette.
            palette = symbol.hasPrefix("ih.") ? [iconColor] : nil
        } else if look.tint != nil, palette != nil {
            palette = [iconColor]
        }
        let strength = look.shownOpacity
        if strength < 1 {
            iconColor = iconColor.opacity(strength)
            palette = palette?.map { $0.opacity(strength) }
        }
        stateImageName = choice.name
    }
}

/// Where state images are kept outside a plan item.
public enum StateImagesKey {
    /// The key in a dashboard widget's `settings`.
    public static let widget = "stateImages"
}
