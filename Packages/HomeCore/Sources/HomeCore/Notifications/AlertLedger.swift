import Foundation

/// What somebody wants to be told about. The plugin has the same for Prowl (`DEFAULT_CHOICES`, notify_rules.py).
public struct AlertChoices: Codable, Equatable, Sendable {
    /// From which level on Indigo's own alerts (Send House Touch Alert) are told.
    public enum FromIndigo: String, Codable, CaseIterable, Identifiable, Sendable {
        case off, critical, warning, info

        public var id: String { rawValue }

        public var words: String {
            switch self {
            case .off: return "None"
            case .critical: return "Critical only"
            case .warning: return "Critical and warnings"
            case .info: return "All"
            }
        }

        var least: IndigoAlert.Level? {
            switch self {
            case .off: return nil
            case .critical: return .critical
            case .warning: return .warning
            case .info: return .info
            }
        }
    }

    public var indigo = FromIndigo.warning
    public var open = true
    public var battery = true
    public var error = false
    public var quiet = false

    public init() {}

    /// What is missing, or a word a newer build wrote, is as at the start.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        indigo = try values.decodeIfPresent(String.self, forKey: .indigo).flatMap(FromIndigo.init(rawValue:)) ?? indigo
        open = try values.decodeIfPresent(Bool.self, forKey: .open) ?? open
        battery = try values.decodeIfPresent(Bool.self, forKey: .battery) ?? battery
        error = try values.decodeIfPresent(Bool.self, forKey: .error) ?? error
        quiet = try values.decodeIfPresent(Bool.self, forKey: .quiet) ?? quiet
    }

    func wants(_ kind: LedgerAlert.Kind, _ level: IndigoAlert.Level) -> Bool {
        switch kind {
        case .indigo: return indigo.least.map { level >= $0 } ?? false
        case .open: return open
        case .battery: return battery
        case .error: return error
        case .quiet: return quiet
        }
    }

    /// The app's own kinds wanted here and not in `before`.
    func added(since before: AlertChoices) -> Set<LedgerAlert.Kind> {
        Set([LedgerAlert.Kind.open, .battery, .error, .quiet].filter { wants($0, .info) && !before.wants($0, .info) })
    }
}

/// An alert as the ledger takes it: one raised by Indigo, or one of the app's own (`HomeAlert`).
struct LedgerAlert: Equatable {
    enum Kind: String, CaseIterable { case indigo, open, battery, error, quiet }

    let id: String
    let kind: Kind
    let level: IndigoAlert.Level
    let title: String
    var text = ""
    /// When Indigo raised it, in seconds; 0 for the app's own.
    var raised: Double = 0
    var acknowledged = false

    /// How long it has to last before it is told. Indigo's "no ack" goes away with the next answer.
    static func settle(_ kind: Kind) -> Double { kind == .error ? 600 : 0 }

    /// How long after it was told at this level (or a higher one) the same alert isn't told at it again. One of
    /// Indigo's: twice as long after each time.
    static func hold(_ kind: Kind, _ level: IndigoAlert.Level, repeats: Int) -> Double {
        switch kind {
        case .indigo:
            let (first, longest) = level == .critical ? (600.0, 3600.0) : (3600, 86_400)
            return min(first * pow(2, Double(min(repeats, 20))), longest)
        case .open: return 3600                 // a door used all day and then left open is told within the hour
        case .battery: return 3 * 86_400
        case .error, .quiet: return 86_400
        }
    }
}

/// What has been told on this device, so each alert is told once: the plugin's `Ledger` (notify_rules.py), where the
/// rules are described, without what Prowl adds (here a message has arrived once it is given to the system). Change the
/// two together; `Server/tests/notify_cases.json` is run by both sides' tests.
struct AlertLedger {
    struct Message: Equatable {
        let title: String
        let text: String
        let level: IndigoAlert.Level
    }

    static let together = 3, window = 600.0, most = 5, mostCritical = 15, named = 10
    static let forgetWaiting = 86_400.0, late = 300.0

    private enum State { case new, waiting, done }

    private struct Record {
        let kind: LedgerAlert.Kind
        var level: IndigoAlert.Level
        var title: String
        var text: String
        var raised: Double
        var acknowledged: Bool
        var state: State
        var first: Double
        /// When it was last told at each level, and how often it was told again.
        var told: [IndigoAlert.Level: Double] = [:]
        var repeats: [IndigoAlert.Level: Int] = [:]
        /// Waits to be told at a level it went up to.
        var rise = false
        var gone: Double?

        func lastTold(_ level: IndigoAlert.Level) -> Double? { told.filter { $0.key >= level }.values.max() }
        func hold(_ level: IndigoAlert.Level) -> Double { LedgerAlert.hold(kind, level, repeats: repeats[level] ?? 0) }
    }

    private var seen: [String: Record] = [:]
    private var sent: [Double] = []

    /// The messages to show now. `alerts`: every alert of the kinds in `scanned`. `fresh`: kinds switched on just now,
    /// of which nothing that goes on already is told.
    mutating func decide(_ now: Double, _ alerts: [LedgerAlert], scanned: Set<LedgerAlert.Kind> = Set(LedgerAlert.Kind.allCases),
                         choices: AlertChoices, fresh: Set<LedgerAlert.Kind> = []) -> [Message] {
        sent.removeAll { $0 <= now - Self.window || $0 > now }
        let current = alerts.filter { scanned.contains($0.kind) }
        let there = Set(current.map(\.id))
        for (id, old) in seen {
            var record = old
            // The clock was set back.
            record.first = min(record.first, now)
            record.told = record.told.mapValues { min($0, now) }
            record.gone = record.gone.map { min($0, now) }
            if scanned.contains(record.kind), !there.contains(id), record.gone == nil { record.gone = now }
            seen[id] = record
        }
        var new: [String] = []
        for alert in current where isNew(now, alert, choices, fresh: fresh.contains(alert.kind)) && !new.contains(alert.id) {
            new.append(alert.id)
        }
        seen = seen.filter { !isOver(now, $0.value) }.mapValues { record in
            // What waited, and somebody has seen since or doesn't want any more, isn't told.
            guard record.state == .waiting, record.acknowledged || !choices.wants(record.kind, record.level) else { return record }
            var record = record
            record.state = .done
            return record
        }
        return messages(now, new)
    }

    private mutating func isNew(_ now: Double, _ alert: LedgerAlert, _ choices: AlertChoices, fresh: Bool) -> Bool {
        let known = seen[alert.id]
        var record = known ?? Record(kind: alert.kind, level: alert.level, title: alert.title, text: alert.text,
                                     raised: alert.raised, acknowledged: alert.acknowledged, state: .new, first: now)
        if fresh {
            record.state = .done
            record.told = [:]
            record.repeats = [:]
            record.rise = false
            record.gone = nil
        } else if known != nil {
            if alert.level > record.level {
                record.rise = record.state == .done
                record.state = .new
            } else if record.rise, record.state == .new, alert.level < record.level {
                record.rise = false
                record.state = .done                // down again before it was to be told again
            }
            if record.gone != nil || (alert.raised != 0 && alert.raised != record.raised) {
                // It ended and is back (or ended and came back between two looks).
                record.gone = nil
                if record.state != .waiting {
                    record.state = .new
                    record.first = now
                    record.rise = false
                }
            } else if record.acknowledged, !alert.acknowledged, record.state == .done {
                record.state = .new                 // raised afresh for everyone
                record.first = now
            }
        }
        record.level = alert.level
        record.title = alert.title
        record.text = alert.text
        record.raised = alert.raised
        record.acknowledged = alert.acknowledged
        defer { seen[alert.id] = record }
        guard record.state == .new else { return false }
        if alert.acknowledged || !choices.wants(alert.kind, alert.level) {
            record.state = .done                    // someone has seen it, or it isn't wanted
            return false
        }
        guard now - record.first >= LedgerAlert.settle(alert.kind) else { return false }
        guard let told = record.lastTold(alert.level) else { return true }
        return now - told >= record.hold(alert.level)
    }

    private func isOver(_ now: Double, _ record: Record) -> Bool {
        guard let gone = record.gone else { return false }
        if record.state == .waiting { return now - gone >= Self.forgetWaiting }
        return record.told.allSatisfy { now - $0.value >= record.hold($0.key) }
    }

    private mutating func messages(_ now: Double, _ new: [String]) -> [Message] {
        var out: [Message] = []
        func may(_ critical: Bool) -> Bool { sent.count < (critical ? Self.mostCritical : Self.most) }
        for id in new where seen[id]?.level == .critical {
            if may(true) { out.append(message(now, [id])) } else { seen[id]?.state = .waiting }
        }
        let rest = new.filter { seen[$0]?.state == .new && seen[$0]?.level != .critical }
        let waiting = seen.filter { $0.value.state == .waiting }.keys.sorted()
        if !waiting.isEmpty || rest.count > Self.together {
            let all = waiting + rest
            if may(all.contains { seen[$0]?.level == .critical }) {
                out.append(message(now, all))
            } else {
                for id in rest { seen[id]?.state = .waiting }
            }
            return out
        }
        for id in rest {
            if may(false) { out.append(message(now, [id])) } else { seen[id]?.state = .waiting }
        }
        return out
    }

    private mutating func message(_ now: Double, _ ids: [String]) -> Message {
        var records = ids.compactMap { seen[$0] }
        for id in ids {
            guard var record = seen[id] else { continue }
            if record.told[record.level] != nil { record.repeats[record.level, default: 0] += 1 }
            record.told[record.level] = now
            record.rise = false
            record.state = .done
            seen[id] = record
        }
        sent.append(now)
        let level = records.map(\.level).max() ?? .warning
        if records.count == 1, let record = records.first {
            var lines = record.text.isEmpty ? [] : [record.text]
            if record.gone != nil { lines.append("It is over by now.") }
            if now - record.first > Self.late + LedgerAlert.settle(record.kind) {
                let time = Date(timeIntervalSince1970: record.first).formatted(date: .omitted, time: .shortened)
                lines.append("From \(time).")
            }
            return Message(title: record.title, text: lines.joined(separator: "\n"), level: level)
        }
        records.sort { $0.level != $1.level ? $0.level > $1.level : $0.title.lowercased() < $1.title.lowercased() }
        let going = records.filter { $0.gone == nil }.map(\.title), over = records.filter { $0.gone != nil }.map(\.title)
        var lines = Array(going.prefix(Self.named))
        if going.count > Self.named { lines.append("and \(going.count - Self.named) more") }
        if !over.isEmpty {
            lines.append("Over by now: " + over.prefix(Self.named).joined(separator: ", ")
                         + (over.count > Self.named ? " and \(over.count - Self.named) more" : ""))
        }
        return Message(title: "\(records.count) alerts", text: lines.joined(separator: "\n"), level: level)
    }
}
