import Foundation

/// One device as something should leave it: at a level (a light's brightness, a shade's height, 0 to 100), or else
/// only on or off. The Stream Deck's "Lit when" entries and the dashboard's On / Off widget's levels.
public struct WantedState: Equatable, Sendable {
    public var id: Int
    public var level: Int?
    public var on: Bool

    public init(id: Int, level: Int? = nil, on: Bool = false) {
        self.id = id
        self.level = level.map { min(max($0, 0), 100) }
        self.on = on
    }

    /// As stored, the same on a Stream Deck key and in a dashboard widget: `{"id": 12, "level": 50}` or
    /// `{"id": 12, "on": true}`. Anything else is nil.
    public init?(json: JSONValue) {
        guard let id = json["id"]?.int, id > 0 else { return nil }
        if let level = json["level"]?.int { self.init(id: id, level: level) }
        else if let on = json["on"]?.bool { self.init(id: id, on: on) }
        else { return nil }
    }

    public var json: JSONValue {
        if let level { return .object(["id": .number(Double(id)), "level": .number(Double(level))]) }
        return .object(["id": .number(Double(id)), "on": .bool(on)])
    }

    /// A list as stored: the first entry for a device counts, at most 60.
    public static func list(_ json: JSONValue?) -> [WantedState] {
        var seen = Set<Int>()
        return (json?.array ?? []).prefix(60).compactMap(WantedState.init(json:)).filter { seen.insert($0.id).inserted }
    }
}

/// Whether devices are as something should leave them: one rule for a Stream Deck action group key ("lit while all
/// are so") and the dashboard's On / Off widget ("3 of 5 on"). Owner, 17 December 2026.
///
/// - Where a level is given, the device must be within `tolerance` of it (a shade set to 50 reports 51); a light at
///   3% is on however little, so 0 and anything above 0 differ, except for shades, a closed one of which may report
///   a percent or two.
/// - Otherwise only on or off counts, as the app shows it: a shade part of the way up is up.
/// - A device that doesn't answer (Indigo's error state) or is disabled is never in place: what Indigo shows for it
///   is only what was last sent.
@MainActor
public enum InPlace {
    /// How far a level may be from the one asked for.
    public nonisolated static let tolerance = 5
    /// A shade open by no more than this counts as closed.
    public nonisolated static let closedUpTo = 5

    /// 0 closed to 100 open, as the Shade widget works it out; nil without a reading.
    public static func percentOpen(_ facts: DeviceFacts) -> Int? {
        if let level = facts.level {
            let on = facts.device.onState ?? (level > 0)
            let value = min(max(on ? level : 0, 0), 100)
            return facts.invert ? 100 - value : value
        }
        return facts.device.onState.map { $0 != facts.invert ? 100 : 0 }
    }

    /// On, up, open, locked: as the app shows it. Nil when Indigo doesn't say.
    public static func active(_ facts: DeviceFacts) -> Bool? {
        switch facts.style.semantics {
        case .position: return percentOpen(facts).map { $0 > closedUpTo }
        case .power:
            // A Device Group is on when all its members are (`IndigoStore.groupCount`), whatever Indigo's own rule.
            if let group = facts.look.group { return group.allOn }
            return facts.device.onState
        case .info: return facts.device.onState
        case .openAlert, .lock: return facts.device.onState.map { $0 != facts.invert }
        }
    }

    /// A shade's height, or a light's or fan's level, 0 while it is off. Nil for what is only on or off.
    public static func level(_ facts: DeviceFacts) -> Int? {
        if facts.style.semantics == .position { return percentOpen(facts) }
        return facts.level.map { facts.device.onState == false ? 0 : $0 }
    }

    /// Whether Indigo hears from it: no error state, and neither it nor the switch it works through disabled.
    public static func answers(_ facts: DeviceFacts) -> Bool {
        facts.device.errorState.isEmpty && facts.fixture.errorState.isEmpty && facts.fixture.enabled && facts.device.enabled
    }

    public static func isAt(_ level: Int, _ facts: DeviceFacts) -> Bool {
        guard let now = Self.level(facts) else { return false }
        if facts.style.semantics != .position, (now == 0) != (level == 0) { return false }
        return abs(now - level) <= tolerance
    }

    /// Whether one device is as wanted. Nil facts (not in Indigo) is never in place.
    public static func isInPlace(_ wanted: WantedState, _ facts: DeviceFacts?) -> Bool {
        guard let facts, answers(facts) else { return false }
        if let level = wanted.level { return isAt(level, facts) }
        if wanted.on == false, let group = facts.look.group, facts.style.semantics == .power { return group.on == 0 }
        return active(facts) == wanted.on
    }

    /// Whether a device is on as the On / Off widget counts it: as wanted where a state is given, else on (active).
    public static func isOn(_ facts: DeviceFacts?, wanted: WantedState?) -> Bool {
        guard let facts else { return false }
        return isInPlace(wanted ?? WantedState(id: facts.fixture.id, on: true), facts)
    }

    /// Whether a device is surely off: it answers and isn't active.
    public static func isOff(_ facts: DeviceFacts?) -> Bool {
        guard let facts, answers(facts) else { return false }
        if let group = facts.look.group, facts.style.semantics == .power { return group.on == 0 }
        return active(facts) == false
    }

    /// A device as it is now, for "Use How They Are Now": its level where it has one (a shade's to the nearest 5),
    /// else on or off. Nil when Indigo doesn't say.
    public static func asItIs(_ facts: DeviceFacts) -> WantedState? {
        if let level = level(facts) {
            return WantedState(id: facts.fixture.id, level: facts.style.semantics == .position ? nearestFive(level) : level)
        }
        return active(facts).map { WantedState(id: facts.fixture.id, on: $0) }
    }

    /// To the nearest 5: a shade that reports 51 one time and 50 the next is in the same place.
    public nonisolated static func nearestFive(_ height: Int) -> Int { Int((Double(min(max(height, 0), 100)) / 5).rounded()) * 5 }
}
