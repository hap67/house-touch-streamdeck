import Foundation
import IndigoHomeCore

/// What the settings panel shows: the connection in plain words, and the lists a key chooses from.
@MainActor
struct Panel {
    let house: House
    let settings: ServerSettings
    let fill: Fill
    let sealKey: String
    private var indigo: IndigoStore { house.indigo }

    // MARK: - Connection

    func connection() -> [String: Any] {
        let (state, words) = Self.words(indigo)
        var out: [String: Any] = [
            "show": "connection", "state": state, "words": words, "first": !Self.hasWorked, "person": Self.needsPerson(indigo), "home": settings.localHost, "reflector": settings.reflectorName,
            "hasKey": !settings.apiKey.isEmpty, "sealKey": sealKey, "fill": fill.isOn, "fillWhat": fill.what.rawValue, "fillFolder": fill.folder ?? 0, "certificateSaved": settings.localHostName.map { IndigoTrust.pinnedFingerprint(for: $0) != nil } ?? false,
        ]
        if let changed = indigo.certificateMismatch {
            out["certificate"] = ["host": changed.host, "saved": IndigoTrust.short(changed.saved), "new": IndigoTrust.short(changed.presented)]
        }
        return out
    }

    /// The connection has worked once, so keys show their own settings from now on. Until then every key, on any deck,
    /// asks for the connection and nothing else.
    static var hasWorked: Bool {
        get { UserDefaults.standard.bool(forKey: "connectionHasWorked") }
        set { UserDefaults.standard.set(newValue, forKey: "connectionHasWorked") }
    }

    /// It won't come back by waiting: a refused key, a changed certificate, or a setting that is missing.
    static func needsPerson(_ indigo: IndigoStore) -> Bool {
        guard !indigo.isConnected, indigo.state != .connecting else { return indigo.settings.keychainProblem != nil }
        return indigo.keyRefused || indigo.certificateMismatch != nil || indigo.settings.keyNotForHere != nil
            || indigo.settings.keyGrant == nil || indigo.settings.endpoints().isEmpty
    }

    /// The address field takes a Reflector address too, as people paste it: it goes where it belongs.
    static func sorted(home: String, reflector: String) -> (home: String, reflector: String) {
        guard reflector.trimmingCharacters(in: .whitespaces).isEmpty, let host = ConnectionRule.parse(home)?.host,
              host.hasSuffix(".indigodomo.net") else { return (home, reflector) }
        return ("", host)
    }

    /// How the connection is, for a person to read: what is wrong and what to do.
    static func words(_ indigo: IndigoStore) -> (state: String, words: String) {
        let settings = indigo.settings
        if settings.keyIsLockedAway { return ("problem", lockedWords) }
        if let problem = settings.keychainProblem { return ("problem", problem.replacingOccurrences(of: "until the app is closed", with: "until Stream Deck is closed")) }
        if let changed = indigo.certificateMismatch, !indigo.isConnected {
            return ("problem", "The security certificate of \(changed.host) isn\u{2019}t the one saved here, so nothing is sent there. If you replaced the Indigo Mac or its certificate, compare the two below and trust the new one. If not, find out why first.")
        }
        switch indigo.state {
        case .connected(let route):
            let place = route == .local ? "at home" : route == .vpn ? "over the VPN" : "through the Reflector"
            let counts = indigo.isFresh(.variable) && indigo.isFresh(.action)
                ? " Found \(indigo.devices.count) devices, \(indigo.actionGroups.count) action groups and \(indigo.variables.count) variables." : ""
            return ("connected", "Connected \(place).\(counts)")
        case .connecting: return ("trying", "Connecting\u{2026}")
        case .idle: return ("setup", "Not connected yet.")
        case .offline(let reason):
            let hasAddress = !settings.localHost.isEmpty || !settings.reflectorName.isEmpty
            if settings.apiKey.isEmpty { return ("setup", hasAddress ? "Type the API key from Indigo." : "Type the address of the Indigo Mac and the API key from Indigo.") }
            if !hasAddress { return ("setup", "Type the address of the Indigo Mac.") }
            if let notHere = settings.keyNotForHere { return ("problem", notHere) }
            if indigo.keyRefused { return ("problem", "Indigo answered, but it refused the API key. Make one on the Authorizations page of your account on indigodomo.com and type it here.") }
            return ("problem", explain(reason, settings: settings))
        }
    }

    static let lockedWords = "This Mac\u{2019}s login keychain is locked, and the API key is in it. Unlock it (in Keychain Access, or by logging in again): the saved key is kept, and the keys come back by themselves."

    /// The store's technical lines ("Local (wss): connection refused"), in words that say what to look at.
    static func explain(_ reason: String, settings: ServerSettings) -> String {
        var out: [String] = []
        for line in reason.split(separator: "\n").map(String.init) {
            let home = line.hasPrefix("Local"), reflector = line.hasPrefix("Reflector")
            guard home || reflector || line.hasPrefix("VPN"), let colon = line.firstIndex(of: ":") else { continue }
            let what = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let place = home ? (settings.localHostName ?? "the home address") : reflector ? "the Reflector" : "the VPN address"
            let network = "If this Mac is on the home network, also look in System Settings \u{203A} Privacy & Security \u{203A} Local Network: Stream Deck (or House Touch) must be on."
            if what.hasPrefix("connection refused") {
                out.append("\(place) answered, but Indigo isn\u{2019}t listening there. Check that Indigo is running and that the port is right (8176 unless you changed it).")
            } else if what.hasPrefix("address not found") {
                out.append(reflector ? "There is no Reflector by the name \u{201C}\(settings.reflectorName)\u{201D}. Check the name." : "There is no computer called \(place) on this network. Check the spelling, or type its number, like 192.168.1.20.")
            } else if what.hasPrefix("no reply") || what.hasPrefix("timed out") {
                out.append("Nothing answered at \(place). Check the address and that the Indigo Mac is on." + (home ? " " + network : ""))
            } else if what.hasPrefix("no network") {
                out.append("This Mac can\u{2019}t reach \(place)." + (home ? " " + network : " Check the internet connection."))
            } else if what.hasPrefix("secure connection refused") {
                out.append("\(place) answered, but not with a secure connection. Check the address and port.")
            } else if what.hasPrefix("server answered HTTP") {
                out.append("Something answered at \(place), but it isn\u{2019}t Indigo (or Indigo is still starting). Check the address and port.")
            } else if what == IndigoStore.firstCertificateAwayText {
                out.append("\(place) isn\u{2019}t on the network this Mac is on, so its certificate isn\u{2019}t trusted for the first time here. Connect once at home.")
            } else {
                out.append(what.hasSuffix(".") ? what : what + ".")
            }
        }
        if out.isEmpty { return reason.hasPrefix("Connection lost") ? "The connection was lost. Trying again\u{2026}" : reason }
        return out.joined(separator: " ")
    }

    // MARK: - Lists

    private func item(_ id: Int, _ name: String, _ folder: String, _ more: [String: Any] = [:]) -> [String: Any] {
        more.merging(["id": id, "name": name, "folder": folder]) { own, _ in own }
    }

    private func sorted(_ items: [[String: Any]]) -> [[String: Any]] {
        func key(_ item: [String: Any], _ name: String) -> String { item[name] as? String ?? "" }
        return items.sorted {
            let a = key($0, "folder"), b = key($1, "folder")
            if a != b { return b.isEmpty || !a.isEmpty && a.localizedStandardCompare(b) == .orderedAscending }
            return key($0, "name").localizedStandardCompare(key($1, "name")) == .orderedAscending
        }
    }

    private func devices(_ include: (DeviceFacts) -> Bool, _ more: (DeviceFacts) -> [String: Any] = { _ in [:] }) -> [[String: Any]] {
        indigo.devices.values.compactMap { device in
            guard device.enabled, let facts = house.facts(device.id), include(facts) else { return nil }
            return item(device.id, device.name, indigo.deviceFolders[device.folderId] ?? "", more(facts))
        }
    }

    /// What a key can be about, by Indigo folder. A device is anything that can be switched, or that measures something.
    func lists(_ what: KeySettings.What) -> [String: Any] {
        var out: [String: Any] = ["show": "lists", "what": what.rawValue]
        let switched = { (facts: DeviceFacts) in facts.canToggle }
        switch what {
        case .device:
            out["items"] = sorted(devices({ $0.canToggle || Self.measures($0) }) { ["alone": !$0.canToggle || $0.needsConfirmation] })
        case .group:
            out["items"] = sorted(indigo.actionGroups.values.map { item($0.id, $0.name, indigo.actionFolders[$0.folderId] ?? "") })
            out["devices"] = sorted(devices(switched))
        case .variable:
            out["items"] = sorted(indigo.variables.values.filter { !PressRules.isAppVariable($0.name) }.map { item($0.id, $0.name, indigo.variableFolders[$0.folderId] ?? "") })
            out["devices"] = sorted(devices(switched))
        }
        out["folders"] = (what == .group ? indigo.actionFolders : indigo.deviceFolders).map { ["id": $0.key, "name": $0.value] as [String: Any] }
            .sorted { ($0["name"] as? String ?? "").localizedStandardCompare($1["name"] as? String ?? "") == .orderedAscending }
        out["recent"] = Recent.things(what)
        out["recentIcons"] = Recent.icons
        out["lastFolder"] = Recent.folder
        return out
    }

    static func measures(_ facts: DeviceFacts) -> Bool {
        facts.device.kind != .thermostat && !FaceMaker.readings(facts.fixture, style: facts.style, invert: facts.invert).isEmpty
    }

    /// What the chosen thing can do, in its own words. Only what it has.
    func chosen(_ key: KeySettings, _ rules: PressRules) -> [String: Any] {
        var out: [String: Any] = ["show": "chosen", "what": key.what.rawValue, "asks": rules.asks(key), "through": !rules.throughVariables(key).variables.isEmpty]
        let facts = rules.facts(key)
        out["icons"] = ReadyIcons.fitting(key, facts, isReading: rules.isReading(key)).map { ["name": $0.icon, "words": $0.words] }
        out["guessed"] = !rules.isReading(key) && facts?.contains(where: house.isGuessed) == true
        switch key.what {
        case .device:
            guard let devices = facts else { break }
            let first = devices[0], readings = FaceMaker.readings(first.fixture, style: first.style, invert: first.invert)
            if rules.isReading(key) {
                out["readings"] = readings.map { ["key": $0.key, "name": $0.name] }
                out["reading"] = readings.isEmpty ? "" : readings[FaceMaker.first(readings, key)].key
            }
            if devices.allSatisfy(\.canToggle) { out["presses"] = presses(devices, readings) }
            out["turns"] = devices.count == 1 && first.canToggle && first.level != nil && first.style.semantics == .power && !first.needsConfirmation
            out["aims"] = devices.count == 1 && PressRules.aims(first)
        case .group:
            out["worked"] = worked(house.devicesWorked(by: key.group))
            out["contentsKnown"] = house.groupContentsKnown
            // What the key would do with the setting left automatic, and whether a lock makes it ask whatever is chosen.
            var automatic = key; automatic.askFirst = nil
            var never = key; never.askFirst = false
            out["asksAutomatically"] = rules.asks(automatic)
            out["mustAsk"] = rules.asks(never)
        case .variable:
            guard let variable = key.variable.flatMap({ indigo.variables[$0] }) else { break }
            out["readOnly"] = variable.readOnly
            out["now"] = variable.value
            out["values"] = values(variable)
            out["worked"] = worked(rules.shades(of: [variable]))
        }
        return out
    }

    /// The devices a key can be lit by, to be filled in: whether one has a level, and how it is now.
    private func worked(_ devices: [Int]) -> [[String: Any]] {
        devices.prefix(30).compactMap { id in
            guard let facts = house.facts(id) else { return nil }
            let level = PressRules.level(facts)
            return ["id": id, "dims": level != nil].merging(level.map { ["now": $0] } ?? [:]) { $1 }
        }
    }

    /// What can be set with a click instead of typing: what Indigo's triggers act on, a switch's other word, and what the
    /// variable is now.
    private func values(_ variable: IndigoVariable) -> [String] {
        let now = variable.value.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [String] = []
        if house.movesShades(variable) {
            let known = (house.shadeTriggers[variable.name] ?? [:]).keys.sorted()
            out = known.isEmpty ? ["open", "closed"] : known.sorted { (ShadeRules.height(value: $0) ?? 0) > (ShadeRules.height(value: $1) ?? 0) }
        } else if FaceMaker.switched(now) != nil {
            for pair in [["on", "off"], ["true", "false"], ["yes", "no"], ["enabled", "disabled"]] where pair.contains(now.lowercased()) {
                out = now.first?.isUppercase == true ? pair.map(\.capitalized) : pair
            }
        }
        if !now.isEmpty, now.count <= 30, !out.contains(where: { PressRules.same($0, now) }) { out.append(now) }
        // "mixed" is only a step on the way to another value.
        return Array(out.filter { $0.lowercased() != "mixed" }.prefix(6))
    }

    private func presses(_ devices: [DeviceFacts], _ readings: [FaceMaker.Reading]) -> [[String: String]] {
        let words = devices.map(FaceMaker.words)
        let same = words.allSatisfy { $0 == words[0] }, (on, off) = same ? words[0] : ("On", "Off")
        var out = on == "On" ? [("toggle", "Toggle"), ("on", "Turn On"), ("off", "Turn Off")] : [("toggle", "\(on) or \(off), the Opposite of Now"), ("on", on), ("off", off)]
        if devices.allSatisfy(PressRules.dims) { out += [("level", "Set the Brightness"), ("brighter", "Brighter"), ("dimmer", "Dimmer")] }
        if devices.count == 1, let speeds = FanSpeeds(devices[0]), !devices[0].needsConfirmation {
            out += (1...speeds.count).map { ("speed:\($0)", "Speed: \(speeds.words($0))") } + [("nextSpeed", "Next Speed")]
        }
        if devices.count == 1, readings.contains(where: { FaceMaker.measured.contains($0.key) }) { out.append(("read", "Only Show a Reading")) }
        return out.map { ["key": $0.0, "name": $0.1] }
    }
}

/// What was chosen last, on any key, so that the next one starts there. Of this house, so it goes with the connection.
@MainActor
enum Recent {
    private static let key = "recentChoices", most = 4
    private static var kept: [String: Any] {
        get { UserDefaults.standard.dictionary(forKey: key) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func things(_ what: KeySettings.What) -> [Int] { kept[what.rawValue] as? [Int] ?? [] }
    static var icons: [String] { kept["icon"] as? [String] ?? [] }
    /// By name, because the folders of devices, action groups and variables are often called the same.
    static var folder: String { kept["folder"] as? String ?? "" }

    static func chose(_ what: KeySettings.What, _ id: Int, folder: String) {
        kept[what.rawValue] = Array(([id] + things(what).filter { $0 != id }).prefix(most))
        kept["folder"] = folder
    }
    static func chose(icon: String) {
        guard IconLibrary.contains(icon) else { return }
        kept["icon"] = Array(([icon] + icons.filter { $0 != icon }).prefix(most * 2))
    }
    static func forget() { UserDefaults.standard.removeObject(forKey: key) }
}

/// Filling many keys quickly: while it is on, every new key takes the next thing from a chosen Indigo folder, in the
/// order of their names, that no key on that deck has yet. It writes its choice into the key at once, so the key never
/// changes later when something is added in Indigo.
@MainActor
final class Fill {
    /// Switched off by itself after this long without a new key, so it isn't a surprise next week.
    static let lasts: TimeInterval = 15 * 60
    private(set) var what = KeySettings.What.device
    private(set) var folder: Int?
    private var until = Date.distantPast
    var isOn: Bool { Date() < until && folder != nil }

    func set(_ what: KeySettings.What, folder: Int?) {
        self.what = what
        self.folder = folder
        until = folder == nil ? .distantPast : Date().addingTimeInterval(Self.lasts)
    }

    func next(in house: House, taken: Set<Int>) -> (id: Int, name: String)? {
        guard isOn, let folder else { return nil }
        let found: [(Int, String)] = what == .group
            ? house.indigo.actionGroups.values.filter { $0.folderId == folder }.map { ($0.id, $0.name) }
            : house.indigo.devices.values.filter { $0.folderId == folder && $0.enabled }.compactMap { device in
                house.facts(device.id).flatMap { $0.canToggle || Panel.measures($0) ? (device.id, device.name) : nil }
            }
        let next = found.filter { !taken.contains($0.0) }.min {
            let order = $0.1.localizedStandardCompare($1.1)
            return order == .orderedSame ? $0.0 < $1.0 : order == .orderedAscending
        }
        if next != nil { until = Date().addingTimeInterval(Self.lasts) }
        return next
    }
}
