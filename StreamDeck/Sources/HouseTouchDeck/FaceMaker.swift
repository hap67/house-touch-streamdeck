import Foundation
import IndigoHomeCore

/// What each key says, from the house as it is.
@MainActor
struct FaceMaker {
    let house: House
    let rules: PressRules
    /// The shades of this key are on their way: whether up.
    var moving: (Decision.Moving) -> Bool? = { _ in nil }
    /// A press would do nothing until the shades have arrived.
    var heldBack: (KeySettings) -> Bool = { _ in false }

    func face(_ settings: KeySettings, reading: Int = 0) -> KeyFace {
        var face: KeyFace
        switch settings.what {
        case .device: face = device(settings, reading)
        case .group: face = group(settings)
        case .variable: face = variable(settings)
        }
        face.lit = face.state == Self.notThere ? nil : rules.isLit(settings)
        if let name = settings.name {
            // On an action group's key the name is what is read first.
            if settings.what == .group, face.lit != nil { (face.state, face.name) = (name, "") } else { face.name = name }
        }
        return face
    }

    private static let notThere = "Not in Indigo"

    /// Nothing chosen yet, or what was chosen isn't there.
    private func missing(_ settings: KeySettings, _ choose: String) -> KeyFace {
        guard !settings.isNew else { return .message("hand.point.up.left", "Choose", name: choose) }
        let feed: IndigoStore.Feed = settings.what == .device ? .device : settings.what == .group ? .action : .variable
        guard house.indigo.isFresh(feed) else { return .message("ellipsis", "", name: settings.lastName ?? "") }
        return KeyFace(symbol: .system("questionmark"), tone: .problem, name: settings.lastName ?? "", state: Self.notThere)
    }

    // MARK: - Devices

    private func device(_ settings: KeySettings, _ reading: Int) -> KeyFace {
        guard let devices = rules.facts(settings) else { return missing(settings, "a device") }
        if PressRules.disabled(devices) {
            let name = devices.count == 1 ? devices[0].name : Self.commonName(devices.map(\.name), "devices")
            return KeyFace(symbol: .system("nosign"), tone: .problem, name: name, state: "Disabled", hint: "In Indigo")
        }
        if rules.isReading(settings) { return sensor(settings, devices[0], step: reading) }
        if settings.press == .unknown {
            return KeyFace(symbol: .system("questionmark"), tone: .problem, name: Self.commonName(devices.map(\.name), "devices"), state: "Set it again")
        }
        let shown = rules.shown(devices)
        var face: KeyFace
        if let heights = shown.heights {
            face = KeyFace(symbol: .windows(heights.map(ShadeRules.shown)), tone: shown.state == .off ? .off : .on,
                           name: Self.commonName(devices.map(\.name), "shades"), state: Self.position(heights, shown.state))
            if let going = moving(.init(shades: settings.devices)) { face.state = going ? "Opening\u{2026}" : "Closing\u{2026}" }
        } else if devices.count == 1 {
            face = single(devices[0])
        } else {
            let lights = devices.allSatisfy { $0.style.isLight }
            face = KeyFace(symbol: .system(lights ? DeviceStyle.light.symbol(active: shown.on > 0) : shown.state == .off ? "power" : shown.state == .on ? "power.circle.fill" : "circle.lefthalf.filled"),
                           tone: shown.on == 0 ? .off : lights ? .lit : .on, name: Self.commonName(devices.map(\.name), "devices"),
                           state: shown.state == .on ? "All on" : shown.state == .off ? "All off" : "\(shown.on) of \(shown.count) on")
        }
        picture(&face, settings, devices.contains(where: Self.isOn))
        if shown.silent > 0 {
            face.tone = .problem
            if shown.heights == nil, devices.count == 1 { face.symbol = .system("exclamationmark.triangle") }
            face.state = devices.count == 1 ? "No answer" : "\(shown.silent) of \(shown.count) silent"
            face.level = nil
        }
        face.hint = heldBack(settings) ? "Wait" : hint(settings, devices, shown)
        return face
    }

    /// The icon the person chose instead of the automatic picture, in the shape for how things are. The words, the
    /// colors and the border stay, and so do the signs for trouble.
    private func picture(_ face: inout KeyFace, _ settings: KeySettings, _ on: Bool) {
        guard let icon = settings.icon else { return }
        let name = IconLibrary.shape(icon, active: on)
        if case .reading = face.symbol { face.icon = name } else { face.symbol = .system(name) }
    }

    /// Which of an icon's two shapes fits a device: on, up, open, unlocked.
    private static func isOn(_ facts: DeviceFacts) -> Bool {
        let active = PressRules.active(facts) ?? false
        return facts.style.semantics == .lock ? !active : active
    }

    /// What the next press does, where the state alone doesn't say it.
    private func hint(_ settings: KeySettings, _ devices: [DeviceFacts], _ shown: PressRules.Shown) -> String? {
        switch settings.press {
        case .toggle where shown.heights == nil && shown.state != .mixed: return nil
        case .toggle, .on, .off: return rules.goesOn(settings, devices).map { "Press: " + Self.words(devices, $0) }
        case .level: return "Press: \(settings.level)%"
        case .brighter: return "Press: +\(settings.step)%"
        case .dimmer: return "Press: \u{2212}\(settings.step)%"
        case .nextSpeed:
            return FanSpeeds(devices[0]).map { speeds in
                let now = rules.speed(devices[0], speeds)
                return "Press: " + speeds.words(now >= speeds.count ? 0 : now + 1)
            }
        case .speed: return FanSpeeds(devices[0]).map { "Press: " + $0.words(min(settings.speed, $0.count)) }
        case .read, .unknown: return nil
        }
    }

    private func single(_ facts: DeviceFacts) -> KeyFace {
        let active = PressRules.active(facts) ?? false
        if facts.style == .fan || facts.device.kind == .speedControl {
            let speeds = FanSpeeds(facts) ?? FanSpeeds(count: 1)
            let speed = speeds.count > 1 ? speeds.speed(level: PressRules.level(facts) ?? 0) : active ? 1 : 0
            var face = KeyFace(symbol: .fan(speed: speed, of: speeds.count), tone: speed > 0 ? .on : .off, name: facts.name, state: speeds.words(speed))
            if let expected = rules.expectedLevel(facts.fixture.id).map(speeds.speed(level:)), expected != speed { face.state = "\u{2192} \(speeds.words(expected))" }
            return face
        }
        let tone: KeyFace.Tone
        switch facts.tone {
        case .lit, .warm: tone = .lit
        case .on: tone = .on
        case .off: tone = .off
        case .problem: tone = .problem
        }
        let words = Self.states(facts)
        var face = KeyFace(symbol: .system(facts.style.symbol(active: facts.style.semantics == .lock ? !active : active)), tone: tone, name: facts.name,
                           state: active ? words.0 : words.1)
        if PressRules.dims(facts), let level = PressRules.level(facts) {
            let expected = rules.expectedLevel(facts.fixture.id)
            face.level = expected ?? level
if let expected, expected != level {
                face.state = "\u{2192} \(expected)%"
            } else {
                face.state = level == 0 ? "Off" : level >= 100 ? "On" : "\(level)%"
            }
        }
        return face
    }

    private static func states(_ facts: DeviceFacts) -> (String, String) {
        switch facts.style.semantics {
        case .lock: return ("Locked", "Unlocked")
        case .openAlert: return ("Open", "Closed")
        case .position: return ("Up", "Down")
        case .power, .info: return ("On", "Off")
        }
    }

    /// The words for what a press does, as the key's panel offers them too.
    static func words(_ facts: DeviceFacts) -> (String, String) {
        switch facts.style.semantics {
        case .lock: return ("Lock", "Unlock")
        case .openAlert: return ("Open", "Close")
        case .position: return ("Up", "Down")
        case .power, .info: return ("On", "Off")
        }
    }

    private static func words(_ devices: [DeviceFacts], _ on: Bool) -> String {
        let all = Set(devices.map { on ? words($0).0 : words($0).1 })
        return all.count == 1 ? all.first! : on ? "On" : "Off"
    }

    /// "Up", "Down" or "Mixed"; a height only where every shade is at the same one, part of the way.
    static func position(_ heights: [Int], _ state: PressRules.Shown.State) -> String {
        let shown = Set(heights.map(ShadeRules.shown))
        if state == .on, shown.count == 1, let height = shown.first, height < 100 { return "Up \(height)%" }
        switch state {
        case .on: return "Up"
        case .off: return "Down"
        case .mixed: return "Mixed"
        case .unknown: return "Not known"
        }
    }

    /// The words several names start with: "Office East Shade" and "Office West Shade" are "Office shades".
    static func commonName(_ names: [String], _ noun: String) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        let words = names.map { $0.split(separator: " ") }
        let common = words.dropFirst().reduce(words[0][...]) { shared, next in shared.prefix(zip(shared, next).prefix { $0 == $1 }.count) }
        return common.isEmpty ? "\(names.count) \(noun)" : common.joined(separator: " ") + " " + noun
    }

    // MARK: - Sensors

    struct Reading: Equatable {
        let key: String
        let name: String
        let value: String
        let unit: String
        /// Open, motion, wet: shown as a sign rather than as figures.
        var active: Bool?
    }

    static func readings(_ device: IndigoDevice, style: DeviceStyle, invert: Bool = false) -> [Reading] {
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(Locale(identifier: "en_US"))) }
        var list: [Reading] = []
        let name = device.name.lowercased(), shown = device.displayText
        if device.supportsOnState, let on = device.onState {
            let active = on != invert
            let words: (String, String)
            switch style {
            case .door, .window, .garage: words = ("Open", "Closed")
            case .motion: words = ("Motion", "No motion")
            case .lock: words = ("Locked", "Unlocked")
            default:
                if name.contains("motion") || name.contains("occupancy") { words = ("Motion", "No motion") }
                else if ["door", "window", "gate", "hatch"].contains(where: name.contains) { words = ("Open", "Closed") }
                else if ["leak", "water", "flood"].contains(where: name.contains) { words = ("Wet", "Dry") }
                else { words = ("On", "Off") }
            }
            list.append(Reading(key: "state", name: "State", value: active ? words.0 : words.1, unit: "", active: active))
        }
        if let value = device.sensorValue, !device.supportsOnState || device.onState == nil || value != 0 && value != 1 {
            // Indigo's own words carry the unit: "72.5 °F" is 72.5 and °F.
            let unit = shown.drop { $0.isNumber || ".,-+ ".contains($0) }
            list.append(Reading(key: "sensorValue", name: "Reading", value: number(value),
                                unit: shown.first.map { $0.isNumber || $0 == "-" || $0 == "." } == true ? String(unit.prefix(12)) : Self.unit(from: name)))
        }
        if let value = device.temperature { list.append(Reading(key: "temperature", name: "Temperature", value: number(value) + "\u{00B0}", unit: "Temperature")) }
        if let value = device.humidity { list.append(Reading(key: "humidity", name: "Humidity", value: number(value) + "%", unit: "Humidity")) }
        if let value = device.watts { list.append(Reading(key: "power", name: "Power", value: number(value.rounded()), unit: "Watts")) }
        // A sensor's own named states: temperature and the like of a plugin's multi-sensor.
        let used = Set(["onOffState", "sensorValue", "batteryLevel", "curEnergyLevel", "accumEnergyTotal"])
        for key in (device.raw["states"]?.object ?? [:]).keys.sorted() where !key.contains(".") && !used.contains(key) && !key.hasSuffix("1") {
            guard let stored = device.state(key) else { continue }
            let words = device.state(key + ".ui")?.string ?? ""
            if case .number(let value) = stored {
                let unit = words.first.map { $0.isNumber || $0 == "-" } == true ? String(words.drop { $0.isNumber || ".,-+ ".contains($0) }.prefix(12)) : ""
                list.append(Reading(key: "states." + key, name: Self.words(key), value: number(value), unit: unit.isEmpty ? Self.words(key) : unit))
            } else if case .string(let text) = stored, !text.isEmpty, text.count <= 24 {
                list.append(Reading(key: "states." + key, name: Self.words(key), value: text, unit: Self.words(key)))
            }
        }
        if let value = device.batteryLevel { list.append(Reading(key: "battery", name: "Battery", value: "\(value)%", unit: "Battery")) }
        if list.isEmpty, !shown.isEmpty { list.append(Reading(key: "words", name: "State", value: shown, unit: "")) }
        return list
    }

    private static func unit(from name: String) -> String {
        for (word, unit) in [("temperature", "Temperature"), ("humidity", "Humidity"), ("power", "Watts"), ("light", "Lux"), ("lux", "Lux")] where name.contains(word) { return unit }
        return "Reading"
    }

    /// "outsideTemp" becomes "Outside temp".
    private static func words(_ key: String) -> String {
        var out = ""
        for character in key.replacingOccurrences(of: "_", with: " ") {
            if character.isUppercase, let last = out.last, last.isLowercase { out += " " }
            out.append(out.isEmpty ? Character(character.uppercased()) : Character(character.lowercased()))
        }
        return out
    }

    private func sensor(_ settings: KeySettings, _ facts: DeviceFacts, step: Int) -> KeyFace {
        let device = facts.fixture
        let readings = Self.readings(device, style: facts.style, invert: facts.invert)
        guard !readings.isEmpty else { return KeyFace(symbol: .system("minus"), name: device.name, state: "No reading") }
        let reading = readings[(Self.first(readings, settings) + step) % readings.count]
        if let active = reading.active {
            let style: DeviceStyle = reading.value == "Motion" || reading.value == "No motion" ? .motion
                : reading.value == "Wet" || reading.value == "Dry" ? .water
                : ["Open", "Closed"].contains(reading.value) && facts.style.semantics != .openAlert ? .door : facts.style
            let alert = ["Open", "Motion", "Wet", "Unlocked"].contains(reading.value)
            let on = style == .lock ? !active : active
            var face = KeyFace(symbol: .system(style.symbol(active: on)), tone: !device.errorState.isEmpty ? .problem : alert ? .problem : active ? .on : .off,
                               name: device.name, state: reading.value)
            picture(&face, settings, on)
            return face
        }
        let low = reading.key == "battery" && (device.batteryLevel ?? 100) <= BatteryLook.lowLevel
        var face = KeyFace(symbol: .reading(reading.value, unit: ""), tone: low ? .problem : .off, name: device.name,
                           state: low ? "Battery low" : reading.unit)
        picture(&face, settings, Self.isOn(facts))
        return face
    }

    /// The chosen reading; without one, what a switch measures rather than whether it is on.
    static func first(_ readings: [Reading], _ settings: KeySettings) -> Int {
        readings.firstIndex { $0.key == settings.reading } ?? (settings.press == .read ? readings.firstIndex { measured.contains($0.key) } : nil) ?? 0
    }

    /// What something that is also switched can measure.
    static let measured: Set = ["power", "temperature", "humidity", "reading"]

    // MARK: - Action groups

    /// "Open" in large letters with the windows as the group leaves them, lit or not, so three keys for the same shades are
    /// told apart without reading.
    private func group(_ settings: KeySettings) -> KeyFace {
        guard let group = settings.group.flatMap({ house.indigo.actionGroups[$0] }) else { return missing(settings, "an action group") }
        let devices = settings.lit.compactMap { house.facts($0.id) }
        let symbol: KeyFace.Symbol
        if let windows = windows(settings, devices) {
            symbol = windows
        } else if let style = devices.first?.style, devices.allSatisfy({ $0.style == style || $0.style.isLight && style.isLight }) {
            symbol = .system(style.symbol(active: settings.lit.contains { $0.on || ($0.level ?? 0) > 0 }))
        } else {
            symbol = .system("play.fill")
        }
        let (shared, own) = shortName(group.name)
        var face = KeyFace(symbol: symbol, tone: .on, name: shared, state: own)
        picture(&face, settings, devices.contains(where: Self.isOn))
        face.hint = trouble(settings, devices) ?? (heldBack(settings) ? "Wait" : nil)
        return face
    }

    /// The shades of "Lit when", as the key leaves them. Only a height that was given is drawn: an entry without one
    /// says nothing of where the group leaves that shade, and drawing it closed told a wrong story (owner, 17 December
    /// 2026: his Normal key showed one of its three shades closed). With no height left, the plain symbol.
    private func windows(_ settings: KeySettings, _ devices: [DeviceFacts]) -> KeyFace.Symbol? {
        guard !devices.isEmpty, devices.count == settings.lit.count, devices.allSatisfy({ $0.style.semantics == .position }) else { return nil }
        let heights = settings.lit.compactMap(\.level)
        return heights.isEmpty ? nil : .windows(heights)
    }

    /// Why "Lit when" can't be told.
    private func trouble(_ settings: KeySettings, _ devices: [DeviceFacts]) -> String? {
        if devices.count < settings.lit.count { return "Device missing" }
        let silent = devices.filter { !$0.device.errorState.isEmpty }.count
        return silent > 0 ? "\(silent) no answer" : nil
    }

    /// "Office Shades Open" beside "Office Shades Closed" is "Open", with "Office Shades" under it.
    private func shortName(_ name: String) -> (shared: String, own: String) {
        let words = name.split(separator: " ")
        let shared = house.indigo.actionGroups.values.filter { $0.name != name }
            .map { other in zip(words, other.name.split(separator: " ")).prefix { $0 == $1 }.count }.max() ?? 0
        let count = min(shared, words.count - 1)
        guard count > 0 else { return ("", name) }
        return (words.prefix(count).joined(separator: " "), words.dropFirst(count).joined(separator: " "))
    }

    // MARK: - Variables

    private func variable(_ settings: KeySettings) -> KeyFace {
        guard let variable = settings.variable.flatMap({ house.indigo.variables[$0] }), !PressRules.isAppVariable(variable.name) else {
            return missing(settings, "a variable")
        }
        let shades = house.movesShades(variable), watched = settings.lit.compactMap { house.facts($0.id) }
        let (symbol, on) = variablePicture(settings, variable)
        var face = KeyFace(symbol: windows(settings, watched) ?? symbol, tone: on ? .on : .off, name: shades ? Self.readable(variable.name) : variable.name, state: variable.value.isEmpty ? "(empty)" : variable.value)
        if shades, let going = moving(.init(shades: rules.shades(of: [variable]), variables: [variable.id])) { face.state = going ? "Opening\u{2026}" : "Closing\u{2026}" }
        if let next = rules.nextValue(settings, variable) { face.hint = heldBack(settings) ? "Wait" : "Press: \(next)" }
        if let trouble = trouble(settings, watched) { face.hint = trouble }
        picture(&face, settings, watched.isEmpty ? on : watched.contains(where: Self.isOn))
        return face
    }

    private static let switchedOn: Set = ["on", "true", "yes", "enabled"], switchedOff: Set = ["off", "false", "no", "disabled"]

    /// Whether a value is one of a switch's two.
    static func switched(_ value: String) -> Bool? {
        let word = value.trimmingCharacters(in: .whitespaces).lowercased()
        return switchedOn.contains(word) ? true : switchedOff.contains(word) ? false : nil
    }

    /// The automatic picture of a variable, and whether what it says counts as on or open. Shades: a window as the key's
    /// value leaves it, so keys for the same shades are told apart; with two values, or none, as the variable is now.
    private func variablePicture(_ settings: KeySettings, _ variable: IndigoVariable) -> (KeyFace.Symbol, Bool) {
        let now = variable.value
        if house.movesShades(variable) {
            let up = (ShadeRules.height(value: now) ?? 0) > ShadeRules.closedUpTo
            let told = settings.otherValue == nil ? settings.value ?? now : now
            return (ShadeRules.height(value: told).map { .windows([$0]) } ?? .system("questionmark"), up)
        }
        if let on = Self.switched(now) { return (.toggle(on), on) }
        if Double(now.trimmingCharacters(in: .whitespaces)) != nil { return (.system("number"), rules.isLit(settings) == true) }
        if let value = settings.value, let other = settings.otherValue {
            let on = PressRules.has(now, value, not: other)
            return (.toggle(on), on)
        }
        return (.system("textformat"), rules.isLit(settings) == true)
    }

    /// "officeDesiredShadeState" becomes "Office shades".
    static func readable(_ variable: String) -> String {
        let bare = variable.replacingOccurrences(of: "DesiredShadeState", with: " shades", options: .caseInsensitive)
        return words(bare).replacingOccurrences(of: "  ", with: " ")
    }
}
