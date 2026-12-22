import Foundation

/// "Something not on?" as a guided fault tree (owner approved, test note 36, 18 November 2026): one
/// question per screen, in plain words. The person says what isn't right; the likely equipment is checked
/// first (for no picture the display, for no sound where the sound goes, then the input, the receiver and
/// the sources). Equipment that reports its own state is checked from that state and only offered a
/// "Turn it on"; equipment that can't report (IR) is asked about, and when the person's answer differs
/// from what it should be, one Power press is sent, with the plugin's belief set to what the person saw
/// first. At the end without a fix: "Use the device's own remote for now", and the steps tried go to
/// Indigo's log.
///
/// A plain state machine with no stores in it, so it can be tested: `SystemStore.fixIt(_:)` builds it from
/// a system and the equipment's state, the screens in `IndigoHomeUI` show `screen` and carry out the
/// `Effect`s each step returns.
public struct FixIt: Equatable {

    /// What the person says isn't right.
    public enum Problem: String, CaseIterable, Identifiable, Equatable {
        case noPicture, noSound, wrongInput, somethingOn
        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .noPicture: return "No picture"
            case .noSound: return "No sound"
            case .wrongInput: return "Wrong input"
            case .somethingOn: return "Something\u{2019}s on that should be off"
            }
        }

        public var symbol: String {
            switch self {
            case .noPicture: return "tv.slash"
            case .noSound: return "speaker.slash"
            case .wrongInput: return "rectangle.on.rectangle"
            case .somethingOn: return "power"
            }
        }
    }

    /// One piece of the system's equipment, as the tree sees it.
    public struct Device: Equatable, Identifiable {
        public enum Role: String, Equatable { case display, audio, source }

        public var id: Int
        public var name: String
        public var role: Role
        /// It says whether it is on (a receiver, a network TV, an Apple TV, IR read from a plug).
        public var reportsState: Bool
        /// What it reports, or for IR what House Touch believes (the last press sent).
        public var isOn: Bool
        /// Whether the current activity has it on (false with no activity, or the system off).
        public var shouldBeOn: Bool
        /// The input it reports now ("" when it can't say).
        public var input: String = ""
        /// The input the current activity chooses on it: a code for equipment that reports, a button for
        /// IR. Nil when no activity says.
        public var wantedInput: String? = nil
        public var wantedInputName: String = ""
        /// IR only: it has a Power code to press.
        public var canPress: Bool = true

        public init(id: Int, name: String, role: Role, reportsState: Bool, isOn: Bool, shouldBeOn: Bool,
                    input: String = "", wantedInput: String? = nil, wantedInputName: String = "", canPress: Bool = true) {
            self.id = id
            self.name = name
            self.role = role
            self.reportsState = reportsState
            self.isOn = isOn
            self.shouldBeOn = shouldBeOn
            self.input = input
            self.wantedInput = wantedInput
            self.wantedInputName = wantedInputName
            self.canPress = canPress
        }
    }

    /// One thing to look at.
    public enum Check: Equatable {
        /// Is it on (or off) as it should be?
        case power(Int, on: Bool)
        /// Is it on the input the activity chose?
        case input(Int)
    }

    /// The screen to show: one question each.
    public enum Screen: Equatable {
        /// "What isn't right?"
        case problems
        /// IR: "Is the <device> on right now?" (Yes / No / Not sure).
        case askPower(Int, wanted: Bool)
        /// IR: "Is the <device> showing <input>?" (Yes / No / Not sure).
        case askInput(Int)
        /// Equipment that reports is off when it should be on (or the other way): "Turn it on".
        case offerPower(Int, on: Bool)
        /// Equipment that reports is on the wrong input: "Switch to <input>".
        case offerInput(Int)
        /// After a press: "Is it right now?" (Yes / No / Not sure).
        case confirm(Int)
        /// "Did that fix it?" (Yes / No).
        case fixedYet
        /// "Fixed".
        case fixed
        /// "Use the device's own remote for now".
        case giveUp
    }

    public enum Answer: Equatable { case yes, no, notSure }

    /// What the screens must do for a step.
    public enum Effect: Equatable {
        /// One Power press for IR equipment, with the belief first set to `actual`, what the person sees
        /// (the plugin's `ir_power` with "actual"): it ends switched, believed the other way.
        case press(Int, actual: Bool)
        /// The person says the IR equipment is `on`; nothing is sent (the plugin's `ir_believe`).
        case believe(Int, on: Bool)
        /// The normal power command, for equipment that reports.
        case power(Int, on: Bool)
        /// Choose an input on equipment that reports.
        case input(Int, code: String)
        /// Press an IR input button.
        case send(Int, button: String)
        /// "Fix-it on <system>: …" in Indigo's log (the plugin's `fixit_log`).
        case log(fixed: Bool, steps: [String])
    }

    public let systemName: String
    /// The equipment as the tree last knew it: updated after a fix is accepted or answered, so a later
    /// step sees the new state (before, turning a display on left it "off" here and its input check was
    /// skipped; review, 18 November 2026).
    public private(set) var devices: [Device]
    public private(set) var screen: Screen = .problems
    public private(set) var problem: Problem?
    /// The steps tried, in plain words, for the log.
    public private(set) var steps: [String] = []
    private var queue: [Check] = []
    /// The press waiting for "Is it right now?": the device, and what the person had said it was doing.
    private var pending: (device: Int, actual: Bool?)?
    private var logged = false

    public init(systemName: String, devices: [Device]) {
        self.systemName = systemName
        self.devices = devices
    }

    public static func == (a: FixIt, b: FixIt) -> Bool {
        a.systemName == b.systemName && a.devices == b.devices && a.screen == b.screen && a.problem == b.problem
            && a.steps == b.steps && a.queue == b.queue && a.pending?.device == b.pending?.device
            && a.pending?.actual == b.pending?.actual && a.logged == b.logged
    }

    public func device(_ id: Int) -> Device? { devices.first { $0.id == id } }

    private var display: Device? { devices.first { $0.role == .display } }
    private var audio: Device? { devices.first { $0.role == .audio } }
    private var sources: [Device] { devices.filter { $0.role == .source } }

    // MARK: The first question

    /// The choices on "What isn't right?", built from the system's equipment and the current activity:
    /// "No picture" only with a display, "Wrong input" only where the activity chooses an input on a
    /// device (without that there is nothing to switch back to).
    public var problems: [Problem] {
        var list: [Problem] = []
        if display != nil { list.append(.noPicture) }
        if !devices.isEmpty { list.append(.noSound) }
        if devices.contains(where: { $0.wantedInput != nil }) { list.append(.wrongInput) }
        if !devices.isEmpty { list.append(.somethingOn) }
        return list
    }

    /// The suspects for a problem, most likely first.
    public func checks(for problem: Problem) -> [Check] {
        var list: [Check] = []
        func add(_ check: Check) { if !list.contains(check) { list.append(check) } }
        switch problem {
        case .noPicture:
            if let display { add(.power(display.id, on: true)); add(.input(display.id)) }
            if let audio { add(.power(audio.id, on: true)); add(.input(audio.id)) }
            for source in sources { add(.power(source.id, on: true)) }
        case .noSound:
            // Where the sound goes (the receiver or speakers, else the display), then the source.
            if let sound = audio ?? display { add(.power(sound.id, on: true)); add(.input(sound.id)) }
            for source in sources { add(.power(source.id, on: true)) }
        case .wrongInput:
            for device in [display, audio].compactMap({ $0 }) + sources where device.wantedInput != nil {
                add(.input(device.id))
            }
        case .somethingOn:
            for device in devices where !device.shouldBeOn { add(.power(device.id, on: false)) }
        }
        return list
    }

    // MARK: Steps

    /// The person chose what isn't right.
    public mutating func choose(_ problem: Problem) -> [Effect] {
        self.problem = problem
        steps = [problem.title]
        queue = checks(for: problem)
        return advance()
    }

    /// Yes / No / Not sure, on a question screen.
    public mutating func answer(_ answer: Answer) -> [Effect] {
        switch screen {
        case .askPower(let id, let wanted):
            guard let device = device(id) else { return advance() }
            if answer == .notSure {
                note("\(device.name): not sure whether it\u{2019}s on")
                return advance()
            }
            let actual = answer == .yes
            update(id) { $0.isOn = actual }
            if actual == wanted {
                note("\(device.name): \(actual ? "on" : "off"), as it should be")
                return advance()
            }
            // The person's answer is the truth; one press switches it the way it should be.
            let missed = actual != device.isOn
            note("\(device.name): the person says \(actual ? "on" : "off")"
                 + (missed ? " (it missed a press)" : "") + "; pressed Power")
            pending = (id, actual)
            screen = .confirm(id)
            return [.press(id, actual: actual)]
        case .askInput(let id):
            guard let device = device(id), let button = device.wantedInput else { return advance() }
            switch answer {
            case .yes:
                note("\(device.name): on \(device.wantedInputName), as it should be")
                update(id) { $0.input = button }
                return advance()
            case .notSure:
                note("\(device.name): not sure which input")
                return advance()
            case .no:
                note("\(device.name): not on \(device.wantedInputName); pressed \(button)")
                pending = (id, nil)
                screen = .confirm(id)
                return [.send(id, button: button)]
            }
        case .confirm(let id):
            let press = pending
            pending = nil
            let name = device(id)?.name ?? "It"
            switch answer {
            case .yes:
                note("\(name): right now")
                // A power press switched it from what the person saw; an input press reached its input.
                if let press {
                    if let actual = press.actual {
                        update(press.device) { $0.isOn = !actual }
                    } else if let wanted = device(press.device)?.wantedInput {
                        update(press.device) { $0.input = wanted }
                    }
                }
                screen = .fixedYet
                return []
            case .no:
                note("\(name): still not right")
                // The press didn't land: what the person saw is still the truth, so the belief goes back.
                var effects: [Effect] = []
                if let press, let actual = press.actual { effects.append(.believe(press.device, on: actual)) }
                return effects + advance()
            case .notSure:
                note("\(name): not sure whether it changed")
                return advance()
            }
        case .fixedYet:
            if answer == .yes {
                note("fixed")
                screen = .fixed
                return finish(fixed: true)
            }
            note("not fixed yet")
            return advance()
        default:
            return []
        }
    }

    /// "Turn it on" / "Switch to …" on an offer screen.
    public mutating func accept() -> [Effect] {
        switch screen {
        case .offerPower(let id, let on):
            note("\(device(id)?.name ?? "It"): was \(on ? "off" : "on"); turned it \(on ? "on" : "off")")
            update(id) { $0.isOn = on }
            screen = .fixedYet
            return [.power(id, on: on)]
        case .offerInput(let id):
            guard let device = device(id), let code = device.wantedInput else { return advance() }
            note("\(device.name): switched to \(device.wantedInputName)")
            update(id) { $0.input = code }
            screen = .fixedYet
            return [.input(id, code: code)]
        default:
            return []
        }
    }

    /// "Not now" on an offer screen: on to the next suspect.
    public mutating func skip() -> [Effect] {
        switch screen {
        case .offerPower(let id, _), .offerInput(let id):
            note("\(device(id)?.name ?? "It"): left as it is")
            return advance()
        default:
            return []
        }
    }

    /// The sheet is closed. Steps tried and not yet logged are logged as not fixed.
    public mutating func close() -> [Effect] {
        guard !logged, problem != nil, steps.count > 1 else { return [] }
        note("closed before the end")
        return finish(fixed: false)
    }

    /// On to the next suspect. Equipment that reports is checked from its state here, without a question.
    private mutating func advance() -> [Effect] {
        while !queue.isEmpty {
            let check = queue.removeFirst()
            switch check {
            case .power(let id, let on):
                guard let device = device(id) else { continue }
                if device.reportsState {
                    if device.isOn == on {
                        note("\(device.name): \(on ? "on" : "off"), as it should be")
                        continue
                    }
                    screen = .offerPower(id, on: on)
                    return []
                }
                guard device.canPress else {
                    note("\(device.name): no Power button stored, skipped")
                    continue
                }
                screen = .askPower(id, wanted: on)
                return []
            case .input(let id):
                guard let device = device(id), let wanted = device.wantedInput else { continue }
                if device.reportsState {
                    // An input means nothing while it is off; its power was checked first.
                    if !device.isOn || device.input == wanted {
                        if device.isOn { note("\(device.name): on \(device.wantedInputName), as it should be") }
                        continue
                    }
                    screen = .offerInput(id)
                    return []
                }
                screen = .askInput(id)
                return []
            }
        }
        screen = .giveUp
        return finish(fixed: false)
    }

    private mutating func note(_ line: String) { steps.append(line) }

    private mutating func update(_ id: Int, _ change: (inout Device) -> Void) {
        if let index = devices.firstIndex(where: { $0.id == id }) { change(&devices[index]) }
    }

    private mutating func finish(fixed: Bool) -> [Effect] {
        guard !logged else { return [] }
        logged = true
        return [.log(fixed: fixed, steps: steps)]
    }
}
