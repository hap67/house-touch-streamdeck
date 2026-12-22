import Foundation
import IndigoHomeCore

/// One thing sent to Indigo.
enum Order: Equatable {
    /// On or off as the app shows it: up for a shade, locked for a lock.
    case set(device: Int, active: Bool)
    case level(device: Int, Int)
    case run(group: Int)
    case variable(Int, String)
    /// "mixed" first and the value a second later: a variable that already has the value starts no trigger in Indigo.
    case variableAgain(Int, String)

    /// The feed that carries it.
    var feed: IndigoStore.Feed {
        switch self {
        case .set, .level: return .device
        case .run: return .action
        case .variable, .variableAgain: return .variable
        }
    }
}

/// What a press comes to, worked out from the state at that moment.
enum Decision: Equatable {
    /// `moving`: the shades it sets off, and whether up.
    case act([Order], moving: Moving? = nil)
    /// A door, garage door or lock, or an action group with one: only on a second press. The words: "unlock".
    case confirm(String, [Order])
    /// Nothing can be sent.
    case refuse

    struct Moving: Equatable {
        var shades: [Int] = []
        /// The shade variables that move them, where it is done that way.
        var variables: [Int] = []
        /// Nil where that isn't known, or some go up and some down.
        var up: Bool?
    }
}

@MainActor
struct PressRules {
    let house: House
    /// The level a light or fan was just set to from a key or dial, before Indigo has reported it.
    var expectedLevel: (Int) -> Int? = { _ in nil }
    /// On or up, as a key just switched the device, until Indigo has reported it. For shades, while they may still be on
    /// their way.
    var expectedState: (Int) -> Bool? = { _ in nil }

    // MARK: - What a key is about

    /// The key's devices, or nil while one of them isn't in Indigo: it would be left behind without a word.
    func facts(_ settings: KeySettings) -> [DeviceFacts]? {
        let found = settings.devices.compactMap(house.facts)
        return found.isEmpty || found.count != settings.devices.count ? nil : found
    }

    /// A key that only shows what its device measures: nothing is ever sent.
    func isReading(_ settings: KeySettings) -> Bool {
        guard settings.what == .device, let first = facts(settings)?.first else { return false }
        return settings.press == .read || !first.canToggle
    }

    /// Whether the key counts as a door: a second press, never from a multi-action, and never kept for a connection.
    func asks(_ settings: KeySettings) -> Bool {
        switch settings.what {
        case .device: return !isReading(settings) && settings.devices.compactMap(house.facts).contains(where: house.asks)
        case .group: return settings.group.map { house.asks(group: $0, chosen: settings.lit.map(\.id), askFirst: settings.askFirst) } ?? false
        case .variable: return false
        }
    }

    /// The feeds that must have sent their lists on this connection before the press is worked out.
    func feeds(_ settings: KeySettings) -> [IndigoStore.Feed] {
        switch settings.what {
        case .device: return settings.devices.compactMap(house.facts).contains { $0.style.semantics == .position } ? [.device, .variable] : [.device]
        case .group: return [.action]
        case .variable: return [.variable]
        }
    }

    // MARK: - How the devices are

    struct Shown: Equatable {
        enum State: Equatable { case on, off, mixed, unknown }
        var state: State
        var on: Int
        var count: Int
        /// They are all shades: Up and Down instead of On and Off, and where each one is.
        var heights: [Int]?
        var silent: Int
    }

    /// `expected`: with what was just sent, as far as Indigo hasn't reported it.
    func shown(_ devices: [DeviceFacts], expected: Bool = false) -> Shown {
        let known = devices.compactMap { facts in
            (expected ? expectedLevel(facts.fixture.id).map { $0 > 0 } ?? expectedState(facts.fixture.id) : nil) ?? Self.active(facts)
        }
        let on = known.filter { $0 }.count
        let state: Shown.State = known.count < devices.count ? .unknown : on == 0 ? .off : on == devices.count ? .on : .mixed
        return Shown(state: state, on: on, count: devices.count,
                     heights: devices.allSatisfy { $0.style.semantics == .position } ? devices.compactMap(ShadeRules.percentOpen) : nil,
                     silent: devices.filter { !$0.device.errorState.isEmpty }.count)
    }

    /// On, up, open, locked: as the app shows it. A shade part of the way up is up. Nil when Indigo doesn't say.
    static func active(_ facts: DeviceFacts) -> Bool? { InPlace.active(facts) }

    /// A shade's height, or a light's or fan's level, 0 while it is off. Nil for what is only on or off.
    static func level(_ facts: DeviceFacts) -> Int? { InPlace.level(facts) }

    /// Switched off in Indigo itself, which then neither works it nor hears from it.
    static func disabled(_ devices: [DeviceFacts]) -> Bool { devices.contains { !$0.fixture.enabled || !$0.device.enabled } }

    /// A shade a dial can be turned to a height for, and then pressed.
    static func aims(_ facts: DeviceFacts) -> Bool {
        facts.style.semantics == .position && facts.level != nil && !facts.isReadOnly && !facts.needsConfirmation
    }

    static func dims(_ facts: DeviceFacts) -> Bool {
        facts.canToggle && facts.level != nil && facts.style.semantics == .power && !facts.needsConfirmation && FanSpeeds(facts) == nil
    }

    func speed(_ facts: DeviceFacts, _ speeds: FanSpeeds) -> Int {
        speeds.speed(level: levelNow(facts))
    }

    /// Where the next step counts from: what was just sent, until Indigo has reported it.
    func levelNow(_ facts: DeviceFacts) -> Int {
        expectedLevel(facts.fixture.id) ?? (expectedState(facts.fixture.id) == false ? 0 : Self.level(facts) ?? 0)
    }

    // MARK: - Lit

    /// How far a level may be from the one asked for: a shade set to 50 reports 51.
    static let tolerance = InPlace.tolerance

    /// Whether things are as this key makes them, or on, for one that toggles. Nil for a key that has no such light. A
    /// device that doesn't answer is never taken as in place.
    func isLit(_ settings: KeySettings) -> Bool? {
        switch settings.what {
        case .device:
            guard let devices = facts(settings), !isReading(settings) else { return nil }
            let shown = shown(devices)
            if shown.silent > 0 || Self.disabled(devices) { return false }
            switch settings.press {
            case .toggle, .on, .brighter, .dimmer, .nextSpeed: return shown.state == .on
            case .off: return shown.state == .off
            case .level: return devices.allSatisfy { Self.isAt(settings.level, $0) }
            case .speed: return FanSpeeds(devices[0]).map { $0.speed(level: Self.level(devices[0]) ?? 0) == min(settings.speed, $0.count) } ?? false
            case .read, .unknown: return nil
            }
        case .group: return settings.group == nil || settings.lit.isEmpty ? nil : isAsChosen(settings.lit)
        case .variable:
            guard let variable = settings.variable.flatMap({ house.indigo.variables[$0] }) else { return nil }
            if !settings.lit.isEmpty { return isAsChosen(settings.lit) }
            return settings.value.map { Self.has(variable.value, $0, not: settings.otherValue) }
        }
    }

    /// "Lit when": every one of these devices is as it was chosen, by Core's rule (`InPlace`), the dashboard's On / Off
    /// widget's too.
    private func isAsChosen(_ lit: [KeySettings.Left]) -> Bool {
        lit.allSatisfy { InPlace.isInPlace($0, house.facts($0.id)) }
    }

    /// A variable's value and one typed on a key: "Open" typed for Indigo's "open" is the same thing.
    static func same(_ value: String, _ typed: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(typed.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    /// Whether a variable has a key's value, and not its second one. Exactly the same comes first: the two may differ in
    /// nothing but capitals.
    static func has(_ now: String, _ value: String, not other: String?) -> Bool {
        now == value || now != other && same(now, value)
    }

    private static func isAt(_ level: Int, _ facts: DeviceFacts) -> Bool { InPlace.isAt(level, facts) }

    /// The devices as they are now, for "Use How They Are Now". A shade's height goes to the nearest 5.
    func asTheyAre(_ devices: [Int]) -> [KeySettings.Left] {
        devices.compactMap { id in
            guard let facts = house.facts(id), var now = InPlace.asItIs(facts) else { return nil }
            now.id = id
            return now
        }
    }

    // MARK: - What a press sends

    func decide(_ settings: KeySettings) -> Decision {
        switch settings.what {
        case .device: return device(settings)
        case .group:
            guard let id = settings.group, house.indigo.actionGroups[id] != nil else { return .refuse }
            if asks(settings) { return .confirm("run it", [.run(group: id)]) }
            let through = throughVariables(settings)
            guard !through.variables.isEmpty else { return .act([.run(group: id)]) }
            let up = Set(settings.lit.filter { through.shades.contains($0.id) }.map { ($0.level ?? ($0.on ? 100 : 0)) > ShadeRules.closedUpTo })
            return .act([.run(group: id)], moving: .init(shades: through.shades, variables: through.variables, up: up.count == 1 ? up.first : nil))
        case .variable: return variable(settings)
        }
    }

    /// Whether a press switches on (raises, opens, locks). With some on and some off they all go on; the key says so.
    /// While shades are on their way from a key, the opposite is of where they are going.
    func goesOn(_ settings: KeySettings, _ devices: [DeviceFacts]) -> Bool? {
        switch settings.press {
        case .on: return true
        case .off: return false
        default:
            let state = shown(devices, expected: true).state
            return state == .unknown ? nil : state != .on
        }
    }

    private func device(_ settings: KeySettings) -> Decision {
        guard let devices = facts(settings), !isReading(settings), !Self.disabled(devices) else { return .refuse }
        switch settings.press {
        case .toggle, .on, .off:
            guard devices.allSatisfy(\.canToggle), let on = goesOn(settings, devices) else { return .refuse }
            let shades = devices.filter { $0.style.semantics == .position }.map(\.fixture.id)
            let (moved, variables) = move(shades, up: on)
            let orders = moved + settings.devices.filter { !shades.contains($0) }.map { .set(device: $0, active: on) }
            if let door = devices.first(where: house.asks) { return .confirm(Self.verb(door, on), orders) }
            return .act(orders, moving: shades.isEmpty ? nil : .init(shades: shades, variables: variables, up: on))
        case .level:
            // A shade's height comes only from a dial turned to it and then pressed (`Engine.aim`).
            let shades = devices.filter { $0.style.semantics == .position }.map(\.fixture.id)
            guard devices.allSatisfy({ Self.dims($0) || Self.aims($0) }), !devices.contains(where: house.asks) else { return .refuse }
            return .act(settings.devices.map { .level(device: $0, settings.level) },
                        moving: shades.isEmpty ? nil : .init(shades: shades, up: nil))
        case .brighter, .dimmer:
            guard devices.allSatisfy(Self.dims), !devices.contains(where: house.asks) else { return .refuse }
            let step = settings.press == .brighter ? settings.step : -settings.step
            return .act(devices.map { .level(device: $0.fixture.id, Self.stepped(levelNow($0), by: step)) })
        case .nextSpeed, .speed:
            guard devices.count == 1, !house.asks(devices[0]), let speeds = FanSpeeds(devices[0]) else { return .refuse }
            let now = speed(devices[0], speeds)
            let next = settings.press == .speed ? settings.speed : now >= speeds.count ? 0 : now + 1
            return .act([.level(device: settings.devices[0], speeds.level(next))])
        case .read, .unknown: return .refuse
        }
    }

    static func verb(_ facts: DeviceFacts, _ active: Bool) -> String {
        switch facts.style.semantics {
        case .lock: return active ? "lock" : "unlock"
        case .openAlert, .position: return active ? "open" : "close"
        case .power, .info: return active ? "turn on" : "turn off"
        }
    }

    static func stepped(_ level: Int, by step: Int) -> Int { min(max(level + step, 0), 100) }

    /// Turning a dial sends the level it has reached.
    func decideLevel(_ device: Int, _ level: Int) -> Decision {
        guard let facts = house.facts(device), !facts.isReadOnly, !house.asks(facts), !Self.disabled([facts]), facts.style.semantics == .power,
              facts.level != nil else { return .refuse }
        return .act([.level(device: device, level)])
    }

    // MARK: - Shades and their variables

    /// Through a room's variable where that moves nothing but these shades, so the room's wall switch stays in step.
    private func move(_ shades: [Int], up: Bool) -> (orders: [Order], variables: [Int]) {
        guard !shades.isEmpty else { return ([], []) }
        let value = up ? "open" : "closed"
        let route = ShadeRules.route(shades, up: up, triggers: house.shadeTriggers, skipping: house.wholeHouseVariables)
        var orders: [Order] = [], variables: [Int] = [], missing = Set<Int>()
        for name in route.variables {
            if let variable = house.indigo.variable(named: name) {
                orders.append(order(variable, value))
                variables.append(variable.id)
            } else {
                missing.formUnion(house.shadeTriggers[name]?[value] ?? [])
            }
        }
        orders += shades.filter { route.direct.contains($0) || missing.contains($0) }.map { .set(device: $0, active: up) }
        return (orders, variables)
    }

    /// Setting the value the variable already has starts nothing in Indigo, so it goes through "mixed" (owner, 11
    /// December 2026), except where a trigger acts on "mixed" itself.
    private func order(_ variable: IndigoVariable, _ value: String) -> Order {
        Self.same(variable.value, value) && value != "mixed" && house.shadeTriggers[variable.name]?["mixed"] == nil
            ? .variableAgain(variable.id, value) : .variable(variable.id, value)
    }

    /// The shade variables a key sets, and the shades Indigo's triggers move for them. Only these keys wait for shades to
    /// finish: two opposite values close together can make the house's triggers set each other off without end. A key
    /// that moves shades directly, or through an action group no variable is behind, has no such trouble.
    func throughVariables(_ settings: KeySettings) -> (variables: [Int], shades: [Int]) {
        let names: [String]
        switch settings.what {
        case .device:
            let shades = settings.devices.compactMap(house.facts).filter { $0.style.semantics == .position }.map(\.fixture.id)
            names = shades.isEmpty ? [] : [true, false].flatMap {
                ShadeRules.route(shades, up: $0, triggers: house.shadeTriggers, skipping: house.wholeHouseVariables).variables
            }
        case .variable: names = settings.variable.flatMap { house.indigo.variables[$0] }.map { house.movesShades($0) ? [$0.name] : [] } ?? []
        case .group:
            // Which way a group moves them, Indigo's data doesn't say here: one that works all the shades of a variable
            // is taken to set it.
            let worked = settings.group.map { house.everything(group: $0, chosen: settings.lit.map(\.id)) } ?? []
            names = house.shadeTriggers.filter { _, values in
                let moved = Set(values.values.joined())
                return !moved.isEmpty && moved.isSubset(of: worked)
            }.map(\.key)
        }
        let known = Set(names).compactMap { house.indigo.variable(named: $0) }
        return (known.map(\.id).sorted(), shades(of: known))
    }

    func shades(of variables: [IndigoVariable]) -> [Int] {
        Set(variables.flatMap { (house.shadeTriggers[$0.name] ?? [:]).values.joined() }).sorted()
    }

    // MARK: - Variables

    private func variable(_ settings: KeySettings) -> Decision {
        guard let variable = settings.variable.flatMap({ house.indigo.variables[$0] }), !variable.readOnly,
              !Self.isAppVariable(variable.name), let next = nextValue(settings, variable) else { return .refuse }
        guard house.movesShades(variable) else { return .act([.variable(variable.id, next)]) }
        return .act([order(variable, next)], moving: .init(shades: shades(of: [variable]), variables: [variable.id], up: ShadeRules.state(value: next) != .down))
    }

    func nextValue(_ settings: KeySettings, _ variable: IndigoVariable) -> String? {
        settings.value.map { value in settings.otherValue.flatMap { Self.has(variable.value, value, not: $0) ? $0 : nil } ?? value }
    }

    /// House Touch's own variables hold its plans: never shown or set here.
    static func isAppVariable(_ name: String) -> Bool { name.hasPrefix("floorplan_") || name.hasPrefix("indigo_home_") }
}
