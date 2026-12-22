import XCTest
import DeckRunApart
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// Stands in for the Stream Deck app: keeps what it is told.
@MainActor
final class Deck: DeckLine {
    var messages: [[String: Any]] = []
    func send(_ message: [String: Any]) { messages.append(message) }
    func events(_ name: String, _ context: String? = nil) -> [[String: Any]] {
        messages.filter { $0["event"] as? String == name && (context == nil || $0["context"] as? String == context) }
    }
    func panel(_ show: String) -> [String: Any]? {
        events("sendToPropertyInspector").compactMap { $0["payload"] as? [String: Any] }.last { $0["show"] as? String == show }
    }
}

/// A made-up house and a running engine on it, whose orders are kept instead of sent.
@MainActor
final class TestHouse {
    let deck = Deck()
    let engine: Engine
    var orders: [Order] = []
    var answers = true
    /// Changes what the House Touch plugin in Indigo answers: the names, and the groups' devices.
    var answer: (String?, String?) -> Void = { _, _ in }
    var devices: [Int: JSONValue] = [:]
    var variables: [Int: JSONValue] = [:]
    var indigo: IndigoStore { engine.house.indigo }

    static let eastShade = 11, westShade = 12, northShade = 13, lamp = 1, plug = 2, fan = 3, plainFan = 4, door = 5, lock = 6
    static let motion = 20, outside = 21, meter = 22, wallSwitch = 30, ceiling = 31, broken = 32
    static let open = 101, closed = 102, normal = 105, lampsOn = 103, lampsOff = 104
    static let office = 201, guestMode = 202

    /// `shadesKnown`: the office variable counts as a shade variable, as if the House Touch plugin had read it from the
    /// house's triggers (with no shades listed, so no key goes through it). Without, the house is plain Indigo's.
    init(connected: Bool = true, shadesKnown: Bool = true) {
        DeviceAliases.set([:])
        DeviceKinds.set([:])
        var key: String? = "made-up-key"
        let settings = ServerSettings(keyPlace: APIKeyPlace(read: { key }, save: { key = $0; return errSecSuccess }, isReadable: { true }))
        settings.commitConnection(host: "indigo.example", reflector: "", apiKey: "made-up-key")
        engine = Engine(line: deck, arguments: nil, settings: settings)
        add(Self.lamp, "Desk Lamp", "Dimmer", ["onState": .bool(true), "brightness": .number(60)])
        add(Self.plug, "Printer Outlet", "Relay", ["onState": .bool(false)])
        add(Self.fan, "Office Fan", "SpeedControl", ["onState": .bool(true), "speedLevel": .number(33), "speedIndexCount": .number(4)])
        add(Self.plainFan, "Porch Fan", "Relay", ["onState": .bool(false)])
        add(Self.door, "Garage Door Opener", "Relay", ["onState": .bool(false)])
        add(Self.lock, "Front Door Lock", "Relay", ["onState": .bool(true), "subType": .string("Lock")])
        for (id, name) in [(Self.eastShade, "Office East Shade"), (Self.westShade, "Office West Shade"), (Self.northShade, "Office North Shade")] {
            add(id, name, "Dimmer", ["onState": .bool(false), "brightness": .number(0), "model": .string("Motor, Class C")])
        }
        add(Self.motion, "Hall Motion", "Sensor", ["onState": .bool(false), "batteryLevel": .number(15)])
        add(Self.outside, "Outside Temperature", "Sensor", ["supportsOnState": .bool(false), "sensorValue": .number(72.5), "displayStateValUi": .string("72.5 \u{00B0}F")])
        add(Self.meter, "Dryer Plug", "Relay", ["onState": .bool(true), "energyCurLevel": .number(412)])
        add(Self.wallSwitch, "Hall Switch", "Relay", ["onState": .bool(true)])
        add(Self.ceiling, "Hall Ceiling Light", "Dimmer", ["onState": .bool(false), "brightness": .number(0)])
        variables[Self.office] = .object(["id": .number(Double(Self.office)), "name": .string("officeDesiredShadeState"), "value": .string("closed")])
        variables[Self.guestMode] = .object(["id": .number(Double(Self.guestMode)), "name": .string("guestMode"), "value": .string("off")])
        if shadesKnown { engine.house.shadeTriggers = ["officeDesiredShadeState": [:]] }
        engine.ordersTaken = { [weak self] in self?.orders.append($0); return true }
        engine.alive = { [weak self] _ in self?.answers ?? false }
        load()
        if connected { connect() }
    }

    func add(_ id: Int, _ name: String, _ kind: String, _ more: [String: JSONValue]) {
        var raw: [String: JSONValue] = ["id": .number(Double(id)), "name": .string(name), "class": .string("indigo.\(kind)Device"),
                                        "supportsOnState": .bool(true), "enabled": .bool(true), "folderId": .number(7), "errorState": .string("")]
        raw.merge(more) { _, new in new }
        devices[id] = .object(raw)
    }

    func load() {
        let groups = [(Self.open, "Office Shades Open"), (Self.closed, "Office Shades Closed"), (Self.normal, "Office Shades Normal"), (Self.lampsOn, "Lamps On"), (Self.lampsOff, "Lamps Off")]
            .map { JSONValue.object(["id": .number(Double($0.0)), "name": .string($0.1), "folderId": .number(9)]) }
        indigo.loadForTests(devices: Array(devices.values), tags: [], actionGroups: groups)
    }

    func change(_ id: Int, _ values: [String: JSONValue]) {
        for (key, value) in values { devices[id]?[key] = value }
        load()
    }

    func variable(_ id: Int, _ value: String) {
        variables[id]?["value"] = .string(value)
        indigo.setForTests(indigo.state, variables: Array(variables.values))
    }

    func shades(_ heights: Int...) {
        for (id, height) in zip([Self.eastShade, Self.westShade, Self.northShade], heights) {
            change(id, ["brightness": .number(Double(height)), "onState": .bool(height > 0)])
        }
    }

    /// Connected, with every list read on this connection.
    func connect() {
        indigo.setForTests(.offline("between"))
        indigo.setForTests(.connected(.local), variables: Array(variables.values))
        engine.refresh()
    }

    func lose() {
        indigo.setForTests(.offline("Connection lost. Reconnecting\u{2026}"))
        engine.refresh()
    }

    static func place(_ context: String, _ settings: [String: Any], dial: Bool = false, device: String = "deck") -> DeckEvent.Place {
        let data = try! JSONSerialization.data(withJSONObject: settings)
        return DeckEvent.Place(action: DeckAction.uuid, context: context, device: device, settings: try! JSONDecoder().decode(JSONValue.self, from: data), isDial: dial)
    }

    @discardableResult
    func key(_ settings: [String: Any], _ context: String = "k", dial: Bool = false, device: String = "deck") -> DeckEvent.Place {
        let place = Self.place(context, settings, dial: dial, device: device)
        engine.take(.appeared(place))
        return place
    }

    /// A press and its moment of asking whether Indigo is there.
    func press(_ place: DeckEvent.Place) async {
        engine.take(.keyDown(place))
        engine.take(.keyUp(context: place.context))
        await settle()
    }

    func settle(_ seconds: Double = 0.03) async { try? await Task.sleep(for: .seconds(seconds)) }

    func face(_ context: String = "k") -> KeyFace { engine.face(context)! }
}

/// A house with the House Touch plugin in Indigo, which answers as given, or not at all.
@MainActor
func withPlugin(names: String? = #"{"aliases":{},"kinds":{}}"#, groups: String? = #"{"groups":{}}"#, shades: String = #"{"variables":{},"rooms":{}}"#) -> TestHouse {
    let house = TestHouse(connected: false)
    house.engine.house.forget()
    var names = names, groups = groups
    house.answer = { names = $0; groups = $1 }
    house.engine.house.companion.answerForTests = { action in
        switch action {
        case "doc": if let names { return (try JSONSerialization.data(withJSONObject: ["version": 1, "json": names]), 200) }
        case "action_group_devices": if let groups { return (Data(groups.utf8), 200) }
        case "shade_variables": return (Data(shades.utf8), 200)
        default: break
        }
        throw URLError(.timedOut)
    }
    house.variables[302] = .object(["id": .number(302), "name": .string("indigo_home_changes"), "value": .string(#"{"plugin":"0.21.0","versions":{"doc.names.all":1}}"#)])
    house.connect()
    return house
}
