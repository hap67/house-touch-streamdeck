import XCTest
@testable import IndigoHomeCore

/// Notifications in the app: the rules it shares with the plugin, what it shows at home, and setting up Prowl.
@MainActor
final class NotificationsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "notifications-tests"
    private var settings: ServerSettings!
    private var savedPractice = false, savedHide = false

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        LayoutStore.cacheFolderForTests = FileManager.default.temporaryDirectory.appending(path: "notify-\(UUID())")
        settings = ServerSettings()
        (savedPractice, savedHide) = (settings.practiceMode, settings.hideZWaveAlerts)
        settings.practiceMode = false
        settings.hideZWaveAlerts = false
        DeviceKinds.set([:])
        DeviceAliases.set([:])
    }

    override func tearDown() async throws {
        (settings.practiceMode, settings.hideZWaveAlerts) = (savedPractice, savedHide)
        defaults.removePersistentDomain(forName: suite)
        DeviceKinds.set([:])
        LayoutStore.cacheFolderForTests = nil
    }

    private func shared<T: Decodable>(_ type: T.Type, _ file: String) throws -> T {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Server/tests/\(file)").standardizedFileURL
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    // MARK: The rules shared with the plugin

    private func level(_ word: String?) -> IndigoAlert.Level { word.flatMap(IndigoAlert.Level.init(stored:)) ?? .warning }

    private func change(_ choices: inout AlertChoices, _ raw: JSONValue?) {
        if let indigo = raw?["indigo"]?.string { choices.indigo = AlertChoices.FromIndigo(rawValue: indigo)! }
        if let value = raw?["open"]?.bool { choices.open = value }
        if let value = raw?["battery"]?.bool { choices.battery = value }
        if let value = raw?["error"]?.bool { choices.error = value }
        if let value = raw?["quiet"]?.bool { choices.quiet = value }
    }

    /// `notify_cases.json`, which test_notify.py gives to the plugin's ledger.
    func testTheLedgerDecidesAsThePluginDoes() throws {
        let cases = try XCTUnwrap(try shared(JSONValue.self, "notify_cases.json")["cases"]?.array)
        XCTAssertGreaterThan(cases.count, 10)
        for test in cases {
            let name = test["name"]?.string ?? ""
            var ledger = AlertLedger(), choices = AlertChoices()
            change(&choices, test["choices"])
            for step in test["steps"]?.array ?? [] {
                change(&choices, step["choices"])
                let at = try XCTUnwrap(step["at"]?.double)
                let alerts = try (step["alerts"]?.array ?? []).map { raw in
                    LedgerAlert(id: raw["id"]?.string ?? "", kind: try XCTUnwrap(LedgerAlert.Kind(rawValue: raw["kind"]?.string ?? "")),
                                level: level(raw["level"]?.string), title: raw["title"]?.string ?? "",
                                text: raw["text"]?.string ?? "", raised: raw["raised"]?.double ?? 0,
                                acknowledged: raw["acked"]?.bool ?? false)
                }
                func kinds(_ value: JSONValue?) -> Set<LedgerAlert.Kind>? {
                    value?.array.map { Set($0.compactMap { LedgerAlert.Kind(rawValue: $0.string ?? "") }) }
                }
                let messages = ledger.decide(at, alerts, scanned: kinds(step["kinds"]) ?? Set(LedgerAlert.Kind.allCases),
                                             choices: choices, fresh: kinds(step["fresh"]) ?? [])
                let expected = step["expect"]?.array ?? []
                XCTAssertEqual(messages.map(\.title), expected.map { $0.string ?? $0["title"]?.string ?? "" }, "\(name), at \(at)")
                for (message, wanted) in zip(messages, expected) {
                    if let text = wanted["text"]?.string { XCTAssertEqual(message.text, text, "\(name), at \(at)") }
                }
            }
        }
    }

    /// `house_alert_cases.json`: what the plugin works out for people who don't have the app open is what Alerts shows.
    func testTheHousesAlertsAreTheSameInThePlugin() throws {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let classes = ["dimmer": "DimmerDevice", "relay": "RelayDevice", "sensor": "SensorDevice"]
        for test in try XCTUnwrap(try shared(JSONValue.self, "house_alert_cases.json")["cases"]?.array) {
            let now = Date()
            func ago(_ value: JSONValue?) -> JSONValue { .string(stamp.string(from: now.addingTimeInterval(-(value?.double ?? 0) - 1))) }
            let devices: [JSONValue] = (test["devices"]?.array ?? []).map { raw in
                var fields: [String: JSONValue] = [
                    "class": .string("indigo.\(classes[raw["kind"]?.string ?? ""]!)"), "supportsOnState": .bool(true),
                    "lastChanged": ago(raw["changedAgo"]), "lastSuccessfulComm": ago(raw["heardAgo"])]
                for (from, to) in [("id", "id"), ("name", "name"), ("enabled", "enabled"), ("on", "onState"), ("model", "model"),
                                   ("subType", "subType"), ("error", "errorState"), ("battery", "batteryLevel")] {
                    fields[to] = raw[from]
                }
                return .object(fields)
            }
            DeviceKinds.set(Dictionary(uniqueKeysWithValues: (test["kinds"]?.object ?? [:]).map { (Int($0.key)!, DeviceStyle(rawValue: $0.value.string!)!) }))
            let indigo = IndigoStore(settings: settings)
            indigo.loadForTests(devices: devices, tags: [])
            let layout = LayoutStore()
            layout.layout = FloorplanLayout(areas: [Area(name: "Main", placements: (test["plan"]?.array ?? []).map {
                Placement(kind: .device, objectId: $0["id"]!.int!, x: 0, y: 0, style: DeviceStyle(rawValue: $0["style"]!.string!)!,
                          invert: $0["invert"]?.bool ?? false)
            })])
            let found = HomeNotifications.all(AlertsModel(indigo: indigo, layout: layout, plugin: nil))
            XCTAssertEqual(found.map { [$0.id, $0.title] }.sorted { $0[0] < $1[0] },
                           (test["expect"]?.array ?? []).map { ($0.array ?? []).map { $0.string ?? "" } }, test["name"]?.string ?? "")
        }
    }

    /// The Alerts page goes by the door's own state too: an error made a closed one look open ("no ack for 60 minutes").
    func testTheAlertsPageListsOnlyDoorsThatAreOpen() {
        func device(_ id: Int, _ name: String, on: Bool, error: String = "", kind: String = "RelayDevice") -> JSONValue {
            .object(["id": .number(Double(id)), "name": .string(name), "class": .string("indigo.\(kind)"), "enabled": .bool(true),
                     "onState": .bool(on), "supportsOnState": .bool(true), "errorState": .string(error),
                     "lastChanged": .string("2026-01-01T08:00:00")])
        }
        func opens(_ house: House) -> [HomeAlert] { house.alerts.items.filter { $0.kind == .open } }
        let house = house()
        for open in [false, true] {
            // Z-Wave trouble left out on this device.
            settings.hideZWaveAlerts = true
            house.alerts.layout.layout = FloorplanLayout(areas: [])
            house.indigo.loadForTests(devices: [device(1, "Garage Door", on: open, error: "no ack")], tags: [])
            var found = opens(house)
            XCTAssertEqual(found.map(\.id), open ? ["open-1"] : [])
            XCTAssertEqual(house.alerts.items.count, found.count)
            if let door = found.first {
                XCTAssertTrue(door.title.hasPrefix("Garage Door open for "), door.title)
                XCTAssertTrue(door.detail.hasPrefix("Since "), door.detail)
            }
            // Shown on a plan through another device, which has an error.
            settings.hideZWaveAlerts = false
            house.alerts.layout.layout = FloorplanLayout(areas: [Area(name: "Main", placements: [
                Placement(kind: .device, objectId: 1, x: 0, y: 0, style: .garage, controlledBy: 2)])])
            house.indigo.loadForTests(devices: [device(1, "Garage Door", on: false), device(2, "Opener", on: open, error: "fault")], tags: [])
            found = opens(house)
            XCTAssertEqual(found.map(\.id), open ? ["open-1"] : [])
            if let door = found.first { XCTAssertTrue(door.title.hasPrefix("Garage Door open for "), door.title) }
            XCTAssertTrue(house.alerts.items.contains { $0.id == "error-2" })
        }
    }

    /// Choices and settings from before a kind existed, or with a word from a newer build.
    func testChoicesWithSomethingMissing() throws {
        func read(_ text: String) throws -> AlertChoices { try JSONDecoder().decode(AlertChoices.self, from: Data(text.utf8)) }
        XCTAssertEqual(try read("{}"), AlertChoices())
        var some = AlertChoices()
        some.open = false
        some.error = true
        XCTAssertEqual(try read(#"{"open":false,"error":true,"indigo":"everything"}"#), some)
        let setting = try JSONDecoder().decode(HomeNotifications.Setting.self, from: Data(#"{"on":true,"choices":{"battery":false}}"#.utf8))
        XCTAssertTrue(setting.on)
        XCTAssertFalse(setting.choices.battery)
        XCTAssertEqual(try JSONDecoder().decode(HomeNotifications.Setting.self, from: Data("{}".utf8)), HomeNotifications.Setting())
    }

    /// A door left open that also has an error: the Alerts page shows the error instead of it, as before; a
    /// notification tells of both.
    func testADoorLeftOpenWithAnError() {
        let house = house()
        house.indigo.loadForTests(devices: [.object([
            "id": .number(1), "name": .string("Garage Door"), "class": .string("indigo.RelayDevice"), "enabled": .bool(true),
            "onState": .bool(true), "supportsOnState": .bool(true), "errorState": .string("no ack"),
            "lastChanged": .string("2026-01-01T08:00:00")])], tags: [])
        XCTAssertEqual(house.alerts.items.map(\.id), ["error-1"])
        XCTAssertEqual(Set(HomeNotifications.all(house.alerts).map(\.id)), ["error:1", "open:1"])
        // Closed, with Z-Wave trouble left out on this device: nothing about a door.
        settings.hideZWaveAlerts = true
        house.indigo.loadForTests(devices: [.object([
            "id": .number(1), "name": .string("Garage Door"), "class": .string("indigo.RelayDevice"), "enabled": .bool(true),
            "onState": .bool(false), "supportsOnState": .bool(true), "errorState": .string("no ack"),
            "lastChanged": .string("2026-01-01T08:00:00")])], tags: [])
        XCTAssertEqual(HomeNotifications.all(house.alerts), [])
    }

    // MARK: At home

    private final class System: NotificationSystem {
        var answer = HomeNotifications.Allowed.notAsked, agrees = true
        var asked = 0, withdrawn = 0
        var shown: [(title: String, sound: Bool)] = []
        var titles: [String] { shown.map(\.title) }

        func allowed() async -> HomeNotifications.Allowed { answer }
        func ask() async -> Bool {
            asked += 1
            answer = agrees ? .yes : .no
            return agrees
        }
        func show(title: String, text: String, sound: Bool) async { shown.append((title, sound)) }
        func withdrawAll() { withdrawn += 1 }
    }

    private struct House {
        let system: System
        let features: TestingFeatures
        let notifications: HomeNotifications
        let indigo: IndigoStore
        let alerts: AlertsModel
        /// How often the real notification center would have been made.
        let opened: () -> Int
    }

    private func house(feature: Bool = true, demo: Bool = false) -> House {
        let features = TestingFeatures(defaults: defaults, arguments: [])
        features.start(demo: false, mayChange: { true }, willSwitchOff: { _ in })
        features.set(.notifications, feature)
        let indigo = IndigoStore(settings: settings)
        indigo.loadForTests(devices: [], tags: [], demo: demo)
        indigo.setForTests(.connected(.local), variables: [])
        let system = System()
        var opened = 0
        let notifications = HomeNotifications(defaults: defaults, features: features, system: { opened += 1; return system })
        let alerts = AlertsModel(indigo: indigo, layout: LayoutStore(), plugin: nil)
        return House(system: system, features: features, notifications: notifications, indigo: indigo, alerts: alerts, opened: { opened })
    }

    private func alert(_ id: String, _ level: IndigoAlert.Level = .warning) -> IndigoAlert {
        IndigoAlert(id: id, title: id, message: "", level: level, raised: Date(timeIntervalSince1970: 5), acknowledged: nil,
                    acknowledgedBy: nil, source: .plugin)
    }

    func testPermissionIsAskedForOnlyWhenItIsSwitchedOn() async {
        let house = house()
        await house.notifications.look(house.alerts, profile: nil, now: 1000)
        house.notifications.start(demo: false)
        house.notifications.stop()
        XCTAssertEqual(house.opened(), 0)
        await house.notifications.refreshAllowed(demo: false)
        XCTAssertEqual(house.system.asked, 0)
        let on = await house.notifications.set(true, for: nil, demo: false)
        XCTAssertTrue(on)
        XCTAssertEqual(house.system.asked, 1)
        XCTAssertTrue(house.notifications.isOn(nil))
        // Another launch: on, and nothing is asked again.
        let again = HomeNotifications(defaults: defaults, features: house.features, system: { house.system })
        XCTAssertTrue(again.isOn(nil))
        XCTAssertFalse(again.isOn(UUID()), "each Profile switches its own on")
        XCTAssertEqual(house.system.asked, 1)
    }

    func testRefusedPermissionLeavesItOff() async {
        let house = house()
        house.system.agrees = false
        let on = await house.notifications.set(true, for: nil, demo: false)
        XCTAssertFalse(on)
        XCTAssertFalse(house.notifications.isOn(nil))
        XCTAssertEqual(house.notifications.allowed, .no)
    }

    func testNothingInTheDemoHouseOrWithTheFeatureOff() async {
        for (feature, demo) in [(false, false), (true, true)] {
            let house = house(feature: feature, demo: demo)
            let on = await house.notifications.set(true, for: nil, demo: demo)
            XCTAssertFalse(on)
            house.notifications.start(demo: demo)
            await house.notifications.refreshAllowed(demo: demo)
            await house.notifications.showTest(nil, demo: demo)
            house.alerts.pluginAlerts = [alert("Leak")]
            await house.notifications.look(house.alerts, profile: nil, now: 1000)
            await house.notifications.look(house.alerts, profile: nil, now: 2000)
            XCTAssertEqual(house.opened(), 0)
        }
        // Switched on at home, then the demo house: still nothing.
        let real = house()
        _ = await real.notifications.set(true, for: nil, demo: false)
        let demo = house(demo: true)
        demo.alerts.pluginAlerts = [alert("Leak")]
        for now in [1000.0, 1100, 1200] { await real.notifications.look(demo.alerts, profile: nil, now: now) }
        XCTAssertEqual(real.system.titles, [])
    }

    func testTellsWhatIsNewOnceHoweverManyWindowsLook() async {
        let house = house()
        _ = await house.notifications.set(true, for: nil, demo: false)
        house.alerts.pluginAlerts = [alert("Old")]
        func look(_ now: Double) async {
            async let one: Void = house.notifications.look(house.alerts, profile: nil, now: now)
            async let two: Void = house.notifications.look(house.alerts, profile: nil, now: now)
            _ = await (one, two)
        }
        await look(1000)
        house.alerts.pluginAlerts.append(alert("Also there while connecting"))
        await look(1010)
        await look(1021)
        XCTAssertEqual(house.system.titles, [])
        house.alerts.pluginAlerts.append(alert("Leak"))
        house.alerts.pluginAlerts.append(alert("Fire", .critical))
        await look(1030)
        await look(1040)
        XCTAssertEqual(house.system.titles, ["Fire", "Leak"])
        XCTAssertEqual(house.system.shown.map(\.sound), [false, true], "the app itself sounds a critical one")
        // Away and back: only what came up meanwhile.
        house.indigo.setForTests(.connecting)
        house.alerts.pluginAlerts = []
        await look(1050)
        house.indigo.setForTests(.connected(.local), variables: [])
        house.alerts.pluginAlerts = [alert("Leak"), alert("Fire", .critical), alert("Smoke")]
        await look(1060)
        await look(1081)
        XCTAssertEqual(house.system.titles, ["Fire", "Leak", "Smoke"])
    }

    func testAnotherProfileStartsAfresh() async {
        let house = house(), sam = UUID()
        _ = await house.notifications.set(true, for: nil, demo: false)
        _ = await house.notifications.set(true, for: sam, demo: false)
        house.alerts.pluginAlerts = [alert("Leak")]
        for now in [1000.0, 1030] { await house.notifications.look(house.alerts, profile: nil, now: now) }
        for now in [1040.0, 1070] { await house.notifications.look(house.alerts, profile: sam, now: now) }
        XCTAssertEqual(house.system.titles, [])
        await house.notifications.look(house.alerts, profile: UUID(), now: 1100)
        house.alerts.pluginAlerts.append(alert("Smoke"))
        await house.notifications.look(house.alerts, profile: UUID(), now: 1200)
        XCTAssertEqual(house.system.titles, [], "a Profile that hasn't switched it on")
    }

    func testAKindSwitchedOnLaterTellsNothingThatIsThere() async {
        let house = house()
        _ = await house.notifications.set(true, for: nil, demo: false)
        var choices = house.notifications.choices(nil)
        choices.battery = false
        house.notifications.set(choices, for: nil, demo: false)
        for now in [1000.0, 1030] { await house.notifications.look(house.alerts, profile: nil, now: now) }
        func motion(_ id: Int) -> JSONValue {
            .object(["id": .number(Double(id)), "name": .string("Motion \(id)"), "class": .string("indigo.SensorDevice"),
                     "enabled": .bool(true), "batteryLevel": .number(5)])
        }
        house.indigo.loadForTests(devices: [motion(1)], tags: [])
        choices.battery = true
        house.notifications.set(choices, for: nil, demo: false)
        await house.notifications.look(house.alerts, profile: nil, now: 1100)
        XCTAssertEqual(house.system.titles, [])
        house.indigo.loadForTests(devices: [motion(1), motion(2)], tags: [])
        await house.notifications.look(house.alerts, profile: nil, now: 1200)
        XCTAssertEqual(house.system.titles, ["Motion 2: battery 5%"])
    }

    func testSwitchingOffWithdrawsWhatWasShown() async {
        let house = house()
        _ = await house.notifications.set(true, for: nil, demo: false)
        house.notifications.stop()
        XCTAssertEqual(house.system.withdrawn, 1)
        XCTAssertTrue(house.notifications.isOn(nil), "kept for when the feature is switched on again")
        _ = await house.notifications.set(false, for: nil, demo: false)
        XCTAssertEqual(house.system.withdrawn, 2)
        _ = await house.notifications.set(true, for: nil, demo: false)
        house.notifications.reset()
        XCTAssertFalse(house.notifications.isOn(nil))
        XCTAssertNil(defaults.object(forKey: HomeNotifications.key))
    }

    func testATapOpensAlertsInOneWindow() {
        let house = house()
        XCTAssertFalse(house.notifications.takeTap())
        house.notifications.tapped()
        XCTAssertTrue(house.notifications.takeTap())
        XCTAssertFalse(house.notifications.takeTap())
    }

    func testNoNotificationCenterInATestTool() {
        XCTAssertNil(SystemNotifications.make())
    }

    // MARK: Through Prowl

    private func status(_ person: UUID, test: String? = nil, on: Bool = true, problem: String? = nil) throws -> ProwlStatus {
        let test = test.map { #"{"state":"\#($0)","words":"W"}"# } ?? "null"
        return try JSONDecoder().decode(ProwlStatus.self, from: Data(#"""
        {"profile":"\#(person.uuidString)","keySet":true,"on":\#(on),"choices":{"indigo":"critical","open":true,"battery":false,"error":false,"quiet":true},
         "problem":\#(problem.map { "\"\($0)\"" } ?? "null"),"lastSent":1800000000,"test":\#(test),"application":"House Touch"}
        """#.utf8))
    }

    func testWhyProwlCantBeSetUp() {
        let indigo = IndigoStore(settings: settings), plugin = CompanionPlugin(indigo: indigo)
        func why(_ version: String?) -> String? {
            indigo.setForTests(.connected(.local), variables: version.map {
                [.object(["id": .number(1), "name": .string(CompanionPlugin.changesVariable),
                          "value": .string(#"{"plugin":"\#($0)","versions":{}}"#)])]
            } ?? [])
            return ProwlStore.unavailable(indigo: indigo, plugin: plugin)
        }
        XCTAssertTrue(why(nil)?.contains("isn\u{2019}t installed") == true)
        XCTAssertTrue(why("0.22.1")?.contains("The Indigo Mac has 0.22.1") == true)
        XCTAssertNil(why("0.23.0"))
        XCTAssertNil(why("0.24"))
        indigo.setForTests(.connecting)
        XCTAssertEqual(ProwlStore.unavailable(indigo: indigo, plugin: plugin), "Not connected to Indigo.")
        indigo.loadForTests(devices: [], tags: [], demo: true)
        XCTAssertTrue(ProwlStore.unavailable(indigo: indigo, plugin: plugin)?.contains("demo house") == true)
    }

    func testWhereTheKeyGoes() {
        XCTAssertEqual(ProwlStore.whereTheKeyGoes(host: "house.indigodomo.net", route: .reflector),
                       "Sent through house.indigodomo.net to the Indigo Mac and kept only there. Nobody can read it back.")
        XCTAssertEqual(ProwlStore.whereTheKeyGoes(host: "mac.local", route: .local),
                       "Sent to the Indigo Mac, mac.local, and kept only there. Nobody can read it back.")
        XCTAssertEqual(ProwlStore.whereTheKeyGoes(host: "mac.local (unencrypted)", route: .local),
                       "Sent to the Indigo Mac, mac.local (unencrypted), and kept only there. Nobody can read it back.")
    }

    func testTheDayAndAnAdminsChange() throws {
        func read(_ more: String) throws -> ProwlStatus {
            try JSONDecoder().decode(ProwlStatus.self, from: Data(#"{"profile":"\#(UUID())","keySet":true,"on":true,"choices":{}\#(more)}"#.utf8))
        }
        XCTAssertNil(try read("").keyNoteWords)
        let full = try read(#","paid":true,"today":{"sent":100,"limit":100},"notice":"N","keyNote":{"what":"replaced","at":1800000000}"#)
        XCTAssertEqual(full.paid, true)
        XCTAssertEqual(full.today?.usedUp, true)
        XCTAssertTrue(try XCTUnwrap(full.keyNoteWords).hasPrefix("An admin replaced this key on "))
        XCTAssertTrue(try XCTUnwrap(full.keyNoteWords).contains("2027"))
        XCTAssertTrue(try XCTUnwrap(try read(#","keyNote":{"what":"removed","at":1800000000}"#).keyNoteWords).hasPrefix("An admin removed the key on "))
    }

    /// What VoiceOver is told: a test's result, and something that has gone wrong.
    func testWhatIsAnnounced() throws {
        let sam = UUID()
        let plain = try status(sam), sending = try status(sam, test: "sending"), sent = try status(sam, test: "sent")
        let wrong = try status(sam, problem: "Prowl doesn't know this key")
        XCTAssertNil(sending.news(since: plain))
        XCTAssertEqual(sent.news(since: sending), "W")
        XCTAssertNil(sent.news(since: sent))
        XCTAssertEqual(wrong.news(since: plain), "Prowl doesn't know this key")
        XCTAssertNil(wrong.news(since: wrong))
        XCTAssertNil(sent.news(since: nil), "opening the page says nothing by itself")
        XCTAssertNil(try status(UUID(), test: "sent").news(since: sending), "another person was chosen")
    }

    /// The plugin refuses these by person, so they have to say who asks.
    func testChangesSayWhoAsks() {
        XCTAssertTrue(CompanionPlugin.checkedActions.isSuperset(of: ["notify_save", "notify_test"]))
    }

    func testSavingAndWhatThePluginAnswers() async throws {
        let sam = UUID(), plugin = CompanionPlugin(indigo: IndigoStore(settings: settings))
        var saved: [ProwlStore.Change] = [], failure: Error?, reads = 0
        let answer = try status(sam), sending = try status(sam, test: "sending"), sent = try status(sam, test: "sent")
        let store = ProwlStore(ProwlStore.Plugin(read: { _ in reads += 1; return reads < 4 ? sending : sent }, save: { _, change in
            if let failure { throw failure }
            saved.append(change)
            return answer
        }, test: { _ in sending }))
        await store.show(nil, plugin: plugin)
        XCTAssertNil(store.status)
        await store.show(sam, plugin: plugin)
        var outcome = await store.save(.key("k"))
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(saved, [.key("k")])
        XCTAssertEqual(store.status?.choices.indigo, .critical)
        failure = CompanionPlugin.PluginError.refused(status: 401, message: "Type the PIN")
        outcome = await store.save(.on(true))
        XCTAssertEqual(outcome, .needsPIN)
        XCTAssertNil(store.problem)
        failure = CompanionPlugin.PluginError.refused(status: 400, message: "That isn\u{2019}t a Prowl key")
        outcome = await store.save(.key("x"))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(store.problem, "That isn\u{2019}t a Prowl key")
        outcome = await store.sendTest()
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(store.status?.test?.state, "sent")
        XCTAssertNil(store.problem)
    }

    /// An answer that comes after another person was chosen isn't shown as theirs.
    func testAnotherPersonMeanwhile() async throws {
        let sam = UUID(), robin = UUID(), plugin = CompanionPlugin(indigo: IndigoStore(settings: settings))
        let answers = [sam: try status(sam), robin: try status(robin, on: false)]
        var store: ProwlStore!
        store = ProwlStore(ProwlStore.Plugin(read: { answers[$0]! }, save: { person, _ in
            await store.show(robin, plugin: plugin)
            return answers[person]!
        }, test: { answers[$0]! }))
        await store.show(sam, plugin: plugin)
        let outcome = await store.save(.on(true))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(store.status?.profile, robin)
    }
}
