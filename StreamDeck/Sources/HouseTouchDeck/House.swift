import Foundation
import Observation
import IndigoHomeCore

/// The house as the keys see it: Indigo's live lists, with the names, kinds, wall switches and icons the family set in
/// House Touch. Reads only: nothing here is ever saved to the house.
@MainActor
final class House {
    let indigo: IndigoStore
    let companion: CompanionPlugin

    init(indigo: IndigoStore) {
        self.indigo = indigo
        companion = CompanionPlugin(indigo: indigo)
        if let kept = UserDefaults.standard.data(forKey: Self.namesKey), let names = try? JSONDecoder().decode(Names.self, from: kept) { take(names) }
    }

    /// Whether enough is known to work a device: Indigo's variables have been read once (a light behind a wall switch
    /// is worked through the switch, and the plans in there say so), and so have the kinds people confirmed, where the
    /// house keeps them and they can be had (a relay confirmed to be a lock asks first).
    var knowsDevices: Bool {
        if indigo.isDemo { return true }
        guard plansKnown || indigo.isFresh(.variable) else { return false }
        return !namesMissing || namesProblem != nil
    }

    /// Indigo has listed its devices once since the start (or since the connection was forgotten), so what an action group
    /// works can be looked up. Not asked anew after waking: what a device is doesn't change by that.
    var devicesListed: Bool {
        if indigo.isFresh(.device) { wereListed = true }
        return wereListed
    }
    private var wereListed = false

    /// The house keeps names and kinds, and they have never been read here.
    private var namesMissing: Bool { !namesKept && (companion.status?.versions["doc.names.all"] ?? 0) > 0 }

    /// Doors, garage doors and locks ask for a second press. So does any ordinary relay or dimmer while what the family
    /// said about it couldn't be read: one of them may be a lock.
    func asks(_ facts: DeviceFacts) -> Bool {
        facts.needsConfirmation || namesMissing && DeviceStyle.isGeneric(facts.device)
    }

    /// What a device is, is only a guess: an ordinary relay or dimmer that nobody has said anything about, neither under
    /// "What is this?" nor with an icon on a plan. Only where the app could say it for everyone, which takes the House
    /// Touch plugin in Indigo.
    func isGuessed(_ facts: DeviceFacts) -> Bool {
        companion.status != nil && !namesMissing && DeviceStyle.isGeneric(facts.fixture) && DeviceKinds.kind(for: facts.fixture.id) == nil
            && (placements[facts.fixture.id]?.style ?? .auto) == .auto
            && DeviceStyle.safety(subType: facts.fixture.subType, lockProperty: facts.fixture.isLockSubType) == nil
    }

    // MARK: - What the plans say about a device

    /// Each device's marker on the shared plans: its icon, the wall switch it works through, open and closed reversed.
    /// Read from Indigo's variable, not through the app's plan store, which may save.
    private var placements: [Int: Placement] = [:]
    private var planRead: String?

    private var plansKnown = false

    private func readPlans() {
        guard indigo.isFresh(.variable) else { return }
        plansKnown = true
        let json = indigo.variable(named: "floorplan_layout")?.value ?? ""
        guard json != planRead else { return }
        planRead = json
        // A plan that can't be read leaves the last good one: a light behind a wall switch stays behind it.
        guard !json.isEmpty, let layout = try? JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8)) else { return }
        var found: [Int: Placement] = [:]
        for area in layout.areas {
            for placement in area.placements where placement.kind == .device && found[placement.objectId] == nil {
                found[placement.objectId] = placement
            }
        }
        placements = found
    }

    /// The device with everything the family said about it.
    func facts(_ id: Int?) -> DeviceFacts? {
        if !plansKnown { readPlans() }
        guard let id, indigo.devices[id] != nil else { return nil }
        if let known = remembered?[id] { return known }
        let placement = placements[id] ?? Placement(kind: .device, objectId: id, x: 0, y: 0)
        // Nil also when the wall switch is gone from Indigo: the light itself is never commanded instead.
        let facts = DeviceFacts.make(placement: placement, indigo: indigo)
        if remembered != nil { remembered?[id] = facts }
        return facts
    }

    private var remembered: [Int: DeviceFacts]?

    /// While all keys are drawn, what each device is gets worked out once: going by its name is the slow part, and every
    /// key asks several times. Only for work that nothing from Indigo can come in between.
    func rememberingFacts(_ work: () -> Void) {
        remembered = [:]
        work()
        remembered = nil
    }

    // MARK: - Names and kinds (the House Touch plugin in Indigo, when there is one)

    private struct Names: Codable {
        var aliases: [String: String]?
        var kinds: [String: String]?
    }

    /// The last names read, kept so a lock is a lock from the first press after a restart.
    private static let namesKey = "houseNames"
    private var namesKept = false

    private func take(_ names: Names) {
        var aliases: [Int: String] = [:], kinds: [Int: DeviceStyle] = [:]
        for (key, value) in names.aliases ?? [:] where !value.isEmpty { if let id = Int(key) { aliases[id] = value } }
        for (key, value) in names.kinds ?? [:] { if let id = Int(key), let style = DeviceStyle(rawValue: value), style != .auto { kinds[id] = style } }
        DeviceAliases.set(aliases)
        DeviceKinds.set(kinds)
        namesKept = true
    }

    /// Nothing of the old house stays after the connection is forgotten.
    func forget() {
        Recent.forget()
        UserDefaults.standard.removeObject(forKey: Self.namesKey)
        DeviceAliases.set([:])
        DeviceKinds.set([:])
        namesKept = false
        namesVersion = 0
        namesAsked = nil
        namesProblem = nil
        firstAsked = nil
        wereListed = false
        UserDefaults.standard.removeObject(forKey: Self.groupsKey)
        groupDevices = nil
        groupsTried = false
        companion.forgetActionGroupDevices()
        placements = [:]
        planRead = nil
        plansKnown = false
        shadeTriggers = [:]
        wholeHouseVariables = []
        triggersAsked = nil
    }

    /// A plugin that takes the question and never answers counts as one that can't be asked after this long.
    var answerSeconds: TimeInterval = 5
    private var firstAsked: Date?
    /// How soon something that couldn't be read is asked for again.
    var retrySeconds: TimeInterval = 5
    /// Asks for a refresh after this many seconds.
    var again: (Double) -> Void = { _ in }
    private var namesVersion = 0
    private var namesAsked: (version: Int, at: Date)?
    /// Why the names couldn't be read from the plugin, or nil.
    private(set) var namesProblem: String?

    private func readNames() {
        guard let version = companion.status?.versions["doc.names.all"], version != namesVersion else { return }
        if let asked = namesAsked, asked.version == version, Date().timeIntervalSince(asked.at) < retrySeconds { return }
        namesAsked = (version, Date())
        Task {
            do {
                let doc = try await companion.doc(kind: "names", id: "all")
                let names = try JSONDecoder().decode(Names.self, from: Data(doc.json.utf8))
                take(names)
                if let data = try? JSONEncoder().encode(names) { UserDefaults.standard.set(data, forKey: Self.namesKey) }
                namesVersion = doc.version
                namesProblem = nil
                indigo.namesChanged()
            } catch {
                namesProblem = error.localizedDescription
                indigo.namesChanged()
                again(retrySeconds + 0.1)
            }
        }
    }

    // MARK: - Shades worked through Indigo's variables

    /// Which shades each shade variable's triggers move, for each value, as the plugin read them from Indigo.
    var shadeTriggers: [String: [String: [Int]]] = [:]
    /// The all-shades variables, which set the rooms' variables.
    var wholeHouseVariables: Set<String> = []
    private var triggersAsked: (plugin: String, at: Date)?

    private func readShadeTriggers() {
        guard let status = companion.status else { return }
        if let asked = triggersAsked, asked.plugin == status.plugin,
           !shadeTriggers.isEmpty || Date().timeIntervalSince(asked.at) < 120 { return }
        triggersAsked = (status.plugin, Date())
        Task {
            guard let known = try? await companion.shadeVariables() else { return }
            shadeTriggers = known.variables
            wholeHouseVariables = Set((known.rooms ?? [:]).keys)
            indigo.namesChanged()
        }
    }

    /// The house's shade variables offered in the panel.
    var shadeVariables: [IndigoVariable] {
        indigo.variables.values.filter(movesShades)
    }

    /// Only what the House Touch plugin read from the house's triggers. Until its first answer, a name like the
    /// plugin's own houses use counts too, so a press straight after a start still waits; never without the plugin.
    func movesShades(_ variable: IndigoVariable) -> Bool {
        if shadeTriggers[variable.name] != nil { return true }
        return companion.status != nil && shadeTriggers.isEmpty && variable.name.lowercased().contains("desiredshadestate")
    }

    // MARK: - Devices an action group works

    private static let groupsKey = "houseGroupDevices"
    /// Every group's devices as last read, kept so a group that opens a lock is known from the first press.
    private var groupDevices: [Int: [Int]]? = (UserDefaults.standard.dictionary(forKey: groupsKey) as? [String: [Int]])
        .map { Dictionary($0.compactMap { key, value in Int(key).map { ($0, value) } }, uniquingKeysWith: { $1 }) }
    private var groupsTried = false

    /// Nothing can be known without the House Touch plugin in Indigo (or with one from before it told), and nothing
    /// is missing once it has answered.
    private var groupsMissing: Bool {
        guard groupDevices == nil, let plugin = companion.status?.plugin else { return false }
        return plugin.compare("0.15.1", options: .numeric) != .orderedAscending
    }
    /// What the groups work is known, or was asked for in vain, and what those devices are.
    var knowsGroups: Bool { devicesListed && (!groupsMissing || groupsTried) }

    /// A press of this group's key counts as one of a door: it works one, or the key's chosen devices have one, or the
    /// plugin couldn't say, or it works something Indigo didn't list, which may be anything.
    ///
    /// The person's "Ask before running" comes on top: on, it always asks; off, it runs on one press unless the group is
    /// known to work a lock. Left automatic where nobody can tell what the group works (no House Touch plugin in
    /// Indigo, or one from before it told), the group's name decides: one that mentions a lock, door, garage or gate asks.
    func asks(group: Int, chosen: [Int], askFirst: Bool? = nil) -> Bool {
        let worked = groupDevices?[group] ?? []
        if groupsMissing || worked.contains(where: { facts($0) == nil }) || (worked + chosen).compactMap(facts).contains(where: asks) { return true }
        if let askFirst { return askFirst }
        return !groupContentsKnown && Self.soundsLikeADoor(indigo.actionGroups[group]?.name ?? "")
    }

    /// What each action group works has been read from the House Touch plugin (now or before, kept on this Mac).
    var groupContentsKnown: Bool { groupDevices != nil }

    /// A group's name that may open something: a word starting with lock, unlock, door, garage or gate.
    static func soundsLikeADoor(_ name: String) -> Bool {
        name.lowercased().split(whereSeparator: { !$0.isLetter }).contains { word in
            ["lock", "unlock", "door", "garage", "gate"].contains { word.hasPrefix($0) }
        }
    }

    /// Everything a group works, with the devices chosen on the key.
    func everything(group: Int, chosen: [Int]) -> Set<Int> { Set((groupDevices?[group] ?? []) + chosen) }

    private var groupNews = 0
    private var askingLater: Task<Void, Never>?

    private func readGroups() {
        if groupNews != indigo.actionGroupNews {
            groupNews = indigo.actionGroupNews
            companion.askAgainForActionGroupDevices()
            // The plugin reads Indigo's database, and nothing says how soon Indigo writes a change there.
            askingLater?.cancel()
            askingLater = Task { [weak self] in
                for wait in [10.0, 50] {
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled, let self else { return }
                    self.companion.askAgainForActionGroupDevices()
                    self.again(0)
                }
            }
        }
        Task {
            await companion.refreshActionGroupDevices(retry: retrySeconds)
            if companion.actionGroupDevicesRead {
                guard groupDevices != companion.actionGroupDevices else { return }
                groupDevices = companion.actionGroupDevices
                UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: companion.actionGroupDevices.map { (String($0.key), $0.value) }), forKey: Self.groupsKey)
                indigo.namesChanged()
            } else if !groupsTried, companion.isAvailable {
                groupsTried = true
                indigo.namesChanged()
                again(retrySeconds + 0.1)
            } else if groupsMissing {
                again(retrySeconds + 0.1)
            }
        }
    }

    /// The devices a group works that a key can watch.
    func devicesWorked(by group: Int?) -> [Int] {
        (group.flatMap { groupDevices?[$0] } ?? []).filter { id in
            facts(id).map { $0.canToggle && $0.device.kind != .thermostat } ?? false
        }
    }

    /// Reads what else changed, after something in Indigo did.
    func refresh() {
        readPlans()
        guard indigo.isConnected, companion.isAvailable else { firstAsked = nil; return }
        if firstAsked == nil {
            firstAsked = Date()
            again(answerSeconds + 0.1)
        } else if Date().timeIntervalSince(firstAsked!) >= answerSeconds {
            if namesMissing, namesProblem == nil { namesProblem = "The House Touch plugin in Indigo doesn\u{2019}t answer." }
            if groupsMissing { groupsTried = true }
        }
        readNames()
        readShadeTriggers()
        readGroups()
    }

    /// Calls `changed` once for the next change to anything a key can show. `companion.actionGroupDevices` included.
    func watch(_ changed: @escaping @Sendable () -> Void) {
        withObservationTracking {
            _ = indigo.devices
            _ = indigo.variables
            _ = indigo.actionGroups
            _ = indigo.deviceFolders
            _ = indigo.actionFolders
            _ = indigo.variableFolders
            _ = indigo.state
            _ = indigo.isFresh(.device)
            _ = companion.actionGroupDevices
        } onChange: { changed() }
    }
}

/// Where shades are, in the words Up and Down.
enum ShadeRules {
    /// A shade open by no more than this counts as closed: a closed one can report a percent or two. Anything above
    /// counts as up, so a shade an action group leaves half open on purpose is up like the ones beside it.
    static let closedUpTo = InPlace.closedUpTo

    enum State: Equatable { case up, down, mixed, unknown }

    /// 0 closed to 100 open, as the app's Shade widget works it out; nil without a reading.
    @MainActor static func percentOpen(_ facts: DeviceFacts) -> Int? { InPlace.percentOpen(facts) }

    /// To the nearest 5: a shade that reports 51 one time and 50 the next is in the same place.
    static func shown(_ height: Int) -> Int { InPlace.nearestFive(height) }

    /// What a shade variable's value means ("open", "closed", "mixed" or a height of its own).
    static func state(value: String) -> State {
        switch value.trimmingCharacters(in: .whitespaces).lowercased() {
        case "": return .unknown
        case "open": return .up
        case "closed": return .down
        case "mixed": return .mixed
        case let other: return Int(other).map { $0 > closedUpTo ? .up : .down } ?? .up
        }
    }

    /// The height to draw for a value: anything but open, closed and a number is half open.
    static func height(value: String) -> Int? {
        switch state(value: value) {
        case .unknown: return nil
        case .down: return 0
        case .up where value.trimmingCharacters(in: .whitespaces).lowercased() == "open": return 100
        case .up, .mixed: return Int(value.trimmingCharacters(in: .whitespaces)).map(shown) ?? 50
        }
    }

    /// How to move these shades: through a room's variable where it moves nothing but chosen shades, so the room's wall
    /// switch stays in step, and the rest one by one.
    static func route(_ shades: [Int], up: Bool, triggers: [String: [String: [Int]]], skipping wholeHouse: Set<String>)
        -> (variables: [String], direct: [Int]) {
        let value = up ? "open" : "closed"
        var left = Set(shades), chosen: [String] = []
        // The biggest room first, and by name where two are as big, so the same key always goes the same way.
        let rooms = triggers.filter { !wholeHouse.contains($0.key) }.compactMap { name, values -> (String, Set<Int>)? in
            guard let moved = values[value], !moved.isEmpty else { return nil }
            return (name, Set(moved))
        }.sorted { $0.1.count != $1.1.count ? $0.1.count > $1.1.count : $0.0 < $1.0 }
        for (name, moved) in rooms where moved.isSubset(of: left) {
            chosen.append(name)
            left.subtract(moved)
        }
        return (chosen.sorted(), shades.filter(left.contains))
    }
}

/// A fan's speeds. Indigo's usual fan has Low, Medium and High at a third, two thirds and full.
struct FanSpeeds: Equatable {
    /// Speeds above off.
    let count: Int

    @MainActor init?(_ facts: DeviceFacts) {
        guard facts.device.kind == .speedControl else { return nil }
        // The number of speeds with off in it, where the device says so.
        let told = facts.device.raw["speedIndexCount"]?.int ?? 4
        count = min(max(told - 1, 1), 20)
    }

    init(count: Int) { self.count = count }

    func level(_ speed: Int) -> Int { Int((Double(min(max(speed, 0), count)) * 100 / Double(count)).rounded()) }

    /// The speed a level belongs to; anything above 0 is at least the lowest.
    func speed(level: Int) -> Int {
        level <= 0 ? 0 : min(max(Int((Double(level) * Double(count) / 100).rounded()), 1), count)
    }

    func words(_ speed: Int) -> String {
        guard speed > 0 else { return "Off" }
        switch count {
        case 1: return "On"
        case 2: return speed == 1 ? "Low" : "High"
        case 3: return ["Low", "Medium", "High"][min(speed, 3) - 1]
        default: return "Speed \(speed)"
        }
    }
}
