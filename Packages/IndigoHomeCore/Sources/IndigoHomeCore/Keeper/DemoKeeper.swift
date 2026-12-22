import Foundation

/// Keeper in the demo house: three sample checks, worked out on the device from the made-up house. Nothing is sent, and
/// nothing watches: two of the lights have a made-up reason for being on, so that each kind of finding can be seen.
/// The real rules are the plugin's (`keeper_rules.py`); this is only enough of them for a look around.
@MainActor
struct DemoKeeper {
    static let actingWords = "Keeper only reports for now. It can\u{2019}t send anything to a device yet."
    /// As changed in this run of the demo house.
    static var checks = samples

    static var samples: [KeeperCheck] {
        func sample(_ id: String, _ name: String, _ tag: String, _ should: KeeperState, _ when: KeeperGroup) -> KeeperCheck {
            var check = KeeperCheck(name: name, tags: [tag], should: should, when: when)
            check.raw["id"] = .string(id)
            return check
        }
        var mode = KeeperCondition(.variable)
        mode.object = 3002
        mode.value = "Away"
        var day = KeeperCondition(.daylight)
        day.comparison = "day"
        var movie = sample("demo-movie", "Movie lights", "lighting", .level, KeeperGroup(matchAll: true, [KeeperCondition(.days)]))
        movie.level = 30
        movie.mode = .off
        return [
            sample("demo-outdoor", "Outdoor lights off by day", "outdoor", .off, KeeperGroup(matchAll: true, [day])),
            sample("demo-locked", "Locked at night or when away", "security", .locked,
                   KeeperGroup(matchAll: false, [KeeperCondition(.time), mode])),
            movie,
        ]
    }

    private static let madeUp: [String: (KeeperVerdict, String)] = [
        "Front Porch Lights": (.missed, "on: the command Indigo sent at 7:05 AM got no answer"),
        "Back Porch String Lights": (.onPurpose, "on, changed at 9:40 AM with no command from Indigo seen"),
    ]

    let indigo: IndigoStore
    let layout: LayoutStore

    func result(_ check: KeeperCheck) -> KeeperResult {
        guard check.mode != .off else { return KeeperResult(check: check.id, name: check.name, state: "off") }
        let seen = preview(check)
        let now = indigo.settings.now().timeIntervalSince1970
        switch seen.applies {
        case true?: return KeeperResult(check: check.id, name: check.name, state: "applies", since: now - 3600, next: now + 600, report: seen.report)
        case false?: return KeeperResult(check: check.id, name: check.name, state: "notNow")
        case nil: return KeeperResult(check: check.id, name: check.name, state: "unknown", problem: seen.why)
        }
    }

    func preview(_ check: KeeperCheck) -> KeeperPreview {
        let applies = holds(check.when)
        return KeeperPreview(applies: applies, why: applies == nil ? "something in its conditions isn\u{2019}t there" : nil, report: report(check))
    }

    private func report(_ check: KeeperCheck) -> KeeperReport {
        let at = indigo.settings.now().timeIntervalSince1970
        if let problem = TagReach.problem(check.selection, indigo: indigo) { return KeeperReport(at: at, problem: problem, devices: []) }
        var devices: [KeeperReport.Device] = [], leftOut: [KeeperReport.LeftOut] = []
        func add(_ id: Int, _ name: String, _ right: Bool, _ words: String, never: Bool = false) {
            let made = right ? nil : Self.madeUp[name]
            devices.append(.init(id: id, name: name, verdict: right ? .asItShouldBe : made?.0 ?? .cantTell,
                                 words: right ? words : made?.1 ?? "\(words) now", right: right, neverActs: never))
        }
        switch check.should {
        case .locked?, .closed?:
            let wanted: Set<DeviceStyle> = check.should == .locked ? [.lock] : [.door, .window, .garage]
            let tagged = indigo.devices.values.filter { check.selection.selects($0.indigoTags) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for device in tagged {
                let locked = check.should == .locked
                guard wanted.contains(DeviceStyle.auto.resolved(for: device)), locked == (device.kind != .sensor), let on = device.onState else {
                    leftOut.append(.init(id: device.id, name: device.name, reason: locked ? "not confirmed as a lock" : "not a door or window sensor"))
                    continue
                }
                add(device.id, device.name, on == locked, locked ? (on ? "locked" : "unlocked") : on ? "open" : "closed", never: true)
            }
        default:
            let reach = TagReach.find(check.selection, indigo: indigo, layout: layout.layout)
            leftOut = reach.leftOut.map { .init(id: $0.id, name: $0.name, reason: $0.reason) }
            for found in reach.reached {
                guard let device = indigo.devices[found.id], let on = device.onState else { continue }
                let level = device.brightness
                let right = check.should == .level ? on && (level.map { abs($0 - check.level) <= 3 } ?? true) : on == (check.should == .on)
                add(found.id, found.name, right, on ? (check.should == .level ? level.map { "\($0)%" } ?? "on" : "on") : "off")
            }
        }
        return KeeperReport(at: at, problem: devices.isEmpty ? "no device with its tags can be covered" : nil, devices: devices, leftOut: leftOut)
    }

    /// Whether conditions hold, nil when it can't be told. (Days don't carry over midnight here, as they do in the plugin.)
    private func holds(_ group: KeeperGroup) -> Bool? {
        let answers = group.conditions.map(holds)
        if answers.contains(where: { $0 == !group.matchAll }) { return !group.matchAll }
        if answers.contains(where: { $0 == nil }) { return nil }
        return group.matchAll
    }

    private func holds(_ condition: KeeperCondition) -> Bool? {
        let now = Calendar.current.dateComponents([.hour, .minute, .weekday], from: indigo.settings.now())
        switch condition.kind {
        case .variable?:
            guard let value = condition.object.flatMap({ indigo.variables[$0] })?.value else { return nil }
            let same = value.trimmingCharacters(in: .whitespaces).lowercased() == condition.value.trimmingCharacters(in: .whitespaces).lowercased()
            return same == (condition.comparison != "notEqual")
        case .device?:
            return condition.object.flatMap { indigo.devices[$0]?.onState }.map { $0 == (condition.comparison == "on") }
        case .time?:
            guard let from = KeeperCondition.minutes(condition.from), let to = KeeperCondition.minutes(condition.to) else { return nil }
            let minute = (now.hour ?? 0) * 60 + (now.minute ?? 0)
            return from < to ? (from..<to).contains(minute) : minute >= from || minute < to
        case .daylight?:
            return indigo.variable(named: "isDaylight").map { ($0.value.lowercased() == "true") == (condition.comparison == "day") }
        case .days?:
            return condition.days.contains(KeeperCondition.weekdays[((now.weekday ?? 2) + 5) % 7])
        case .group?: return holds(condition.group)
        case nil: return nil
        }
    }
}
