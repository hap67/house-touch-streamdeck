import XCTest
@testable import IndigoHomeCore

/// Turning a tag on or off from the app: what it reaches and leaves out, how it is sent, and the widget's place
/// in a dashboard file.
@MainActor
final class TagReachTests: XCTestCase {
    private struct Shared: Decodable {
        struct Case: Decodable {
            let name: String
            let kind: String
            let why: String?
            let alias, subType, model, pluginId, confirmed: String?
            let lockProperty: JSONValue?
            let powersAV: Bool?
            let plan: [String]?
        }
        /// Several devices and the items of a shared plan.
        struct House: Decodable {
            let about: String
            let devices: [JSONValue]
            let kinds: [String: String]
            let items: [JSONValue]
            let reached: [Int]
            let why: [String: String]
        }
        let houses: [House]
        let words: [String: [String]]
        let reasons: [String: String]
        let cases: [Case]
    }

    /// The cases the plugin's own tests run through `tag_reach.py`.
    private func shared() throws -> Shared {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Server/tests/tag_reach_cases.json").standardizedFileURL
        return try JSONDecoder().decode(Shared.self, from: Data(contentsOf: url))
    }

    private var settings: ServerSettings!
    private var practice = false

    override func setUp() async throws {
        LayoutStore.cacheFolderForTests = FileManager.default.temporaryDirectory.appending(path: "tags-\(UUID())")
        settings = ServerSettings()
        practice = settings.practiceMode
        settings.practiceMode = false
        DeviceKinds.set([:])
        DeviceAliases.set([:])
    }

    override func tearDown() async throws {
        settings.practiceMode = practice
        DeviceKinds.set([:])
        DeviceAliases.set([:])
        LayoutStore.cacheFolderForTests = nil
    }

    private static let classes = ["dimmer": "DimmerDevice", "relay": "RelayDevice", "speed": "SpeedControlDevice",
                                  "sensor": "SensorDevice", "thermostat": "ThermostatDevice"]

    private func raw(_ id: Int, _ name: String, _ kind: String = "relay", tags: [String] = ["light"], on: Bool = false,
                     more: [String: JSONValue] = [:]) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .number(Double(id)), "name": .string(name), "class": .string("indigo.\(Self.classes[kind] ?? kind)"),
            "onState": .bool(on), "enabled": .bool(true), "tags": .array(tags.map { .string($0) })]
        for (key, value) in more { fields[key] = value }
        return .object(fields)
    }

    /// A house with everything under one tag: two lights, a fan, an outlet, a lock, a garage door, a shade, a sensor.
    private var everything: [JSONValue] {
        [raw(1, "Kitchen Cans", "dimmer", on: true), raw(2, "Great Room Fan", "speed"), raw(3, "Hall Outlet"),
         raw(4, "Front Door Lock", more: ["pluginProps": .object(["IsLockSubType": .bool(true)])]),
         raw(5, "Two-Car Garage Door"), raw(6, "Dining Room Shade", "dimmer", more: ["model": .string("Motor, Class C")]),
         raw(7, "Hall Light Sensor", "sensor"), raw(8, "Guest Lamp", tags: ["light", "guest"])]
    }

    private func house(_ devices: [JSONValue], demo: Bool = false) -> IndigoStore {
        let indigo = IndigoStore(settings: settings)
        indigo.loadForTests(devices: devices, tags: ["light", "guest", "outdoor"], demo: demo)
        return indigo
    }

    private let light = TagSelection(tags: ["light"])

    private func why(_ reach: TagReach) -> [Int: String] {
        Dictionary(uniqueKeysWithValues: reach.leftOut.map { ($0.id, $0.why) })
    }

    // MARK: The rule

    func testTheWordListsAndReasonsAreThePlugins() throws {
        let mine: [String: Set<String>] = [
            "LIGHT_KINDS": TagReachRules.lightKinds, "PLAN_SAYS_NOTHING": TagReachRules.planSaysNothing,
            "LIGHT_WORDS": TagReachRules.lightWords, "SOFT_LIGHT_WORDS": TagReachRules.softLightWords, "FAN_WORDS": TagReachRules.fanWords,
            "PLUG_WORDS": TagReachRules.plugWords, "COVER_WORDS": TagReachRules.coverWords,
            "LOCK_WORDS": TagReachRules.lockWords, "DOOR_WORDS": TagReachRules.doorWords,
            "GATE_WORDS": TagReachRules.gateWords, "GARAGE_WORDS": TagReachRules.garageWords,
            "VALVE_WORDS": TagReachRules.valveWords, "APPLIANCE_WORDS": TagReachRules.applianceWords,
            "MOTOR_WORDS": TagReachRules.motorWords, "COVERING_WORDS": TagReachRules.coveringWords,
            "RUN_TOGETHER_EXCEPT": TagReachRules.runTogetherExcept, "LOCK_SUBTYPES": TagReachRules.lockSubtypes,
            "GARAGE_SUBTYPES": TagReachRules.garageSubtypes, "COVER_SUBTYPES": TagReachRules.coverSubtypes,
            "OTHER_SUBTYPES": TagReachRules.otherSubtypes, "POSITIVE_SUBTYPES": TagReachRules.positiveSubtypes,
            "PLUG_SUBTYPES": TagReachRules.plugSubtypes, "AV_PLUGINS": TagReachRules.avPlugins]
        let shared = try shared()
        XCTAssertEqual(Set(shared.words.keys), Set(mine.keys))
        for (name, words) in shared.words { XCTAssertEqual(Set(words), mine[name], name) }
        XCTAssertEqual(shared.reasons, Dictionary(uniqueKeysWithValues: TagReach.Reason.allCases.map { ($0.rawValue, $0.words) }))
        // Every kind the app can confirm is one or the other, so a new one has to be thought about here.
        for kind in DeviceStyle.allCases where kind != .auto {
            let reached: Set<DeviceStyle> = [.light, .lamp, .can, .dome, .porch, .led4, .led8, .string, .tree, .outlet, .fan, .generic]
            XCTAssertEqual(TagReachRules.reachedKinds.contains(kind.rawValue), reached.contains(kind), kind.rawValue)
            if kind.needsConfirmation || kind.semantics != .power { XCTAssertFalse(reached.contains(kind), kind.rawValue) }
        }
    }

    func testTheSharedCases() throws {
        let cases = try shared().cases
        XCTAssertGreaterThan(cases.count, 50)
        for one in cases {
            var more: [String: JSONValue] = [:]
            if let subType = one.subType { more["subType"] = .string(subType) }
            if let model = one.model { more["model"] = .string(model) }
            if let plugin = one.pluginId { more["pluginId"] = .string(plugin) }
            if let lock = one.lockProperty { more["pluginProps"] = .object(["IsLockSubType": lock]) }
            DeviceAliases.set(one.alias.map { [9: $0] } ?? [:])
            let device = IndigoDevice(raw: raw(9, one.name, one.kind, more: more))
            let found = TagReachRules.problem(device, confirmed: one.confirmed.flatMap(DeviceStyle.init(rawValue:)),
                                              plan: one.plan ?? [],
                                              powersAV: one.powersAV ?? false)
            XCTAssertEqual(found?.rawValue, one.why, "\(one)")
        }
    }

    func testTheSharedHouses() throws {
        let houses = try shared().houses
        XCTAssertFalse(houses.isEmpty)
        for one in houses {
            let indigo = house(one.devices.map { device in
                let object = device.object ?? [:]
                let keep = object.filter { ["model", "subType"].contains($0.key) }
                return raw(object["id"]?.int ?? 0, object["name"]?.string ?? "", object["kind"]?.string ?? "",
                           tags: object["tags"]?.array?.compactMap(\.string) ?? ["light"], more: keep)
            })
            DeviceKinds.set(Dictionary(uniqueKeysWithValues: one.kinds.map { (Int($0.key)!, DeviceStyle(rawValue: $0.value)!) }))
            let plan = JSONValue.object(["areas": .array([.object(["name": .string("Main"), "placements": .array(one.items)])])])
            let layout = try JSONDecoder().decode(FloorplanLayout.self, from: JSONEncoder().encode(plan))
            XCTAssertEqual(layout.areas.first?.placements.count, one.items.count)
            let reach = TagReach.find(light, indigo: indigo, layout: layout)
            XCTAssertEqual(reach.reached.map(\.id).sorted(), one.reached, one.about)
            XCTAssertEqual(why(reach), Dictionary(uniqueKeysWithValues: one.why.map { (Int($0.key)!, $0.value) }), one.about)
        }
    }

    /// An icon from a newer app: kept in the plan, and it keeps the device out, as in the plugin.
    func testAnIconThisBuildDoesntKnow() throws {
        let item = Data(#"{"id": "5A7E1A6E-0000-4000-8000-000000000099", "kind": "device", "objectId": 1, "x": 0.5, "y": 0.5, "style": "drawbridge"}"#.utf8)
        var placement = try JSONDecoder().decode(Placement.self, from: item)
        XCTAssertEqual(placement.style, .auto)
        let again = try JSONDecoder().decode(Placement.self, from: JSONEncoder().encode(placement))
        XCTAssertEqual(again, placement)
        XCTAssertEqual(again.storedStyle, "drawbridge")
        var area = Area(name: "Main")
        area.placements = [placement]
        let indigo = house([raw(1, "Porch Light")])
        XCTAssertEqual(why(TagReach.find(light, indigo: indigo, layout: FloorplanLayout(areas: [area]))), [1: "otherKind"])
        placement.style = .lamp
        XCTAssertEqual(placement.storedStyle, "lamp")
        area.placements = [placement]
        XCTAssertEqual(TagReach.find(light, indigo: indigo, layout: FloorplanLayout(areas: [area])).reached.map(\.id), [1])
    }

    /// A smart dashboard shows devices with the app's own tag of the same name; On and Off don't reach them.
    func testADeviceWithOnlyTheAppsTagIsListed() {
        let indigo = house([raw(1, "Porch Light"), raw(2, "Den Lamp", tags: []), raw(3, "Kitchen Shade")])
        let reach = TagReach.find(light, indigo: indigo, layout: FloorplanLayout())
            .listing(indigo.devices.values.sorted { $0.id < $1.id }, for: light)
        XCTAssertEqual(reach.reached.map(\.id), [1])
        XCTAssertEqual(why(reach), [2: "appTag", 3: "cover"])
    }

    /// Whatever the app would ask about, or treat as a shade, a tag's On or Off never reaches: checked on every
    /// device of the demo house against the app's own control rules.
    func testNothingTheAppAsksAboutIsReached() {
        let indigo = IndigoStore(settings: settings)
        DemoHouse.load(into: indigo)
        for device in indigo.devices.values where TagReachRules.switchable(device) {
            let style = DeviceStyle.auto.resolved(for: device)
            guard style.needsConfirmation || style.semantics != .power else { continue }
            XCTAssertNotNil(TagReachRules.problem(device, confirmed: nil), device.name)
        }
    }

    func testShadesLocksAndLightsUnderOneTag() {
        let indigo = house(everything)
        let reach = TagReach.find(light, indigo: indigo, layout: FloorplanLayout())
        XCTAssertEqual(reach.reached.map(\.name), ["Great Room Fan", "Guest Lamp", "Hall Outlet", "Kitchen Cans"])
        XCTAssertEqual(why(reach), [4: "lock", 5: "garage", 6: "cover", 7: "sensor"])
        XCTAssertEqual(reach.on(in: indigo), 1)
    }

    func testAnyAllAndExcept() {
        let indigo = house(everything + [raw(9, "Old Lamp", more: ["enabled": .bool(false)])])
        func ids(_ selection: TagSelection) -> [Int] {
            TagReach.find(selection, indigo: indigo, layout: FloorplanLayout()).reached.map(\.id).sorted()
        }
        XCTAssertEqual(ids(TagSelection(tags: ["guest", "outdoor"])), [8])
        XCTAssertEqual(ids(TagSelection(tags: ["light", "guest"], matchAll: true)), [8])
        XCTAssertEqual(ids(TagSelection(tags: ["light"], except: ["guest"])), [1, 2, 3])
        XCTAssertEqual(ids(TagSelection(tags: [])), [])
        XCTAssertEqual(why(TagReach.find(light, indigo: indigo, layout: FloorplanLayout()))[9], "disabled")
    }

    func testPlansAndConfirmedKinds() {
        let indigo = house([raw(1, "Hall Light", "dimmer"), raw(2, "Hall Switch", tags: []), raw(3, "Den Lamp"),
                            raw(4, "Craft Room Left", "dimmer"), raw(5, "Relay 7")])
        DeviceKinds.set([5: .outlet])
        var area = Area(name: "Main")
        area.placements = [Placement(kind: .device, objectId: 1, x: 0, y: 0, controlledBy: 2),
                           Placement(kind: .device, objectId: 3, x: 0, y: 0)]
        var upstairs = Area(name: "Upstairs")
        upstairs.placements = [Placement(kind: .device, objectId: 3, x: 0, y: 0, style: .shade)]
        var layout = FloorplanLayout()
        layout.areas = [area, upstairs]
        let reach = TagReach.find(light, indigo: indigo, layout: layout)
        XCTAssertEqual(reach.reached, [.init(id: 2, name: "Hall Light"), .init(id: 5, name: "Relay 7")])
        XCTAssertEqual(why(reach), [3: "cover", 4: "unknown"])
        XCTAssertEqual(reach.leftOut.filter(\.needsConfirming).map(\.id), [4])
        // An excluded wall switch, and one that works a shade.
        let guest = house([raw(1, "Hall Light"), raw(2, "Hall Switch", tags: ["guest"])])
        XCTAssertEqual(why(TagReach.find(TagSelection(tags: ["light"], except: ["guest"]), indigo: guest, layout: layout)), [1: "excluded"])
        let shades = house([raw(1, "Hall Light"), raw(2, "Hall Switch {Shades}", tags: [])])
        XCTAssertEqual(why(TagReach.find(light, indigo: shades, layout: layout)), [1: "wallSwitch"])
    }

    func testWords() {
        XCTAssertEqual(TagReach.stateWords(on: 3, of: 12), "3 of 12 on")
        XCTAssertEqual(TagReach.stateWords(on: 12, of: 12), "All on")
        XCTAssertEqual(TagReach.stateWords(on: 0, of: 12), "All off")
        XCTAssertEqual(TagReach.stateWords(on: 1, of: 1), "On")
        XCTAssertEqual(TagReach.stateWords(on: 0, of: 0), "Nothing to switch")
        XCTAssertEqual(TagSelection(tags: ["a", "b"], matchAll: true).words, "a and b")
    }

    /// A tag that isn't in Indigo any more stops it, an except tag too: without it On would reach what it spared.
    func testMissingTagsStopIt() {
        let indigo = house(everything)
        XCTAssertNil(TagReach.problem(light, indigo: indigo))
        XCTAssertEqual(TagReach.problem(TagSelection(tags: []), indigo: indigo), "No tag chosen")
        XCTAssertNotNil(TagReach.problem(TagSelection(tags: ["gone"]), indigo: indigo))
        XCTAssertNotNil(TagReach.problem(TagSelection(tags: ["light"], except: ["gone"]), indigo: indigo))
        XCTAssertNotNil(TagReach.problem(light, indigo: IndigoStore(settings: settings)))
    }

    // MARK: Sending

    @MainActor private struct Sends {
        let indigo: IndigoStore
        let layout: LayoutStore
        let plugin: CompanionPlugin
        let sender = TagSender()
    }

    private func sends(plugin version: String?, devices: [JSONValue]? = nil) -> Sends {
        let indigo = house(devices ?? everything)
        var variables: [JSONValue] = []
        if let version {
            variables.append(.object(["id": .number(900), "name": .string("indigo_home_changes"),
                                      "value": .string("{\"plugin\": \"\(version)\", \"versions\": {}}")]))
        }
        indigo.setForTests(.connected(.local), variables: variables)
        return Sends(indigo: indigo, layout: LayoutStore(), plugin: CompanionPlugin(indigo: indigo))
    }

    private func reply(_ json: String) throws -> CompanionPlugin.TagReply {
        try JSONDecoder().decode(CompanionPlugin.TagReply.self, from: Data(json.utf8))
    }

    func testOneRequestToThePluginWhenItKnowsTags() async throws {
        let house = sends(plugin: "0.21.0")
        var direct: [Int] = [], asked: [(TagCommand, TagSelection)] = []
        house.indigo.commandForTests = { _, id in direct.append(id); return true }
        house.sender.askPlugin = { asked.append(($0, $1)); return try self.reply(#"{"sent": 4, "repeat": false, "failed": []}"#) }
        let outcome = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(outcome, .sent(4))
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.1, light)
        XCTAssertEqual(direct, [])
        XCTAssertEqual(house.sender.busy(light, indigo: house.indigo), .on)
        let body = CompanionPlugin.tagBody(.brightness(140), TagSelection(tags: ["a"], matchAll: true, except: ["b"]), dry: true)
        XCTAssertEqual(body as NSDictionary, ["tags": ["a"], "match": "all", "except": ["b"], "command": "brightness",
                                              "level": 100, "dry": true] as NSDictionary)
        XCTAssertTrue(CompanionPlugin.checkedActions.contains("tag_devices"), "carries who is asking")
    }

    func testStraightToIndigoWithoutAPluginThatKnowsTags() async {
        for version in [nil, "0.20.4"] as [String?] {
            let house = sends(plugin: version)
            var sent: [String] = []
            house.indigo.commandForTests = { sent.append("\($0) \($1)"); return true }
            house.sender.askPlugin = { _, _ in XCTFail("asked"); throw CompanionPlugin.PluginError.notConnected }
            let outcome = await house.sender.send(.off, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
            XCTAssertEqual(outcome, .sent(4))
            XCTAssertEqual(sent, [2, 8, 3, 1].map { "indigo.device.turnOff \($0)" })
        }
        XCTAssertFalse(CompanionPlugin.version("0.20.10", atLeast: [0, 21, 0]))
        XCTAssertTrue(CompanionPlugin.version("0.21", atLeast: [0, 21, 0]))
        XCTAssertTrue(CompanionPlugin.version("1.0.0", atLeast: [0, 21, 0]))
    }

    /// No connection was made: the request reached nothing, so it goes directly. Refused, no answer, or a "turned
    /// off" that anything in between can answer: the plugin may have acted or said no, so nothing more is sent, the
    /// widget says so, and the button works again.
    func testAFailedRequestIsSentDirectlyOnlyWhenItNeverArrived() async {
        for (error, direct, words) in [
            (URLError(.cannotConnectToHost), 4, nil),
            (CompanionPlugin.PluginError.unavailable("off"), 0, "Not sent"),
            (CompanionPlugin.PluginError.refused(status: 403, message: "no"), 0, "Not sent"),
            (URLError(.timedOut), 0, "No answer"),
        ] as [(Error, Int, String?)] {
            let house = sends(plugin: "0.21.0")
            var sent = 0
            house.indigo.commandForTests = { _, _ in sent += 1; return true }
            house.sender.askPlugin = { _, _ in throw error }
            let outcome = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
            XCTAssertEqual(sent, direct, "\(error)")
            XCTAssertEqual(outcome, words.map { .failed($0) } ?? .sent(4))
            XCTAssertEqual(house.sender.problem(light, indigo: house.indigo), words)
            XCTAssertEqual(house.sender.busy(light, indigo: house.indigo), words == nil ? .on : nil)
            XCTAssertEqual(house.indigo.commandProblem != nil, words != nil)
        }
    }

    func testImpatientTapsAreIgnoredAndTheOtherButtonIsNot() async {
        let house = sends(plugin: nil)
        var sent: [String] = [], now = Date()
        house.indigo.commandForTests = { message, _ in sent.append(message); return true }
        house.sender.now = { now }
        func tap(_ command: TagCommand) async -> TagSender.Outcome {
            await house.sender.send(command, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        }
        var outcomes = [await tap(.on), await tap(.on), await tap(.on)]
        XCTAssertEqual(outcomes, [.sent(4), .ignored, .ignored])
        outcomes = [await tap(.off), await tap(.off), await tap(.on)]
        XCTAssertEqual(outcomes, [.sent(4), .ignored, .sent(4)])
        now += TagSender.busySeconds
        let later = await tap(.on)
        XCTAssertEqual(later, .sent(4))
        XCTAssertEqual(sent.count, 16)
    }

    /// Tapped again after a 503, that command goes straight to Indigo: by the person's choice, not by itself. The
    /// other button and other tags ask the plugin, which may be sending the first one after all.
    func testOnlyTheSameTapGoesDirectlyAfterAnUnavailablePlugin() async {
        let house = sends(plugin: "0.21.0")
        var sent: [String] = [], asked: [TagCommand] = []
        house.indigo.commandForTests = { message, _ in sent.append(message); return true }
        house.sender.askPlugin = { command, _ in asked.append(command); throw CompanionPlugin.PluginError.unavailable("off") }
        func tap(_ command: TagCommand, _ tags: [String] = ["light"]) async -> TagSender.Outcome {
            await house.sender.send(command, to: TagSelection(tags: tags), indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        }
        var outcomes = [await tap(.on), await tap(.off), await tap(.on, ["guest"])]
        XCTAssertEqual(outcomes, Array(repeating: .failed("Not sent"), count: 3))
        XCTAssertEqual(asked, [.on, .off, .on])
        XCTAssertEqual(sent, [])
        outcomes = [await tap(.off)]
        XCTAssertEqual(outcomes, [.sent(4)])
        XCTAssertEqual(asked.count, 3)
        XCTAssertEqual(sent, Array(repeating: "indigo.device.turnOff", count: 4))
    }

    /// Off tapped while a direct On is still going out, device by device: not one more On goes.
    func testADirectOffOvertakesADirectOn() async {
        let house = sends(plugin: nil)
        var sent: [String] = [], off: Task<TagSender.Outcome, Never>?
        house.indigo.commandForTests = { message, id in
            sent.append("\(message.hasSuffix("turnOn") ? "on" : "off") \(id)")
            return true
        }
        // Between the On's first command and its second the Off runs to its end.
        house.indigo.afterCommandForTests = {
            guard off == nil else { return }
            let tap = Task { await house.sender.send(.off, to: self.light, indigo: house.indigo, layout: house.layout, plugin: house.plugin) }
            off = tap
            _ = await tap.value
        }
        let on = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        let last = await off?.value
        XCTAssertEqual(last, .sent(4))
        XCTAssertEqual(on, .sent(1))
        XCTAssertEqual(sent, ["on 2", "off 2", "off 8", "off 3", "off 1"])
    }

    /// Off tapped while the On's request is failing to connect: the On isn't sent directly after it.
    func testAFailedOnIsntSentAfterAnOff() async {
        let house = sends(plugin: "0.21.0")
        var sent: [String] = [], waiting = false
        house.indigo.commandForTests = { message, _ in sent.append(message); return true }
        let (gate, open) = AsyncStream<Void>.makeStream()
        house.sender.askPlugin = { command, _ in
            guard command == .on else { return try self.reply(#"{"sent": 4, "failed": []}"#) }
            waiting = true
            for await _ in gate { break }
            throw URLError(.cannotConnectToHost)
        }
        let on = Task { await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin) }
        while !waiting { await Task.yield() }
        let off = await house.sender.send(.off, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(off, .sent(4))
        open.yield()
        let late = await on.value
        XCTAssertEqual(late, .ignored)
        XCTAssertEqual(sent, [])
    }

    /// A request still out after a minute is still that tap; the ten seconds start when it ends.
    func testALongRunCountsUntilTenSecondsAfterItsEnd() async {
        let house = sends(plugin: "0.21.0")
        var now = Date(), asked = 0
        house.sender.now = { now }
        let (gate, open) = AsyncStream<Void>.makeStream()
        house.sender.askPlugin = { _, _ in
            asked += 1
            if asked == 1 { for await _ in gate { break } }
            return try self.reply(#"{"sent": 4, "failed": []}"#)
        }
        func tap() async -> TagSender.Outcome {
            await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        }
        let first = Task { await tap() }
        while asked == 0 { await Task.yield() }
        now += 45
        var outcome = await tap()
        XCTAssertEqual(outcome, .ignored)
        XCTAssertEqual(house.sender.busy(light, indigo: house.indigo), .on)
        open.yield()
        outcome = await first.value
        XCTAssertEqual(outcome, .sent(4))
        now += 9
        outcome = await tap()
        XCTAssertEqual(outcome, .ignored)
        now += 1
        outcome = await tap()
        XCTAssertEqual(outcome, .sent(4))
        XCTAssertEqual(asked, 2)
    }

    /// The connection drops after two commands: it stops there, says so, and can be tried again at once.
    func testADirectSendStopsAtTheFirstCommandLost() async {
        let house = sends(plugin: nil)
        var sent: [Int] = [], works = false
        house.indigo.commandForTests = { _, id in
            guard works || sent.count < 2 else { return false }
            sent.append(id)
            return true
        }
        var outcome = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(outcome, .failed("2 of 4 sent"))
        XCTAssertEqual(sent, [2, 8])
        XCTAssertTrue(house.indigo.commandProblem?.contains("2 of 4") ?? false)
        XCTAssertNil(house.sender.busy(light, indigo: house.indigo))
        works = true
        outcome = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(outcome, .sent(4))
    }

    /// Nothing goes directly on last time's plan or names: they may say that a "light" is a shade.
    func testADirectSendWaitsForThePlanAndTheNames() async throws {
        let house = sends(plugin: "0.20.4")
        var sent: [Int] = [], names: String?
        house.indigo.commandForTests = { _, id in sent.append(id); return true }
        house.sender.namesNotCurrent = { _ in names }
        func tap() async -> TagSender.Outcome {
            await house.sender.send(.off, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        }
        var area = Area(name: "Main")
        area.placements = [Placement(kind: .device, objectId: 1, x: 0.5, y: 0.5, style: .shade)]
        let plan = String(decoding: try JSONEncoder().encode(FloorplanLayout(areas: [area])), as: UTF8.self)
        house.indigo.setForTests(.connected(.local), variables: [
            .object(["id": .number(901), "name": .string(LayoutStore.variableName), "value": .string(plan)])])
        var outcome = await tap()
        XCTAssertEqual(outcome, .failed("Not sent"))
        house.layout.applyRemote(plan, indigo: house.indigo)
        names = "The plugin is off."
        outcome = await tap()
        XCTAssertEqual(outcome, .failed("Not sent"))
        XCTAssertEqual(sent, [])
        XCTAssertTrue(house.indigo.commandProblem?.hasSuffix("The plugin is off.") ?? false)
        names = nil
        outcome = await tap()
        XCTAssertEqual(outcome, .sent(3))
        XCTAssertFalse(sent.contains(1), "the plan says it is a shade")
        // A new connection: what is here is last time's until Indigo's variables have come.
        house.indigo.setForTests(.offline("test"))
        house.indigo.setForTests(.connected(.local))
        XCTAssertFalse(house.layout.hasReadPlan(house.indigo))
    }

    func testTheNamesAreCurrentOnlyAtThePluginsVersion() async throws {
        let names = HouseNames.shared
        func plugin(_ changes: String?) -> CompanionPlugin {
            let indigo = IndigoStore(settings: settings)
            indigo.setForTests(.connected(.local), variables: changes.map {
                [.object(["id": .number(900), "name": .string("indigo_home_changes"), "value": .string($0)])] } ?? [])
            return CompanionPlugin(indigo: indigo)
        }
        let plain = plugin(nil)
        names.start(plugin: plain, indigo: plain.indigo)
        XCTAssertNil(names.notCurrent(plain))
        XCTAssertNil(names.notCurrent(plugin(#"{"plugin": "0.20.4", "versions": {}}"#)))
        let behind = plugin(#"{"plugin": "0.20.4", "versions": {"doc.names.all": 987654}}"#)
        names.start(plugin: behind, indigo: behind.indigo)
        XCTAssertTrue(names.notCurrent(behind)?.contains("in a moment") ?? false)
        // Nobody answers (no address here, as with the plugin switched off): waiting won't help, so it says so.
        names.reconcile()
        for _ in 0..<200 where names.problem == nil { try await Task.sleep(for: .milliseconds(10)) }
        let words = try XCTUnwrap(names.notCurrent(behind))
        XCTAssertFalse(words.contains("in a moment"), words)
        XCTAssertTrue(words.contains("switched on"), words)
        names.start(plugin: plain, indigo: plain.indigo)
        XCTAssertNotNil(names.notCurrent(plugin("damaged")))
    }

    func testFailuresByNameAndARepeatElsewhere() async throws {
        let house = sends(plugin: "0.21.0")
        house.sender.askPlugin = { _, _ in try self.reply(#"{"sent": 3, "repeat": false, "failed": ["Hall Outlet"]}"#) }
        var outcome = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(outcome, .failed("1 not switched"))
        XCTAssertTrue(house.indigo.commandProblem?.contains("Hall Outlet") ?? false)
        house.sender.askPlugin = { _, _ in try self.reply(#"{"sent": 0, "repeat": true}"#) }
        outcome = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(outcome, .ignored)
        XCTAssertNil(house.sender.problem(light, indigo: house.indigo))
    }

    func testNothingIsSentWithoutAConnectionOrATag() async {
        let house = sends(plugin: nil)
        var sent = 0
        house.indigo.commandForTests = { _, _ in sent += 1; return true }
        for selection in [TagSelection(tags: []), TagSelection(tags: ["gone"]), TagSelection(tags: ["outdoor"])] {
            let outcome = await house.sender.send(.on, to: selection, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
            XCTAssertEqual(outcome, .ignored)
        }
        house.indigo.setForTests(.offline("test"))
        let outcome = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(outcome, .failed("Not sent"))
        XCTAssertEqual(sent, 0)
    }

    /// Practice mode, with a real house connected and a plugin that could: nothing leaves, and the result shows.
    func testPracticeModeSendsNothingAndShowsTheResult() async {
        let house = sends(plugin: "0.21.0")
        settings.practiceMode = true
        house.indigo.commandForTests = { _, _ in XCTFail("sent"); return true }
        house.sender.askPlugin = { _, _ in XCTFail("asked"); throw CompanionPlugin.PluginError.notConnected }
        let reach = TagReach.find(light, indigo: house.indigo, layout: FloorplanLayout())
        _ = await house.sender.send(.on, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(reach.on(in: house.indigo), 4)
        XCTAssertEqual(house.indigo.devices[6]?.onState, false, "the shade stays")
        _ = await house.sender.send(.brightness(30), to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(house.indigo.devices[1]?.brightness, 30)
        _ = await house.sender.send(.off, to: light, indigo: house.indigo, layout: house.layout, plugin: house.plugin)
        XCTAssertEqual(reach.on(in: house.indigo), 0)
    }

    func testTheDemoHouse() async {
        let indigo = IndigoStore(settings: settings)
        DemoHouse.load(into: indigo)
        let layout = LayoutStore(demo: true)
        layout.installDemo(from: indigo)
        let reach = TagReach.find(light, indigo: indigo, layout: layout.layout)
        XCTAssertEqual(reach.reached.count, 13)
        XCTAssertEqual(reach.leftOut, [])
        let on = reach.on(in: indigo)
        XCTAssertTrue(on > 0 && on < 13, "some on and some off, \(on)")
        _ = await TagSender().send(.on, to: light, indigo: indigo, layout: layout, plugin: CompanionPlugin(indigo: indigo))
        XCTAssertEqual(reach.on(in: indigo), 13)
        let evening = TagReach.find(TagSelection(tags: ["evening"]), indigo: indigo, layout: layout.layout)
        XCTAssertEqual(Set(evening.leftOut.map(\.why)), ["cover", "sensor", "garage", "lock"])
        XCTAssertEqual(evening.reached.count, 5)
    }

    /// The demo's examples come and go with the feature, so nobody who hasn't switched it on is shown it.
    func testTheDemosExamplesNeedTheFeature() {
        // The demo's tags are kept in Application Support; leave no folder there that wasn't.
        let folder = URL.applicationSupportDirectory.appending(path: "Tags Demo")
        let existed = FileManager.default.fileExists(atPath: folder.path)
        defer { if !existed { try? FileManager.default.removeItem(at: folder) } }
        TestingFeatures.shared.reset()
        let without = AppSession(settings: settings, demo: true)
        XCTAssertNil(without.screens.screen(DemoTags.dashboard))
        XCTAssertNil(TagStore.shared.smartDashboard(DemoTags.smart))
        DemoTags.install(indigo: without.indigo, screens: without.screens, on: true)
        XCTAssertEqual(without.screens.screen(DemoTags.dashboard)?.widgets.map(\.type), Array(repeating: "tagOnOff", count: 6))
        let board = TagStore.shared.smartDashboard(DemoTags.smart)
        XCTAssertEqual(board.flatMap(TagStore.shared.selection(for:)), light)
        let again = AppSession(settings: settings, demo: true)
        XCTAssertNil(again.screens.screen(DemoTags.dashboard))
        XCTAssertNil(TagStore.shared.smartDashboard(DemoTags.smart))
        settings.isDemoSession = false
    }

    // MARK: The widget in a dashboard file

    /// A device without the feature (or an older build, which doesn't know the type) opens the dashboard, changes
    /// something else and saves: the widget comes out exactly as it went in, fields nobody here knows included.
    func testTheWidgetSurvivesADeviceThatDoesntShowIt() throws {
        let files = LocalScreenFiles(folderName: "TagWidget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: files.folder) }
        let id = UUID()
        let widget = #"{"id": "T", "type": "tagOnOff", "x": 2, "y": 1, "w": 3, "h": 2, "label": "All Lights", "icon": "lightbulb", "settings": {"tags": ["light"], "match": "all", "except": ["guest"], "confirm": "always", "later": {"a": [1]}}, "newer": true}"#
        let text = #"{"schema": 1, "id": "\#(id.uuidString)", "name": "Home", "columns": 12, "version": 3, "widgets": [\#(widget), {"id": "C", "type": "clock", "x": 0, "y": 0, "w": 2, "h": 2}]}"#
        TestingFeatures.shared.reset()
        XCTAssertFalse(TestingFeatures.shared.isOn(.tagControl))
        var screen = try XCTUnwrap(ScreenDocument(data: Data(text.utf8)))
        screen.name = "Home 2"
        screen.widgets.removeAll { $0.id == "C" }
        try files.save(screen)
        let back = try XCTUnwrap(files.loadAll().first)
        let kept = try XCTUnwrap(back.widget("T"))
        XCTAssertEqual(kept.json, try JSONDecoder().decode(JSONValue.self, from: Data(widget.utf8)))
        XCTAssertEqual(TagSelection(kept), TagSelection(tags: ["light"], matchAll: true, except: ["guest"]))
        // And on a linked group, through the shared copy.
        var group = ScreenWidget(type: "group", x: 2, y: 1, w: 3, h: 2)
        group.id = "G"
        screen.widgets.append(group)
        let made = try XCTUnwrap(LinkedGroups.makeReusable(screen, group: "G", groups: LinkedGroupDocument()))
        XCTAssertEqual(made.linked.widgets.first { $0.id == "T" }?.settings, kept.settings)
    }

    func testDamagedSettingsChooseNothing() {
        var widget = ScreenWidget(type: TagSelection.widgetType)
        XCTAssertEqual(TagSelection(widget), TagSelection(tags: []))
        widget.settings = ["tags": .string("light"), "match": .number(1), "except": .array([.number(2), .string("guest")])]
        XCTAssertEqual(TagSelection(widget), TagSelection(tags: [], except: ["guest"]))
    }
}
