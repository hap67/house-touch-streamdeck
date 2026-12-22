import Foundation

/// Keeper's checks (`Docs/Keeper.md`): "these devices should be in this state while these conditions hold". The plugin
/// keeps them in the shared document `keeper`/`all`, works them out (`keeper_rules.py`) and says what it found; the app
/// edits and shows them. Each part wraps the JSON it came as, so what a newer build or plugin added is kept.
///
/// A feature in testing (`TestingFeature.keeper`), and report only: Keeper sends nothing to any device.
public struct KeeperCheck: Identifiable, Equatable, Sendable {
    public var raw: [String: JSONValue]

    public init(raw: [String: JSONValue]) { self.raw = raw }

    /// A new check: what the editor starts from.
    public init(name: String = "", tags: [String] = [], should: KeeperState = .off, when: KeeperGroup = KeeperGroup()) {
        raw = ["id": .string(UUID().uuidString), "mode": .string(KeeperMode.report.rawValue)]
        self.name = name
        self.tags = tags
        self.should = should
        self.when = when
        matchAll = false
        except = []
        putBack = false
    }

    public var id: String { raw["id"]?.string ?? "" }
    public var name: String {
        get { raw["name"]?.string ?? "" }
        set { raw["name"] = .string(newValue) }
    }
    /// Off or Report Only. "fix" isn't offered, and the plugin refuses it.
    public var mode: KeeperMode {
        get { KeeperMode(rawValue: raw["mode"]?.string ?? "") ?? .report }
        set { raw["mode"] = .string(newValue.rawValue) }
    }
    public var tags: [String] {
        get { (raw["tags"]?.array ?? []).compactMap(\.string) }
        set { raw["tags"] = .array(newValue.map { .string($0) }) }
    }
    public var matchAll: Bool {
        get { raw["match"]?.string == "all" }
        set { raw["match"] = .string(newValue ? "all" : "any") }
    }
    public var except: [String] {
        get { (raw["except"]?.array ?? []).compactMap(\.string) }
        set { raw["except"] = .array(newValue.map { .string($0) }) }
    }
    public var selection: TagSelection { TagSelection(tags: tags, matchAll: matchAll, except: except) }

    /// What the devices should be; nil for a state this build doesn't know, which is shown as it is and kept.
    public var should: KeeperState? {
        get { KeeperState(rawValue: raw["should"]?["state"]?.string ?? "") }
        set {
            guard let newValue else { return }
            var should = raw["should"]?.object ?? [:]
            should["state"] = .string(newValue.rawValue)
            should["level"] = newValue == .level ? .number(Double(level)) : nil
            raw["should"] = .object(should)
        }
    }
    /// The level for "A level", 1 to 100 (50 until one is chosen).
    public var level: Int {
        get { raw["should"]?["level"]?.int ?? 50 }
        set {
            var should = raw["should"]?.object ?? [:]
            should["level"] = .number(Double(min(max(newValue, 1), 100)))
            raw["should"] = .object(should)
        }
    }
    public var when: KeeperGroup {
        get { KeeperGroup(raw: raw["when"]?.object ?? [:]) }
        set { raw["when"] = .object(newValue.raw) }
    }
    /// Whether it should also undo what someone changed on purpose, once Keeper can act.
    public var putBack: Bool {
        get { raw["putBack"]?.bool ?? false }
        set { raw["putBack"] = .bool(newValue) }
    }

    /// "Off", "30%", "Locked".
    public var shouldWords: String {
        should == .level ? "\(level)%" : should?.title ?? raw["should"]?["state"]?.string ?? "?"
    }
    /// "outdoor or porch: Off", under the check's name.
    public var summary: String {
        (tags.isEmpty ? "No tag chosen" : selection.words) + ": " + shouldWords
    }
}

public enum KeeperMode: String, CaseIterable, Identifiable, Sendable {
    case off, report
    public var id: String { rawValue }
    public var title: String { self == .off ? "Off" : "Report Only" }
}

public enum KeeperState: String, CaseIterable, Identifiable, Sendable {
    case on, off, level, locked, closed
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .on: "On"
        case .off: "Off"
        case .level: "A level"
        case .locked: "Locked"
        case .closed: "Closed"
        }
    }
    /// Only ever reported on: Keeper never moves a lock or a door, whatever it can do later.
    public var reportOnlyForever: Bool { self == .locked || self == .closed }
}

/// Conditions matched All of or Any of; one of them can be a group of its own.
public struct KeeperGroup: Equatable, Sendable {
    public var raw: [String: JSONValue]

    public init(raw: [String: JSONValue]) { self.raw = raw }

    public init(matchAll: Bool = true, _ conditions: [KeeperCondition] = []) {
        raw = [:]
        self.matchAll = matchAll
        self.conditions = conditions
    }

    public var matchAll: Bool {
        get { raw["match"]?.string != "any" }
        set { raw["match"] = .string(newValue ? "all" : "any") }
    }
    public var conditions: [KeeperCondition] {
        get { (raw["conditions"]?.array ?? []).map { KeeperCondition(raw: $0.object ?? [:]) } }
        set { raw["conditions"] = .array(newValue.map { .object($0.raw) }) }
    }
}

public struct KeeperCondition: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case variable, device, time, daylight, days, group
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .variable: "A variable"
            case .device: "A device"
            case .time: "Time of day"
            case .daylight: "Day or night"
            case .days: "Days of the week"
            case .group: "A group"
            }
        }
    }
    public static let weekdays = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    public var raw: [String: JSONValue]

    public init(raw: [String: JSONValue]) { self.raw = raw }

    /// A new condition of a kind, with something sensible chosen where there is something.
    public init(_ kind: Kind) {
        switch kind {
        case .variable: raw = ["type": .string("variable"), "is": .string("equal"), "value": .string("")]
        case .device: raw = ["type": .string("device"), "is": .string("on")]
        case .time: raw = ["type": .string("time"), "from": .string("23:00"), "to": .string("06:00")]
        case .daylight: raw = ["type": .string("daylight"), "is": .string("night")]
        case .days: raw = ["type": .string("days"), "days": .array(Self.weekdays.prefix(5).map { .string($0) })]
        case .group: raw = KeeperGroup(matchAll: false).raw
        }
    }

    /// Nil for a kind this build doesn't know.
    public var kind: Kind? {
        raw["conditions"] != nil ? .group : Kind(rawValue: raw["type"]?.string ?? "").flatMap { $0 == .group ? nil : $0 }
    }
    public var group: KeeperGroup {
        get { KeeperGroup(raw: raw) }
        set { raw = newValue.raw }
    }
    /// The variable or device it looks at.
    public var object: Int? {
        get { raw[kind == .device ? "device" : "variable"]?.int }
        set { raw[kind == .device ? "device" : "variable"] = newValue.map { .number(Double($0)) } }
    }
    /// "equal" or "notEqual", "on" or "off", "day" or "night".
    public var comparison: String {
        get { raw["is"]?.string ?? "" }
        set { raw["is"] = .string(newValue) }
    }
    /// What "on" and "off" mean for the chosen device, in words. Indigo's on is locked for a lock and open for
    /// anything that opens; a lock that a plan shows reversed is the other way round, and one that plans
    /// disagree about only says on and off. So does anything else that a plan shows reversed, or that only a plan
    /// calls a lock: its on may be closed or locked.
    public static func deviceChoices(for device: IndigoDevice?, layout: FloorplanLayout) -> [(value: String, words: String)] {
        let bare = [(value: "on", words: "is on"), (value: "off", words: "is off")]
        let shown = layout.areas.flatMap(\.placements).filter { $0.kind == .device && $0.objectId == device?.id }
        let reversed = Set(shown.map(\.invert))
        guard let device, DeviceStyle.auto.resolved(for: device) == .lock else {
            if reversed.contains(true) || shown.contains(where: { $0.style == .lock }) { return bare }
            return [("on", "is on or open"), ("off", "is off or closed")]
        }
        if reversed.count > 1 { return bare }
        return reversed == [true] ? [("on", "is unlocked"), ("off", "is locked")] : [("on", "is locked"), ("off", "is unlocked")]
    }
    public var value: String {
        get { raw["value"]?.string ?? "" }
        set { raw["value"] = .string(newValue) }
    }
    public var from: String {
        get { raw["from"]?.string ?? "" }
        set { raw["from"] = .string(newValue) }
    }
    public var to: String {
        get { raw["to"]?.string ?? "" }
        set { raw["to"] = .string(newValue) }
    }
    public var days: Set<String> {
        get { Set((raw["days"]?.array ?? []).compactMap(\.string)) }
        set { raw["days"] = .array(Self.weekdays.filter(newValue.contains).map { .string($0) }) }
    }

    /// Minutes after midnight of "23:00", or nil.
    public static func minutes(_ clock: String) -> Int? {
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 2, let hours = parts[0], let minutes = parts[1], (0..<24).contains(hours),
              (0..<60).contains(minutes) else { return nil }
        return hours * 60 + minutes
    }
    public static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60) }
}

/// The stored document: the checks in their order.
public struct KeeperDocument: Equatable, Sendable {
    public var raw: [String: JSONValue]

    /// Empty text is no checks; text that isn't the document is an error, so it is never saved over.
    public init(json: String) throws {
        guard !json.isEmpty else { raw = [:]; return }
        raw = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
    }

    public var checks: [KeeperCheck] {
        get { (raw["checks"]?.array ?? []).compactMap { $0.object.map(KeeperCheck.init(raw:)) } }
        set { raw["checks"] = .array(newValue.map { .object($0.raw) }) }
    }

    public var json: String {
        get throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(raw), as: UTF8.self)
        }
    }
}

// MARK: - What the plugin found

public enum KeeperVerdict: String, CaseIterable, Sendable {
    case missed, onPurpose, notAnswering, cantTell, asItShouldBe

    public var title: String {
        switch self {
        case .missed: "Missed a command"
        case .onPurpose: "Changed on purpose"
        case .notAnswering: "Not answering"
        case .cantTell: "Can\u{2019}t tell"
        case .asItShouldBe: "As it should be"
        }
    }
    /// A different shape for each, so none is told apart by color alone.
    public var symbol: String {
        switch self {
        case .missed: "exclamationmark.triangle.fill"
        case .onPurpose: "hand.raised.fill"
        case .notAnswering: "wifi.slash"
        case .cantTell: "questionmark.circle"
        case .asItShouldBe: "checkmark.circle"
        }
    }
    public var tone: StateTone {
        switch self {
        case .missed, .notAnswering: .problem
        case .onPurpose: .on
        case .cantTell, .asItShouldBe: .off
        }
    }
}

public struct KeeperReport: Decodable, Equatable, Sendable {
    public struct Device: Decodable, Equatable, Identifiable, Sendable {
        public let id: Int
        public let name: String
        public let verdict: String
        public let words: String
        public let right: Bool?
        public let neverActs: Bool?
        public let overruledBy: Other?

        /// A verdict from a newer plugin reads as "can't tell".
        public var found: KeeperVerdict { KeeperVerdict(rawValue: verdict) ?? .cantTell }
        /// "Can't tell" says what it can: whether the device is as it should be is often known when why isn't.
        public var title: String {
            found == .cantTell && right == false ? "Not as it should be, can\u{2019}t tell why" : found.title
        }

        public init(id: Int, name: String, verdict: KeeperVerdict, words: String, right: Bool? = nil,
                    neverActs: Bool? = nil, overruledBy: Other? = nil) {
            self.id = id
            self.name = name
            self.verdict = verdict.rawValue
            self.words = words
            self.right = right
            self.neverActs = neverActs
            self.overruledBy = overruledBy
        }
    }
    public struct Other: Decodable, Equatable, Sendable {
        public let id: String
        public let name: String
    }
    public struct LeftOut: Decodable, Equatable, Identifiable, Sendable {
        public let id: Int
        public let name: String
        public let reason: String
    }
    /// When it looked, in the Indigo Mac's seconds.
    public let at: Double
    /// Why there was nothing to check ("no device has its tags").
    public let problem: String?
    public let devices: [Device]
    public let leftOut: [LeftOut]

    public init(at: Double, problem: String? = nil, devices: [Device], leftOut: [LeftOut] = []) {
        self.at = at
        self.problem = problem
        self.devices = devices
        self.leftOut = leftOut
    }

    public func count(_ verdict: KeeperVerdict) -> Int { devices.filter { $0.found == verdict }.count }

    /// The worst of what it found first: "1 missed a command, 2 can't tell, 4 as they should be".
    public var summary: String {
        if let problem { return "Nothing to check: \(problem)" }
        let parts = KeeperVerdict.allCases.compactMap { verdict -> String? in
            let n = count(verdict)
            guard n > 0 else { return nil }
            switch verdict {
            case .missed: return "\(n) missed a command"
            case .onPurpose: return "\(n) changed on purpose"
            case .notAnswering: return "\(n) not answering"
            case .cantTell: return "\(n) can\u{2019}t tell"
            case .asItShouldBe: return n == devices.count ? (n == 1 ? "As it should be" : "All \(n) as they should be") : "\(n) as \(n == 1 ? "it" : "they") should be"
            }
        }
        return parts.isEmpty ? "Nothing to check" : parts.joined(separator: ", ")
    }
    /// The verdict a row's icon shows: the worst one there is.
    public var worst: KeeperVerdict? { problem == nil ? KeeperVerdict.allCases.first { count($0) > 0 } : .cantTell }
}

/// One check's place now and its last look.
public struct KeeperResult: Decodable, Equatable, Identifiable, Sendable {
    /// Nil for a stored check without one, which can't be read.
    public let check: String?
    public let name: String
    /// "off", "waiting", "applies", "notNow", "unknown" or "unreadable".
    public let state: String
    public let since: Double?
    public let next: Double?
    public let report: KeeperReport?
    public let problem: String?
    public var id: String { check ?? name }

    enum CodingKeys: String, CodingKey { case check = "id", name, state, since, next, report, problem }

    public init(check: String, name: String, state: String, since: Double? = nil, next: Double? = nil,
                report: KeeperReport? = nil, problem: String? = nil) {
        self.check = check
        self.name = name
        self.state = state
        self.since = since
        self.next = next
        self.report = report
        self.problem = problem
    }

    /// "Applies since 11:00 PM", "Doesn't apply now".
    public func stateWords(_ clock: (Double) -> String) -> String {
        switch state {
        case "off": return "Off"
        case "applies":
            if report == nil || (report?.at ?? 0) < (since ?? 0), let next { return "Applies; looks at \(clock(next))" }
            return since.map { "Applies since \(clock($0))" } ?? "Applies now"
        case "notNow": return "Doesn\u{2019}t apply now"
        case "unknown": return "Can\u{2019}t tell whether it applies" + (problem.map { ": \($0)" } ?? "")
        case "unreadable": return "Can\u{2019}t be used: \(problem ?? "it isn\u{2019}t readable")"
        default: return "Waiting for its first look"
        }
    }
}

/// What a check would say right now, before it is saved.
public struct KeeperPreview: Decodable, Equatable, Sendable {
    /// Nil when it can't be told.
    public let applies: Bool?
    public let why: String?
    public let report: KeeperReport

    public init(applies: Bool?, why: String? = nil, report: KeeperReport) {
        self.applies = applies
        self.why = why
        self.report = report
    }

    public var words: String {
        switch applies {
        case true?: "Its conditions hold now."
        case false?: "Its conditions don\u{2019}t hold now, so it wouldn\u{2019}t look."
        case nil: "Can\u{2019}t tell whether its conditions hold" + (why.map { ": \($0)." } ?? ".")
        }
    }
}
