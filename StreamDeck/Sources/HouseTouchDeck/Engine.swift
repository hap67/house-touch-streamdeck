import Foundation
import IndigoHomeCore

/// The plugin: takes what the Stream Deck app says, keeps every key on every deck up to date, and sends presses to Indigo.
@MainActor
public final class Engine {
    /// A key or dial now on a deck.
    struct Key {
        var place: DeckEvent.Place
        var settings: KeySettings
        var ownTitle = false
        /// Which of a sensor's readings is showing, counted from the chosen one.
        var reading = 0
        /// The face last sent, so an unchanged one isn't sent again.
        var sent: KeyFace?
    }

    /// A press on its way: sent at once when the connection is alive, and otherwise kept for a few seconds at most.
    struct Waiting {
        var context: String
        var settings: KeySettings
        /// Only for a connection that is up right now: a dial being turned, or a door's second press.
        var live: Bool
        var since: Date
        var level: Int?
        var confirmed: [Order]?
        /// Which came first: what waited goes out in the order it was pressed.
        var number = 0
    }

    /// How long a press waits for a connection before it is dropped for good.
    static let patience: TimeInterval = 3
    /// For tests shorter.
    var confirmSeconds: TimeInterval = 4
    var offlineAfter: TimeInterval = 10
    /// A second tap this soon after the question is part of the first one, not an answer.
    static let questionSeconds: TimeInterval = 0.5
    static let movingSeconds: TimeInterval = 20
    /// The same key again this soon after is a finger bouncing, for shades and action groups.
    static let bounceSeconds: TimeInterval = 1
    /// How long a key counts as switched before Indigo has reported it.
    static let expectSeconds: TimeInterval = 3

    let settings: ServerSettings
    let house: House
    let link: Link
    let fill = Fill()
    private let seal = KeySeal()
    private let line: DeckLine
    private var deckTypes: [String: Int]

    private(set) var keys: [String: Key] = [:]
    private(set) var waiting: [String: Waiting] = [:]
    private var banners: [String: (KeyFace.Banner, Date)] = [:]
    private var armed: (context: String, orders: [Order], verb: String, from: Date, until: Date)?
    /// Shades and shade variables on their way, by "d" or "v" and their number.
    private var moving: [String: Way] = [:]

    private struct Way {
        /// Nil where it isn't known, or not true any more.
        var up: Bool?
        var until: Date
        var throughVariable: Bool
        /// Where the shade was at the press, and whether Indigo has shown it where it was sent.
        var from: Int?
        var arrived = false
    }

    private var lastPresses: [String: Date] = [:]
    private var pressNumber = 0
    private var expectedStates: [Int: (active: Bool, until: Date)] = [:]
    private var expectedLevels: [Int: (level: Int, until: Date)] = [:]
    private var turns: [Int: (last: Date, task: Task<Void, Never>?)] = [:]
    /// A dial turned to a level that its press will set, by the dial: forgotten after `aimSeconds` without a turn.
    private var aims: [String: (level: Int, until: Date)] = [:]
    var aimSeconds: TimeInterval = 10
    private var repeats: [String: Task<Void, Never>] = [:]
    /// When each feed was last known to be alive.
    private var proven: [IndigoStore.Feed: Date] = [:]
    private var proving = false
    private var lastLive: Date?
    /// What was sent in the last seconds, by the number Indigo gives back when it turns a command down.
    private var sends: [(id: String, context: String, devices: [Int], at: Date)] = []
    private var dialPressed: [String: Date] = [:]
    /// The login keychain is locked, with the API key in it.
    private var keyIsLockedAway = false
    private var panel: (action: String, context: String)?
    private var panelSent: [String: String] = [:]
    private var refreshing: Task<Void, Never>?
    private var lastRefresh = Date.distantPast
    private var pictures: [PictureKey: Data] = [:]
    /// For tests: takes orders instead of Indigo.
    var ordersTaken: ((Order) -> Bool)?
    var alive: (([IndigoStore.Feed]) async -> Bool)?
    private(set) var picturesSent = 0

    private struct PictureKey: Hashable {
        var face: KeyFace
        var pixels: Int
    }

    public init(line: DeckLine, arguments: LaunchArguments?, settings: ServerSettings) {
        self.line = line
        self.settings = settings
        deckTypes = arguments?.devices ?? [:]
        let indigo = IndigoStore(settings: settings)
        house = House(indigo: indigo)
        link = Link(indigo: indigo)
        // One person's own Mac: whoever sits at it decides about the certificate, after seeing both.
        indigo.mayTrustCertificate = { true }
        link.doubted = { [weak self] in self?.proven = [:] }
        indigo.commandFailed = { [weak self] in self?.turnedDown($0) }
        house.again = { [weak self] in self?.refresh(after: $0) }
        keyIsLockedAway = settings.keyIsLockedAway
    }

    public func start() {
        watch()
        link.start()
    }

    // MARK: - From the Stream Deck app

    public func take(_ text: String) {
        guard let event = DeckEvent.parse(text) else { return }
        take(event)
    }

    func take(_ event: DeckEvent) {
        switch event {
        case .appeared(let place):
            guard DeckAction.isOurs(place.action) else { return }
            // Also what comes again when a deck is plugged in or wakes: the picture is sent anew.
            var key = Key(place: place, settings: KeySettings(place.settings))
            key.ownTitle = keys[place.context]?.ownTitle ?? false
            keys[place.context] = key
            fillIn(place.context)
            needsRefresh()
        case .disappeared(let context):
            keys[context] = nil
            stopRepeating(context)
            if armed?.context == context { armed = nil }
        case .settings(let place):
            guard var key = keys[place.context] else { return }
            key.place.settings = place.settings
            key.settings = KeySettings(place.settings)
            key.reading = 0
            keys[place.context] = key
            if armed?.context == place.context { armed = nil }
            needsRefresh()
        case .title(let context, let title):
            keys[context]?.ownTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            needsRefresh()
        case .keyDown(let place): press(place)
        case .dialDown(let place):
            dialPressed[place.context] = Date()
            press(place)
        case .touched(let place, let hold): if !hold { press(place) }
        case .keyUp(let context): stopRepeating(context)
        case .dialTurned(let place, let ticks): turn(place, ticks)
        case .panelOpened(let action, let context):
            panel = (action, context)
            panelSent = [:]
        case .panelClosed(let context): if panel?.context == context { panel = nil }
        case .panelSaid(let action, let context, let payload): panelSaid(payload, action: action, context: context)
        case .deckConnected(let id, let type):
            deckTypes[id] = type
            for context in keys.keys where keys[context]?.place.device == id { keys[context]?.sent = nil }
            needsRefresh()
        case .deckDisconnected: break       // its keys are said to go and come back on their own
        case .wokeUp: link.wokeUp()
        }
    }

    // MARK: - Presses

    private func press(_ place: DeckEvent.Place) {
        guard DeckAction.isOurs(place.action) else { return }
        var key = keys[place.context] ?? Key(place: place, settings: KeySettings(place.settings))
        let context = place.context
        if armed?.context != context || Date() >= armed!.until { armed = nil }
        if let count = readingCount(key) {
            if count > 0 { keys[context]?.reading = (key.reading + 1) % count }
            return needsRefresh()
        }
        // Nothing chosen, or a variable that is only shown.
        if key.settings.isNew || key.settings.what == .variable && key.settings.value == nil { return }
        if let armed, Date() < armed.from { return }
        if isHeldBack(key.settings) { return line.send(DeckCommand.alert(context)) }
        let devices = key.settings.what == .device ? key.settings.devices.compactMap(house.facts) : []
        if armed == nil, key.settings.what == .group || devices.contains(where: { $0.style.semantics == .position }) {
            if let last = lastPresses[context], Date().timeIntervalSince(last) < Self.bounceSeconds { return }
            // A finger doesn't bounce by way of another key: Open, Closed and Open again are three presses.
            if !place.inMultiAction { lastPresses = [:] }
            lastPresses[context] = Date()
        }
        // The second press of a door: what the first one asked about, and nothing else.
        if let armed {
            self.armed = nil
            return submit(Waiting(context: context, settings: key.settings, live: true, since: Date(), confirmed: armed.orders))
        }
        // A dial turned to a level: the press sets that level, and nothing else. Fully open or closed goes the way a
        // press does, through the room's variable where there is one.
        if place.isDial, let level = aimed(context), let facts = devices.first {
            aims[context] = nil
            if facts.style.semantics == .position, level == 0 || level == 100 { key.settings.press = level == 100 ? .on : .off }
            else { key.settings.press = .level; key.settings.level = max(level, facts.style.semantics == .position ? 0 : 1) }
            if level == 0, facts.style.semantics != .position { key.settings.press = .off }
        } else if place.isDial { aims[context] = nil }
        // A door never waits for a connection: it needs its state as it is now.
        let asks = rules.asks(key.settings)
        // What a dial was just turned to and hasn't been sent: the press counts from there, and it isn't sent afterwards.
        for id in key.settings.devices { turns.removeValue(forKey: id)?.task?.cancel() }
        waiting[key.settings.subject + Self.turn] = nil
        // Not known yet: a moment is waited for that, and if it is a door after all the press is dropped.
        let knows = house.knowsDevices && (key.settings.what != .group || house.knowsGroups)
        if asks, knows, place.inMultiAction { return dropped(context) }
        submit(Waiting(context: context, settings: key.settings, live: asks && knows, since: Date()))
        if !place.isDial, !place.inMultiAction, !devices.isEmpty, [.brighter, .dimmer].contains(key.settings.press) { startRepeating(place) }
    }

    /// How many readings a key that only shows them can go through; nil for any other key.
    private func readingCount(_ key: Key) -> Int? {
        guard rules.isReading(key.settings) else { return nil }
        return rules.facts(key.settings)?.first.map { FaceMaker.readings($0.fixture, style: $0.style).count }
    }

    /// Brighter and Dimmer go on while the key is held, as a wall dimmer does.
    private func startRepeating(_ place: DeckEvent.Place) {
        stopRepeating(place.context)
        repeats[place.context] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            for _ in 0..<25 {
                guard !Task.isCancelled, let self, let key = self.keys[place.context], self.house.indigo.isFresh(.device) else { return }
                self.submit(Waiting(context: place.context, settings: key.settings, live: true, since: Date()))
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private func stopRepeating(_ context: String) {
        repeats.removeValue(forKey: context)?.cancel()
    }

    // MARK: - Dials

    /// Turning sets a level: the strip follows the hand, and Indigo gets the newest level a few times a second.
    private func turn(_ place: DeckEvent.Place, _ ticks: Int) {
        guard let key = keys[place.context], key.settings.what == .device, key.settings.devices.count == 1 else { return }
        let id = key.settings.devices[0]
        if let count = readingCount(key) {
            guard count > 0 else { return }
            keys[place.context]?.reading = ((key.reading + (ticks > 0 ? 1 : -1)) % count + count) % count
            return needsRefresh()
        }
        // The hand often turns a little while it presses.
        if Date().timeIntervalSince(dialPressed[place.context] ?? .distantPast) < 0.3 { return }
        if let facts = house.facts(id), choosesFirst(key.settings, facts) { return aim(place.context, facts, ticks) }
        guard let facts = house.facts(id), !facts.isReadOnly, !house.asks(facts), !PressRules.disabled([facts]),
              facts.style.semantics == .power, PressRules.level(facts) != nil else { return }
        guard house.indigo.isFresh(.device) else {
            if banner(place.context) == nil { dropped(place.context) }
            return
        }
        let wanted: Int
        if let speeds = FanSpeeds(facts) {
            let now = rules.speed(facts, speeds)
            wanted = speeds.level(min(max(now + (ticks > 0 ? 1 : -1), 0), speeds.count))
        } else {
            wanted = PressRules.stepped(rules.levelNow(facts), by: ticks * 2)
        }
        expectedLevels[id] = (wanted, Date().addingTimeInterval(Self.expectSeconds))
        needsRefresh()
        let gap = 0.15 - Date().timeIntervalSince(turns[id]?.last ?? .distantPast)
        guard turns[id]?.task == nil else { return }
        let send: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.turns[id] = (Date(), nil)
            // With the level as it is by then.
            self.submit(Waiting(context: place.context, settings: key.settings, live: true, since: Date(),
                                level: self.expectedLevel(id) ?? wanted))
        }
        if gap <= 0 { return send() }
        turns[id] = (turns[id]?.last ?? .distantPast, Task {
            try? await Task.sleep(for: .seconds(gap))
            if !Task.isCancelled { send() }
        })
    }

    /// Whether turning this dial only chooses a level: always for a shade, and for a dimmer or fan when the key says so.
    func choosesFirst(_ settings: KeySettings, _ facts: DeviceFacts) -> Bool {
        if PressRules.aims(facts) { return true }
        return settings.dialChooses == true && PressRules.dims(facts) || settings.dialChooses == true && FanSpeeds(facts) != nil && !facts.needsConfirmation
    }

    /// Moves the chosen level, from where it was chosen or from where the device is; nothing is sent.
    private func aim(_ context: String, _ facts: DeviceFacts, _ ticks: Int) {
        guard !facts.isReadOnly, !house.asks(facts), !PressRules.disabled([facts]), let now = PressRules.level(facts) else { return }
        let from = aimed(context) ?? (expectedLevel(facts.fixture.id) ?? now)
        let wanted: Int
        if let speeds = FanSpeeds(facts) {
            wanted = speeds.level(min(max(speeds.speed(level: from) + (ticks > 0 ? 1 : -1), 0), speeds.count))
        } else {
            // Shades in fives, which is as close as they stop; lights in twos, as when turned at once.
            let step = facts.style.semantics == .position ? 5 : 2
            wanted = min(max((from / step + ticks) * step, 0), 100)
        }
        aims[context] = (wanted, Date().addingTimeInterval(aimSeconds))
        needsRefresh()
        refresh(after: aimSeconds + 0.1)
    }

    /// The level a dial was turned to and not yet pressed for.
    func aimed(_ context: String) -> Int? { aims[context].flatMap { Date() < $0.until ? $0.level : nil } }

    func expectedLevel(_ id: Int) -> Int? { expectedLevels[id].flatMap { Date() < $0.until ? $0.level : nil } }

    private var rules: PressRules {
        PressRules(house: house, expectedLevel: { [weak self] in self?.expectedLevel($0) },
                   expectedState: { [weak self] in self?.expectedStates[$0].flatMap { Date() < $0.until ? $0.active : nil } })
    }

    // MARK: - Sending, or waiting a moment

    /// A dial's newest level waits beside a press on the same thing, not in its place.
    private static let turn = " turn"

    /// One press for each thing it acts on: a second one, from any deck, takes the place of the one still waiting, so two
    /// presses never undo each other when the connection comes back.
    private func submit(_ press: Waiting) {
        let subject = press.settings.subject + (press.level == nil ? "" : Self.turn)
        let before = waiting[subject]
        var press = press
        // The three seconds are the first press's: pressing again doesn't keep it waiting for longer.
        if let before, !press.live, !before.live { press.since = max(before.since, Date().addingTimeInterval(-Self.patience)) }
        pressNumber += 1
        press.number = pressNumber
        // Open, then Closed, for the same shades: the last one counts here too.
        if press.settings.what == .group, case let devices = Set(press.settings.lit.map(\.id)), !devices.isEmpty {
            for (other, earlier) in waiting where earlier.settings.what == .group && Set(earlier.settings.lit.map(\.id)) == devices { waiting[other] = nil }
        }
        waiting[subject] = press
        pump()
        guard waiting[subject] != nil else { return }
        refresh(after: 0.12)
        refresh(after: Self.patience + 0.02)
    }

    private func feeds(_ press: Waiting) -> [IndigoStore.Feed] {
        press.confirmed.map { Array(Set($0.map(\.feed))) } ?? rules.feeds(press.settings)
    }

    /// Sends what can go now, in the order it was pressed, and drops what waited too long. Nothing dropped is ever sent
    /// later, and nothing dropped or refused stops what was pressed after it.
    private func pump() {
        /// What a press before this one is waiting for.
        enum Ahead { case nothing, proof, lists }
        var ahead = Ahead.nothing
        for (subject, press) in waiting.sorted(by: { $0.value.number < $1.value.number }) {
            let feeds = feeds(press)
            let ready = feeds.allSatisfy(house.indigo.isFresh) && (press.settings.what == .variable || house.knowsDevices) && (press.settings.what != .group || house.knowsGroups)
            guard ready, ahead != .lists else {
                // A door's second press and a dial don't wait for the lists of another key's press either.
                if press.live || Date().timeIntervalSince(press.since) >= Self.patience {
                    waiting[subject] = nil
                    dropped(press.context)
                } else {
                    ahead = .lists
                    link.pressWaits()
                    refresh(after: 0.26)
                }
                continue
            }
            if Date().timeIntervalSince(press.since) >= Self.patience {
                waiting[subject] = nil
                dropped(press.context)
                continue
            }
            guard ahead == .nothing else { continue }
            let now = Date()
            if feeds.allSatisfy({ now.timeIntervalSince(proven[$0] ?? .distantPast) < 2 }) {
                waiting[subject] = nil
                carryOut(press)
            } else {
                ahead = .proof
                if !proving { prove(feeds) }
            }
        }
    }

    /// Asks Indigo for a sign of life before a press is sent: a connection can be dead and still look open, and a command
    /// written into it would be lost, or arrive much later. At home this takes a few thousandths of a second.
    private func prove(_ feeds: [IndigoStore.Feed]) {
        proving = true
        Task {
            let answered = await answers(feeds)
            proving = false
            if answered {
                for feed in feeds { proven[feed] = Date() }
            } else {
                proven = [:]
                if house.indigo.isConnected { link.lost() }
            }
            pump()
            needsRefresh()
        }
    }

    private func answers(_ feeds: [IndigoStore.Feed]) async -> Bool {
        if let alive { return await alive(feeds) }
        return await withTaskGroup(of: Bool.self) { group in
            for feed in feeds { group.addTask { [indigo = house.indigo] in await indigo.isAnswering(feed, within: 1) } }
            return await group.reduce(true) { $0 && $1 }
        }
    }

    private func carryOut(_ press: Waiting) {
        let decision: Decision
        if let confirmed = press.confirmed { decision = .act(confirmed) }
        else if let level = press.level { decision = press.settings.devices.first.map { rules.decideLevel($0, level) } ?? .refuse }
        else { decision = rules.decide(press.settings) }
        switch decision {
        case .refuse:
            lastPresses[press.context] = nil
            line.send(DeckCommand.alert(press.context))
        case .confirm(let verb, let orders):
            // Only an answer to a press just made asks for the second one.
            guard press.live else { return dropped(press.context) }
            // Nothing may cover the question, such as "Not sent" from a moment ago.
            banners[press.context] = nil
            armed = (press.context, orders, verb, Date().addingTimeInterval(Self.questionSeconds), Date().addingTimeInterval(confirmSeconds))
            refresh(after: confirmSeconds + 0.02)
        case .act(let orders, let going):
            guard !orders.isEmpty, orders.allSatisfy({ carryOut($0, for: press.context) }) else { return dropped(press.context) }
            let expect = Date().addingTimeInterval(Self.expectSeconds), until = Date().addingTimeInterval(Self.movingSeconds)
            for order in orders {
                if case .set(let id, let active) = order { (expectedStates[id], expectedLevels[id]) = ((active, expect), nil) }
                if case .level(let id, let level) = order { (expectedStates[id], expectedLevels[id]) = (nil, (level, expect)) }
            }
            if let going {
                // Shades take their time, and until they show it the opposite is of where they were sent.
                if let up = going.up { for id in going.shades { expectedStates[id] = (up, until) } }
                for name in Self.names(going) { moving[name] = Way(up: going.up, until: until, throughVariable: !going.variables.isEmpty) }
                for id in going.shades { moving["d\(id)"]?.from = house.facts(id).flatMap(ShadeRules.percentOpen) }
                refresh(after: Self.movingSeconds + 0.02)
            }
            if press.settings.what != .device, going?.up == nil {
                show(.sent, on: press.context, for: 1.5)
            }
            refresh(after: Self.expectSeconds + 0.02)
        }
        needsRefresh()
    }

    private func carryOut(_ order: Order, for context: String) -> Bool {
        guard case .variableAgain(let id, let value) = order else { return send(order, for: context) }
        guard send(.variable(id, "mixed"), for: context) else { return false }
        Task { [weak self] in await self?.finish(id, value, for: context) }
        return true
    }

    /// The value a second after "mixed", or not at all: after about three seconds it would be a surprise, also when this
    /// Mac slept meanwhile. Then the key says so, and shows that the variable is left at "mixed".
    private func finish(_ id: Int, _ value: String, for context: String) async {
        let begun = Date()
        try? await Task.sleep(for: .seconds(1))
        while true {
            if house.indigo.isFresh(.variable) {
                // Changed meanwhile, by a wall switch or another key: the newer one stands.
                guard let now = house.indigo.variables[id]?.value, now == "mixed" || now == value else { return }
            }
            guard Date().timeIntervalSince(begun) < Self.patience else {
                for name in moving.keys where moving[name]?.throughVariable == true { moving[name] = nil }
                return dropped(context)
            }
            if house.indigo.isFresh(.variable), await answers([.variable]), Date().timeIntervalSince(begun) < Self.patience,
               let now = house.indigo.variables[id]?.value, now == "mixed" || now == value {
                if !send(.variable(id, value), for: context) { dropped(context) }
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private func send(_ order: Order, for context: String) -> Bool {
        if let ordersTaken { return ordersTaken(order) }
        let sent = write(order)
        var devices: [Int] = []
        switch order {
        case .set(let id, _), .level(let id, _): devices = [id]
        case .run, .variable, .variableAgain: break
        }
        sends.removeAll { Date().timeIntervalSince($0.at) > 10 }
        sends.append((house.indigo.lastCommandID, context, devices, Date()))
        return sent
    }

    private func write(_ order: Order) -> Bool {
        let indigo = house.indigo
        guard indigo.isConnected else { return false }
        switch order {
        case .set(let id, let active):
            guard let facts = house.facts(id) else { return false }
            indigo.setActive(facts, active)
            return true
        case .level(let id, let level):
            guard let facts = house.facts(id) else { return false }
            indigo.setLevel(facts, level)
            return true
        case .run(let id):
            indigo.executeActionGroup(id)
            return true
        case .variable(let id, let value), .variableAgain(let id, let value):
            return indigo.updateVariable(id, value: value)
        }
    }

    /// The press wasn't sent: Stream Deck's yellow warning, and the words on the key.
    private func dropped(_ context: String) {
        lastPresses[context] = nil
        line.send(DeckCommand.alert(context))
        show(.notSent, on: context, for: 2)
    }

    private func show(_ banner: KeyFace.Banner, on context: String, for seconds: Double) {
        banners[context] = (banner, Date().addingTimeInterval(seconds))
        refresh(after: seconds + 0.02)
        needsRefresh()
    }

    private func banner(_ context: String) -> KeyFace.Banner? {
        if let (banner, until) = banners[context], Date() < until {
            // A key that lights up has said it already.
            if banner == .sent, let key = keys[context], rules.isLit(key.settings) == true { return nil }
            return banner
        }
        if let armed, armed.context == context, Date() < armed.until { return .confirm(armed.verb) }
        if waiting.contains(where: { $0.value.context == context && $0.value.level == nil && Date().timeIntervalSince($0.value.since) > 0.1 }) { return .waiting }
        return nil
    }

    // MARK: - Shades on their way

    private static func names(_ going: Decision.Moving) -> [String] {
        going.shades.map { "d\($0)" } + going.variables.map { "v\($0)" }
    }

    private func way(_ going: Decision.Moving) -> Bool? {
        let now = Date()
        return Self.names(going).compactMap { moving[$0] }.filter { now < $0.until && $0.up != nil }.max { $0.until < $1.until }?.up
    }

    /// Only for a key that sets a shade variable, and only while shades moved by such a variable are on their way: two
    /// opposite values close together can make the house's shade triggers set each other off without end (CLAUDE.md).
    /// Every other key acts at once, the opposite one above all.
    private func isHeldBack(_ settings: KeySettings) -> Bool {
        let through = rules.throughVariables(settings)
        guard !through.variables.isEmpty else { return false }
        let now = Date()
        return Self.names(.init(shades: through.shades, variables: through.variables)).contains { name in
            moving[name].map { $0.throughVariable && now < $0.until } ?? false
        }
    }

    // MARK: - Keeping the keys up to date

    private func watch() {
        house.watch { [weak self] in
            Task { @MainActor in
                self?.needsRefresh()
                self?.watch()
            }
        }
    }

    /// Redraws soon: at once when nothing happened for a while, and at most ten times a second when much does.
    private func needsRefresh() {
        guard refreshing == nil else { return }
        let pause = max(0.02, 0.1 - Date().timeIntervalSince(lastRefresh))
        refreshing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            self?.refreshing = nil
            self?.refresh()
        }
    }

    private func refresh(after seconds: Double) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.needsRefresh()
        }
    }

    func refresh() {
        lastRefresh = Date()
        if settings.apiKey.isEmpty {
            keyIsLockedAway = settings.keyIsLockedAway
            if keyIsLockedAway { refresh(after: 3) } else if settings.readKeyAgain() { link.lost() }
        } else { keyIsLockedAway = false }
        link.stateChanged()
        if house.indigo.isFresh(.device) {
            lastLive = Date()
            if !Panel.hasWorked { Panel.hasWorked = true }
        }
        house.refresh()
        settleExpectations()
        pump()
        for context in keys.keys { fillIn(context) }
        house.rememberingFacts { for context in keys.keys { draw(context) } }
        sendPanel()
    }

    /// Once Indigo shows what a key just did, the key goes by Indigo again.
    private func settleExpectations() {
        let now = Date()
        for (id, expected) in expectedLevels where now >= expected.until || turns[id]?.task == nil && house.facts(id).flatMap(PressRules.level) == expected.level { expectedLevels[id] = nil }
        for (id, expected) in expectedStates where now >= expected.until || house.facts(id).flatMap(PressRules.active) == expected.active { expectedStates[id] = nil }
        moving = moving.filter { now < $0.value.until }
        // A shade that Indigo shows going the other way isn't "Opening" any more: it was there and isn't now, or went the
        // wrong way from where it was. Right after the press Indigo still shows where it was, which says nothing.
        for (name, way) in moving where name.hasPrefix("d") {
            guard let up = way.up, let id = Int(name.dropFirst()), let height = house.facts(id).flatMap(ShadeRules.percentOpen) else { continue }
            if (height > ShadeRules.closedUpTo) == up { moving[name]?.arrived = true; continue }
            guard way.arrived || way.from.map({ up ? height < $0 : height > $0 }) == true else { continue }
            // The wait for a shade variable's triggers stays.
            if way.throughVariable { moving[name]?.up = nil } else { moving[name] = nil }
            expectedStates[id] = nil
        }
    }

    /// Indigo turned a command down, or it got lost on the way. Indigo gives back the number the command came with; where
    /// it doesn't, anything sent in the last seconds may be meant: those keys say they aren't sure, and how their devices
    /// are is asked anew.
    private func turnedDown(_ id: String?) {
        let recent = sends.filter { Date().timeIntervalSince($0.at) < 10 }
        let meant = id.map { id in recent.filter { $0.id == id } } ?? recent
        // With a number that isn't one of these it was something else, such as a list that was asked for.
        guard !meant.isEmpty else { return }
        sends.removeAll { one in meant.contains { $0.id == one.id } }
        for device in meant.flatMap(\.devices) {
            (expectedStates[device], expectedLevels[device], moving["d\(device)"]) = (nil, nil, nil)
        }
        let certain = id != nil || meant.count == 1
        for context in Set(meant.map(\.context)) {
            if certain { dropped(context) } else {
                line.send(DeckCommand.alert(context))
                show(.unsure, on: context, for: 3)
            }
        }
        if !certain { house.indigo.readAgain(devices: Array(Set(meant.flatMap(\.devices).compactMap { house.facts($0)?.actingID }))) }
    }

    private func linkState(_ key: Key) -> KeyFace.Link {
        let indigo = house.indigo
        // A group's press needs no devices, but what its key shows of them does.
        let feeds = rules.feeds(key.settings) + (key.settings.lit.isEmpty ? [] : [.device])
        if feeds.allSatisfy(indigo.isFresh) { return .live }
        if indigo.isConnected { return .reconnecting }
        if indigo.keyRefused || indigo.certificateMismatch != nil { return .offline }
        let since = Date().timeIntervalSince(lastLive ?? started)
        if since < offlineAfter {
            if !offlineTimer {
                offlineTimer = true
                Task { [weak self, offlineAfter] in
                    try? await Task.sleep(for: .seconds(offlineAfter - since + 0.05))
                    self?.offlineTimer = false
                    self?.needsRefresh()
                }
            }
            return .reconnecting
        }
        return .offline
    }

    private let started = Date()
    private var offlineTimer = false

    func face(_ context: String) -> KeyFace? {
        guard let key = keys[context] else { return nil }
        if keyIsLockedAway { return .message("lock.fill", "Keychain locked", name: "Unlock it") }
        if house.indigo.isDemo == false, settings.keyGrant == nil || settings.endpoints().isEmpty {
            return .message("gearshape.fill", "Set up", name: "Select this key")
        }
        let maker = FaceMaker(house: house, rules: rules, moving: { [weak self] in self?.way($0) },
                              heldBack: { [weak self] in self?.isHeldBack($0) ?? false })
        var face = maker.face(key.settings, reading: key.reading)
        face.link = linkState(key)
        if face.link == .offline {
            // Too long ago to show as how things are.
            if face.lit != nil { face.lit = false }
            // An action group's key keeps its name, which is what it is found by.
            if key.settings.what == .group, !key.settings.isNew { face.hint = "Offline" } else {
                face.state = "Offline"
                face.hint = nil
            }
            face.level = nil
        }
        if let level = aimed(context), face.link == .live {
            face.hint = "Press: \(level)%"
            face.level = level
        }
        face.banner = banner(context)
        face.ownTitle = key.ownTitle && !key.place.isDial
        return face
    }

    private func draw(_ context: String) {
        guard let face = face(context), let key = keys[context], face != key.sent else { return }
        // A Virtual Stream Deck (type 11) draws its keys larger than the 72 points of a real one.
        let pixels = key.place.isDial ? 0 : deckTypes[key.place.device] == 11 ? 288 : 144
        let cacheKey = PictureKey(face: face, pixels: pixels)
        guard let picture = pictures[cacheKey] ?? (key.place.isDial ? FaceDrawing.strip(face) : FaceDrawing.key(face, pixels: pixels)) else { return }
        if pictures.count > 400 { pictures.removeAll() }
        pictures[cacheKey] = picture
        keys[context]?.sent = face
        picturesSent += 1
        line.send(key.place.isDial ? DeckCommand.strip(picture, context: context) : DeckCommand.image(picture, context: context))
    }

    /// A new key while "fill" is on takes the next device or action group of the chosen folder, and keeps it.
    private func fillIn(_ context: String) {
        guard fill.isOn, let key = keys[context], key.settings.isNew, house.indigo.isFresh(.device), house.indigo.isFresh(.action) else { return }
        let others = keys.values.filter { $0.place.device == key.place.device }.map(\.settings)
        let taken = Set(fill.what == .group ? others.compactMap(\.group) : others.flatMap(\.devices))
        guard let next = fill.next(in: house, taken: taken) else { return }
        let id = JSONValue.number(Double(next.id))
        let settings = JSONValue.object(["what": .string(fill.what.rawValue), "lastName": .string(next.name)]
            .merging(fill.what == .group ? ["group": id] : ["devices": .array([id])]) { $1 })
        keys[context]?.place.settings = settings
        keys[context]?.settings = KeySettings(settings)
        line.send(DeckCommand.settings(settings, context: context))
        needsRefresh()
    }

    // MARK: - The settings panel

    private func panelSaid(_ payload: JSONValue, action: String, context: String) {
        // Answers go to the key the panel is open for, also if the app passes on the panel's own name instead.
        if panel == nil || keys[context] != nil { panel = (action, context) }
        switch payload["do"]?.string {
        case "hello": panelSent = [:]
        case "connect":
            // Only ever sealed: the Stream Deck app writes what passes through it into its logs.
            if payload["key"] != nil { return tellPanel("problem", "The API key couldn\u{2019}t be encrypted on its way here, so nothing was saved or sent.") }
            let key = payload["sealed"].flatMap(seal.open)
            if payload["sealed"] != nil, key == nil { return tellPanel("problem", "The API key didn\u{2019}t arrive in one piece. Type it again.") }
            if key == nil, settings.keyIsLockedAway { return tellPanel("problem", Panel.lockedWords) }
            let signature = settings.connectionSignature
            let places = Panel.sorted(home: payload["home"]?.string ?? "", reflector: payload["reflector"]?.string ?? "")
            if places.home.trimmingCharacters(in: .whitespaces).isEmpty, places.reflector.trimmingCharacters(in: .whitespaces).isEmpty {
                return tellPanel("problem", "Type the address of the Indigo Mac, such as indigo-mac.local or 192.168.1.20.")
            }
            if settings.apiKey.isEmpty, (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return tellPanel("problem", "Type the API key from Indigo too.")
            }
            if let problem = settings.commitConnection(host: places.home, reflector: places.reflector, apiKey: key) {
                return tellPanel("problem", problem)
            }
            // Another address may be another house: what is known about locks and groups is read anew.
            if settings.connectionSignature != signature { house.forget() }
            // Test also when nothing was changed.
            if settings.connectionSignature == signature { house.indigo.reconnectNow() }
            panelSent = [:]
        case "trust":
            // Exactly the certificate the panel showed.
            guard let changed = house.indigo.certificateMismatch, payload["new"]?.string == IndigoTrust.short(changed.presented) else { return }
            house.indigo.trustNewCertificate()
        case "forget":
            settings.resetConnection()
            house.indigo.resetConnectionState()
            house.forget()
            Panel.hasWorked = false
            lastLive = nil
            panelSent = [:]
        case "litNow":
            // Those asked about, or else the devices the House Touch plugin in Indigo says the group or the shade variable works.
            let asked = (payload["devices"]?.array ?? []).compactMap(\.int)
            let variable = payload["variable"]?.int.flatMap { house.indigo.variables[$0] }
            let devices = !asked.isEmpty ? asked : variable.map { rules.shades(of: [$0]) } ?? house.devicesWorked(by: payload["group"]?.int)
            let lit = rules.asTheyAre(devices).map { one -> [String: Any] in one.level.map { ["id": one.id, "level": $0] } ?? ["id": one.id, "on": one.on] }
            let silent = devices.compactMap(house.facts).filter { !$0.device.errorState.isEmpty }.map(\.name)
            guard let panel else { return }
            return line.send(DeckCommand.panel(["show": "lit", "lit": lit, "silent": silent], action: panel.action, context: panel.context))
        case "chose":
            if let icon = payload["icon"]?.string { Recent.chose(icon: icon) }
            else if let what = payload["what"]?.string.flatMap(KeySettings.What.init), let id = payload["id"]?.int { Recent.chose(what, id, folder: payload["folder"]?.string ?? "") }
        case "fill":
            fill.set(KeySettings.What(rawValue: payload["what"]?.string ?? "") == .group ? .group : .device, folder: payload["folder"]?.int.flatMap { $0 > 0 ? $0 : nil })
        default: return
        }
        needsRefresh()
    }

    private func tellPanel(_ state: String, _ words: String) {
        guard let panel else { return }
        line.send(DeckCommand.panel(["show": "refused", "state": state, "words": words], action: panel.action, context: panel.context))
    }

    /// Sends the open panel what changed since the last time.
    private func sendPanel() {
        guard let panel else { return }
        let maker = Panel(house: house, settings: settings, fill: fill, sealKey: seal.publicKey)
        let key = keys[panel.context]?.settings ?? KeySettings()
        var messages = [maker.connection()]
        if !house.indigo.devices.isEmpty { messages += [maker.lists(key.what), maker.chosen(key, rules)] }
        for message in messages {
            guard let name = message["show"] as? String,
                  let data = try? JSONSerialization.data(withJSONObject: message, options: .sortedKeys) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            guard panelSent[name] != text else { continue }
            panelSent[name] = text
            line.send(DeckCommand.panel(message, action: panel.action, context: panel.context))
        }
    }
}
