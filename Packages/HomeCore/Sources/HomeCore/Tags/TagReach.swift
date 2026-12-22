import Foundation

/// Which devices one On or Off reaches by Indigo tag: the chosen tags, any or all of them, minus every device
/// with one of the except tags. Kept by the Tag On / Off widget in its settings.
public struct TagSelection: Hashable, Sendable {
    /// The Tag On / Off widget's type in dashboard files.
    public static let widgetType = "tagOnOff"

    public var tags: [String]
    public var matchAll: Bool
    public var except: [String]

    public init(tags: [String], matchAll: Bool = false, except: [String] = []) {
        self.tags = tags
        self.matchAll = matchAll
        self.except = except
    }

    /// The widget's settings. Anything that isn't a list of names counts as none chosen.
    public init(_ widget: ScreenWidget) {
        self.init(tags: Self.names(widget, "tags"), matchAll: widget.string("match", default: "any") == "all",
                  except: Self.names(widget, "except"))
    }

    public static func names(_ widget: ScreenWidget, _ key: String) -> [String] {
        (widget.settings[key]?.array ?? []).compactMap(\.string)
    }

    func selects(_ carried: [String]) -> Bool {
        let have = Set(carried)
        guard !tags.isEmpty, have.isDisjoint(with: except) else { return false }
        return matchAll ? have.isSuperset(of: tags) : !have.isDisjoint(with: tags)
    }

    /// "outdoor or porch", "outdoor and porch".
    public var words: String { tags.joined(separator: matchAll ? " and " : " or ") }
}

extension TagStore {
    /// A smart dashboard's tags as On and Off take them, or nil when it follows a tag only the app has: those
    /// aren't in Indigo, so its devices can't be found by them there.
    public func selection(for board: SmartDashboard) -> TagSelection? {
        let keys = ruleKeys(board.rule)
        guard !keys.isEmpty, keys.count == board.rule.tags.count, let library = indigo?.tagLibrary,
              keys.allSatisfy({ library[$0] != nil }) else { return nil }
        return TagSelection(tags: keys, matchAll: board.rule.matchAll)
    }
}

/// What a tag's On and Off reach, and what they leave out, with the reason (12 December 2026).
///
/// A tag says nothing about what a device is, and neither does Indigo's class: the house's shades are dimmers
/// where on means open, and a garage door opener can be a plain relay. The owner's rule is to ask, not guess. So
/// a device is reached only when something says it is a light, switch, outlet or fan: a person ("What is this?",
/// or the icon chosen on a shared plan), Indigo (a fan, a bulb, an outlet), or its name. Indigo's word that it is
/// only a dimmer or a relay, which `DeviceStyle.guess` falls back on, isn't enough here. Nor does what a person said
/// override better evidence of a shade, lock, garage door, motor or valve, because "What is this?" offers the guess
/// to confirm and a shade Indigo calls a dimmer is guessed a light (review, 12 December 2026). The top of
/// `tag_reach.py` lists what overrides what.
///
/// The plugin has the same rules (`tag_reach.py`) and decides when it sends; both are tested with
/// `Server/tests/tag_reach_cases.json`, which also holds the word lists. Change the three together.
public struct TagReach: Equatable, Sendable {
    public struct Reached: Equatable, Identifiable, Sendable {
        /// The device sent the command: the device itself, or the wall switch it is worked through.
        public let id: Int
        public let name: String

        public init(id: Int, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct LeftOut: Equatable, Identifiable, Sendable {
        public let id: Int
        public let name: String
        /// A `Reason`, or a newer plugin's own code.
        public let why: String
        public let reason: String

        public init(id: Int, name: String, why: String, reason: String) {
            self.id = id
            self.name = name
            self.why = why
            self.reason = reason
        }

        /// Saying what the device is ("What is this?") could bring it in.
        public var needsConfirming: Bool { why == Reason.unknown.rawValue }
    }

    public enum Reason: String, CaseIterable, Sendable {
        case disabled, sensor, notSwitchable, lock, garage, door, cover, motor, multi, garageName, appliance, valve,
             av, avPower, otherKind, unknown, wallSwitch, excluded

        public var words: String {
            switch self {
            case .disabled: "disabled"
            case .sensor: "a sensor"
            case .notSwitchable: "can't be switched"
            case .lock: "a lock"
            case .garage: "a garage door"
            case .door: "a door or gate"
            case .cover: "a shade or blind"
            case .motor: "a motor, by its model"
            case .multi: "a multi-relay, which works several things"
            case .garageName: "named for a garage, so it may be the door"
            case .appliance: "a heater, pump, refrigerator or freezer"
            case .valve: "a valve, sprinkler or siren"
            case .av: "A/V equipment"
            case .avPower: "powers A/V equipment"
            case .otherKind: "not a light, switch, outlet or fan"
            case .unknown: "not confirmed as a light, switch, outlet or fan"
            case .wallSwitch: "its wall switch can't be used"
            case .excluded: "its wall switch has an except tag"
            }
        }
    }

    public var reached: [Reached] = []
    public var leftOut: [LeftOut] = []

    public init(reached: [Reached] = [], leftOut: [LeftOut] = []) {
        self.reached = reached
        self.leftOut = leftOut
    }

    // MARK: Working it out

    /// Why a choice of tags can't be used, in words to show, or nil. An except tag Indigo doesn't have (renamed or
    /// deleted since) stops it too: without it On would reach what it was there to spare.
    @MainActor
    public static func problem(_ selection: TagSelection, indigo: IndigoStore) -> String? {
        guard !selection.tags.isEmpty else { return "No tag chosen" }
        guard let library = indigo.tagLibrary else {
            return indigo.isConnected ? "Needs Indigo 2026.1" : "Not connected"
        }
        let missing = (selection.tags + selection.except).filter { library[$0] == nil }
        return missing.isEmpty ? nil : "No tag \u{201C}\(missing[0])\u{201D}"
    }

    /// Everything the selection reaches and leaves out, by name, from the devices the app has now.
    @MainActor
    public static func find(_ selection: TagSelection, indigo: IndigoStore, layout: FloorplanLayout) -> TagReach {
        let tagged = indigo.devices.values.filter { selection.selects($0.indigoTags) }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        guard !tagged.isEmpty else { return TagReach() }
        let plans = PlanWords(layout)
        let powersAV = indigo.powerPlugIDs
        func known(_ device: IndigoDevice, asSwitch: Bool = false) -> Reason? {
            TagReachRules.problem(device, confirmed: DeviceKinds.kind(for: device.id), plan: plans.styles[device.id] ?? [],
                                  powersAV: powersAV.contains(device.id), asSwitch: asSwitch)
        }
        /// What a switch works on a shared plan, when a tag must not move it: the switch of the house's shades
        /// would move every one of them.
        func works(_ id: Int) -> Reason? {
            (plans.works[id] ?? []).lazy.compactMap { item -> Reason? in
                guard let fixture = item.fixture.flatMap({ indigo.devices[$0] }) else {
                    return TagReachRules.planSaysNothing.contains(item.style) ? nil : TagReachRules.problem(kind: item.style)
                }
                return fixture.kind == .sensor ? nil : known(fixture)
            }.first(where: TagReachRules.works.contains)
        }
        func why(_ device: IndigoDevice, asSwitch: Bool = false) -> Reason? {
            works(device.id) ?? known(device, asSwitch: asSwitch)
        }
        var found = TagReach()
        var sentTo = Set<Int>()
        for device in tagged {
            var reason = !device.enabled ? .disabled : device.kind == .sensor ? .sensor
                : !TagReachRules.switchable(device) ? .notSwitchable : why(device)
            var target = device
            if reason == nil, let switchID = plans.switches[device.id], switchID != device.id {
                if let wall = indigo.devices[switchID], wall.enabled, TagReachRules.switchable(wall),
                   why(wall, asSwitch: true) == nil {
                    target = wall
                    if !Set(wall.indigoTags).isDisjoint(with: selection.except) { reason = .excluded }
                } else {
                    reason = .wallSwitch
                }
            }
            if let reason {
                found.leftOut.append(LeftOut(id: device.id, name: device.name, why: reason.rawValue, reason: reason.words))
            } else if sentTo.insert(target.id).inserted {
                found.reached.append(Reached(id: target.id, name: device.name))
            }
        }
        // A wall switch worked through its light isn't left out after all.
        found.leftOut.removeAll { sentTo.contains($0.id) }
        return found
    }

    /// How many of the reached devices are on now.
    @MainActor
    public func on(in indigo: IndigoStore) -> Int {
        reached.filter { indigo.devices[$0.id]?.onState == true }.count
    }

    /// "All on", "All off", "3 of 12 on"; one device is just "On" or "Off", as in the On / Off widget.
    public static func stateWords(on: Int, of count: Int) -> String {
        if count == 0 { return "Nothing to switch" }
        if count == 1 { return on == 1 ? "On" : "Off" }
        return on == count ? "All on" : on == 0 ? "All off" : "\(on) of \(count) on"
    }

    /// "12 devices", "1 device".
    public static func count(_ count: Int) -> String { "\(count) device\(count == 1 ? "" : "s")" }

    /// Devices a smart dashboard shows that On and Off never see, because the tag on them is only the app's own of
    /// the same name: listed as left out.
    public func listing(_ shown: [IndigoDevice], for selection: TagSelection) -> TagReach {
        let listed = Set(reached.map(\.id) + leftOut.map(\.id))
        var all = self
        all.leftOut += shown.filter { !selection.selects($0.indigoTags) && !listed.contains($0.id) }
            .map { LeftOut(id: $0.id, name: $0.name, why: "appTag", reason: "has the tag only in this app, not in Indigo") }
        return all
    }

    /// What the shared plans say about each device: every icon chosen for it (one that says "shade" on any plan
    /// keeps it out, as does being in a shade group), the wall switch it is worked through, and what it works
    /// itself.
    private struct PlanWords {
        var styles: [Int: [String]] = [:]
        var switches: [Int: Int] = [:]
        var works: [Int: [(fixture: Int?, style: String)]] = [:]

        init(_ layout: FloorplanLayout) {
            for item in layout.areas.flatMap(\.placements) {
                let members: [Int], style: String
                switch item.kind {
                case .device: (members, style) = ([item.objectId], item.storedStyle)
                case .shadeGroup: (members, style) = (item.shades ?? [], DeviceStyle.shade.rawValue)
                default: continue
                }
                for id in members {
                    styles[id, default: []].append(style)
                    if item.kind == .device, switches[id] == nil { switches[id] = item.controlledBy }
                }
                if let wall = item.controlledBy, !members.contains(wall) {
                    works[wall, default: []].append((item.kind == .device ? item.objectId : nil, style))
                }
            }
        }
    }
}

/// `tag_reach.py` in Swift: the two are kept the same by the shared cases.
enum TagReachRules {
    static let lightKinds: Set<String> = ["light", "lamp", "can", "dome", "porch", "led4", "led8", "string", "tree"]
    static let reachedKinds = lightKinds.union(["fan", "outlet", "generic"])
    /// On a plan these say only how the item is drawn, not what it is.
    static let planSaysNothing: Set<String> = ["auto", "generic"]
    static let lightWords: Set<String> = [
        "lamp", "lamps", "light", "lights", "lighting", "lantern", "lanterns", "sconce", "sconces", "chandelier",
        "chandeliers", "pendant", "pendants", "bulb", "bulbs", "spotlight", "spotlights", "floodlight", "floodlights",
        "can", "cans", "recessed", "downlight", "downlights", "dome", "led", "tree", "christmas", "xmas",
        "nightlight", "nightlights"]
    /// These say light only loosely ("Tree Side Gate"), so they don't make a light of a gate, opener or garage door.
    static let softLightWords: Set<String> = ["can", "cans", "recessed", "dome", "led", "tree", "christmas", "xmas"]
    static let fanWords: Set<String> = ["fan", "fans"]
    static let plugWords: Set<String> = ["outlet", "outlets", "plug", "plugs"]
    static let coverWords: Set<String> = ["shade", "shades", "blind", "blinds", "curtain", "curtains", "drape", "drapes",
                                          "shutter", "shutters", "awning", "awnings"]
    static let lockWords: Set<String> = ["lock", "locks", "deadbolt", "deadbolts", "doorlock", "doorlocks", "smartlock",
                                         "smartlocks", "gatelock", "gatelocks", "padlock", "padlocks"]
    static let doorWords: Set<String> = ["door", "doors"]
    static let gateWords: Set<String> = ["gate", "gates", "opener", "openers", "garagedoor", "garagedoors"]
    static let garageWords: Set<String> = ["garage", "garages", "garagedoor", "garagedoors"]
    static let valveWords: Set<String> = ["valve", "valves", "sprinkler", "sprinklers", "siren", "sirens", "irrigation"]
    static let applianceWords: Set<String> = [
        "heater", "heaters", "pump", "pumps", "refrigerator", "refrigerators", "fridge", "fridges", "freezer", "freezers",
        "furnace", "furnaces", "boiler", "boilers", "sump"]
    /// Only in Indigo's model ("Motor, Class C", "Window Covering").
    static let motorWords: Set<String> = ["motor", "motors", "motorized"]
    static let coveringWords: Set<String> = ["covering", "coverings"]
    /// Words run together end in one of these ("Windowshade", "Frontdoor"), unless they end in an exception ("Theater").
    static let runTogether = [coverWords, valveWords, applianceWords, doorWords, lockWords, gateWords, coveringWords]
        .reduce(into: Set<String>()) { $0.formUnion($1) }.subtracting(["lock", "locks", "gate", "gates"])
    static let runTogetherExcept: Set<String> = ["theater", "theaters", "lampshade", "lampshades", "outdoor", "outdoors",
                                                 "indoor", "indoors"]
    static let lockSubtypes: Set<String> = ["lock", "doorlock", "deadbolt", "smartlock"]
    static let garageSubtypes: Set<String> = ["garagecontroller", "garagedoor", "garagedooropener", "garageopener", "garage"]
    static let coverSubtypes: Set<String> = ["blind", "blinds", "shade", "shades", "curtain", "windowcovering", "shutter", "awning"]
    static let otherSubtypes: Set<String> = ["valve", "siren", "sprinkler"]
    static let positiveSubtypes: Set<String> = ["bulb", "colorbulb", "colordimmer", "fan"]
    static let plugSubtypes: Set<String> = ["outlet", "plugin", "plug"]
    static let avPlugins: Set<String> = [CompanionPlugin.pluginID, CompanionPlugin.avPluginID]
    /// What keeps a switch out when it works one of these on a plan.
    static let works: Set<TagReach.Reason> = [.lock, .garage, .door, .cover, .motor, .valve, .appliance, .av]

    static func switchable(_ device: IndigoDevice) -> Bool { [.dimmer, .relay, .speedControl].contains(device.kind) }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }

    /// Lowercase, without what nobody sees: format characters (a zero-width space) and combining marks. Read one
    /// Unicode scalar at a time, as Python does; by `Character` a letter with a mark on it is another letter.
    private static func letters(_ text: String) -> [Unicode.Scalar] {
        text.lowercased().unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .format, .nonspacingMark, .enclosingMark: false
            default: true
            }
        }
    }

    /// The words of a name: letters only; a word run together also gives the word it ends in.
    static func words(_ text: String) -> Set<String> {
        let words = Set(letters(text).split(whereSeparator: { !isLetter($0) })
            .map { part in String(String.UnicodeScalarView(part)) })
        var ends = Set<String>()
        for word in words where !runTogetherExcept.contains(where: word.hasSuffix) {
            ends.formUnion(runTogether.filter(word.hasSuffix))
        }
        return words.union(ends)
    }

    /// What a name is about: the part in braces when it has some ("… by the back door {Porch Fans}").
    static func subject(_ name: String) -> String {
        let all = name.unicodeScalars
        guard let open = all.firstIndex(of: "{"), let close = all[open...].firstIndex(where: { $0 == "}" || $0 == "]" })
        else { return name }
        let inside = String(all[all.index(after: open)..<close])
        return words(inside).isEmpty ? name : inside
    }

    private static func subType(_ device: IndigoDevice) -> String {
        let last = device.subType.split(separator: ".", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        return String(String.UnicodeScalarView(letters(last).filter(isLetter)))
    }

    /// What Indigo's model says a device is, when it is something a tag must not switch.
    private static func problem(model: String) -> TagReach.Reason? {
        let words = words(model)
        func says(_ listed: Set<String>) -> Bool { !words.isDisjoint(with: listed) }
        if says(coverWords) || says(coveringWords) { return .cover }
        if says(lockWords) { return .lock }
        if says(valveWords) { return .valve }
        if says(garageWords) { return .garage }
        if says(doorWords) || says(gateWords) { return .door }
        return says(motorWords) && !says(fanWords) ? .motor : nil
    }

    /// One device of several in one box ("Multi Relay (ZEN16)"): switching the box's own works them all.
    private static func multiRelay(_ model: String) -> Bool {
        let words = words(model)
        return words.contains("multirelay") || words.contains("multi") && !words.isDisjoint(with: ["relay", "relays"])
    }

    /// What nothing a person said changes: Indigo's own word (its subtype or model), A/V equipment, and the plug it
    /// is watched through.
    private static func never(_ device: IndigoDevice, _ sub: String, powersAV: Bool) -> TagReach.Reason? {
        if device.isLockSubType || lockSubtypes.contains(sub) { return .lock }
        if garageSubtypes.contains(sub) { return .garage }
        if coverSubtypes.contains(sub) { return .cover }
        if otherSubtypes.contains(sub) { return .valve }
        if avPlugins.contains(device.pluginId) { return .av }
        return powersAV ? .avPower : problem(model: device.model)
    }

    /// Why a kind said by a person (or a plan) isn't switched by a tag; one this build doesn't know isn't.
    static func problem(kind: String) -> TagReach.Reason? {
        if reachedKinds.contains(kind) { return nil }
        switch DeviceStyle(rawValue: kind) {
        case .lock: return .lock
        case .garage: return .garage
        case .door: return .door
        case .shade, .blind: return .cover
        case .water: return .valve
        default: return .otherKind
        }
    }

    private enum Named { case valve, appliance, lock, cover, multi, garage, gate, door, garageName }

    /// What in a name keeps a device out, the surest first. A light or fan named after a door is a light or fan
    /// ("Front Door Light"); one named for a shade or a lock isn't, whatever else it says ("Light Filtering Shade").
    /// Valve, shade and lock words count outside the braces too ("Gas Valve {Fire Pit Light}"); the others only in
    /// what the name is about, since a switch is named for where it is ("… near back porch doors {Porch Fans}").
    private static func problems(name: String) -> [(Named, TagReach.Reason)] {
        let words = words(subject(name)), whole = Self.words(name)
        func says(_ listed: Set<String>) -> Bool { !words.isDisjoint(with: listed) }
        var found: [(Named, TagReach.Reason)] = []
        if !whole.isDisjoint(with: valveWords) { found.append((.valve, .valve)) }
        if says(applianceWords) { found.append((.appliance, .appliance)) }
        if !whole.isDisjoint(with: lockWords) { found.append((.lock, .lock)) }
        if !whole.isDisjoint(with: coverWords) { found.append((.cover, .cover)) }
        if words.contains("relays") { found.append((.multi, .multi)) }
        guard !says(lightWords.subtracting(softLightWords)), !says(fanWords) else { return found }
        if says(garageWords), says(doorWords) || says(gateWords) {
            found.append((.garage, .garage))
        } else if says(gateWords) {
            found.append((.gate, .door))
        } else if says(softLightWords) {
            return found
        } else if says(doorWords) {
            found.append((.door, .door))
        } else if says(garageWords), !says(plugWords) {
            found.append((.garageName, .garageName))
        }
        return found
    }

    /// Why a switchable device is left out, or nil when it may be reached. `plan`: the icons chosen for it, as
    /// stored. `asSwitch`: it is the wall switch of a light or fan, which already says what it works, so a switch
    /// nobody has described (or named only for its garage, or one relay of several) is fine.
    static func problem(_ device: IndigoDevice, confirmed: DeviceStyle?, plan: [String] = [], powersAV: Bool = false,
                        asSwitch: Bool = false) -> TagReach.Reason? {
        let sub = subType(device)
        let names = [device.indigoName, device.name]
        let said = names.map(problems(name:))
        if let reason = never(device, sub, powersAV: powersAV) {
            // The same device, said plainly where the name does ("Dining Room Shade", a motor to Indigo).
            return reason == .motor && said.joined().contains { $0.0 == .cover } ? .cover : reason
        }
        let kinds = [confirmed?.rawValue].compactMap { $0 }.filter { $0 != "auto" }
            + plan.filter { !$0.isEmpty && !planSaysNothing.contains($0) }
        if let reason = kinds.lazy.compactMap(problem(kind:)).first { return reason }
        let words = names.reduce(into: Set<String>()) { $0.formUnion(Self.words(subject($1))) }
        let named = !words.isDisjoint(with: lightWords.union(fanWords)), plug = !words.isDisjoint(with: plugWords)
        let isLight = !lightKinds.isDisjoint(with: kinds)
        let lit = isLight || kinds.contains("fan")
        for (code, reason) in said.joined() {
            // Whether what a person said counts against this in the name (see the top of `tag_reach.py`).
            let settled = switch code {
            case .valve, .garage, .gate: false
            case .appliance: isLight
            case .lock, .cover, .multi: lit && named
            case .door: lit || kinds.contains("outlet") && plug
            case .garageName: lit || asSwitch
            }
            if !settled { return reason }
        }
        if multiRelay(device.model), !lit, !named, !asSwitch { return .multi }
        if !kinds.isEmpty || asSwitch || device.kind == .speedControl || positiveSubtypes.contains(sub)
            || plugSubtypes.contains(sub) { return nil }
        return named || plug ? nil : .unknown
    }
}
