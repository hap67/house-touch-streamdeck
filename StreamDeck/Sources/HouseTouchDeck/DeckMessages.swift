import Foundation
import IndigoHomeCore

/// How the Stream Deck app starts the plugin: `-port 28196 -pluginUUID … -registerEvent registerPlugin -info {…}`.
public struct LaunchArguments: Equatable {
    public let port: Int
    public let pluginUUID: String
    public let registerEvent: String
    public let info: JSONValue

    public init?(_ arguments: [String]) {
        var values: [String: String] = [:]
        var index = arguments.startIndex
        while index + 1 < arguments.endIndex {
            if ["-port", "-pluginUUID", "-registerEvent", "-info"].contains(arguments[index]) {
                values[arguments[index]] = arguments[index + 1]
                index += 2
            } else {
                index += 1
            }
        }
        guard let port = values["-port"].flatMap({ Int($0) }), (1...65535).contains(port),
              let uuid = values["-pluginUUID"], !uuid.isEmpty,
              let event = values["-registerEvent"], !event.isEmpty else { return nil }
        self.port = port
        pluginUUID = uuid
        registerEvent = event
        info = values["-info"].flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) } ?? .object([:])
    }

    /// The decks known at the start: id and type. One that is missing here still works.
    var devices: [String: Int] {
        var found: [String: Int] = [:]
        for device in info["devices"]?.array ?? [] {
            if let id = device["id"]?.string { found[id] = device["type"]?.int }
        }
        return found
    }
}

/// What the Stream Deck app says, as far as this plugin listens. Anything else, damaged or new, is ignored.
enum DeckEvent: Equatable {
    struct Place: Equatable {
        var action: String
        var context: String
        var device: String
        var settings: JSONValue
        var isDial = false
        var column = 0
        var row = 0
        var inMultiAction = false
    }

    case appeared(Place)
    case disappeared(context: String)
    case keyDown(Place)
    case keyUp(context: String)
    case dialDown(Place)
    case dialTurned(Place, ticks: Int)
    case touched(Place, hold: Bool)
    case settings(Place)
    case title(context: String, title: String)
    case panelOpened(action: String, context: String)
    case panelClosed(context: String)
    case panelSaid(action: String, context: String, payload: JSONValue)
    case deckConnected(id: String, type: Int?)
    case deckDisconnected(id: String)
    case wokeUp

    static func parse(_ text: String) -> DeckEvent? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              let event = message["event"]?.string else { return nil }
        let payload = message["payload"]
        func place() -> Place? {
            guard let action = message["action"]?.string, let context = message["context"]?.string, !context.isEmpty else { return nil }
            return Place(action: action, context: context, device: message["device"]?.string ?? "",
                         settings: payload?["settings"].flatMap { $0.object == nil ? nil : $0 } ?? .object([:]),
                         isDial: payload?["controller"]?.string == "Encoder",
                         column: payload?["coordinates"]?["column"]?.int ?? 0, row: payload?["coordinates"]?["row"]?.int ?? 0,
                         inMultiAction: payload?["isInMultiAction"]?.bool ?? false)
        }
        let context = message["context"]?.string ?? ""
        switch event {
        case "willAppear": return place().map(DeckEvent.appeared)
        case "willDisappear": return context.isEmpty ? nil : .disappeared(context: context)
        case "keyDown": return place().map(DeckEvent.keyDown)
        case "keyUp": return context.isEmpty ? nil : .keyUp(context: context)
        case "dialDown": return place().map(DeckEvent.dialDown)
        case "dialRotate":
            guard let place = place(), let ticks = payload?["ticks"]?.int, ticks != 0 else { return nil }
            return .dialTurned(place, ticks: max(-200, min(200, ticks)))
        case "touchTap": return place().map { .touched($0, hold: payload?["hold"]?.bool ?? false) }
        case "didReceiveSettings": return place().map(DeckEvent.settings)
        case "titleParametersDidChange": return context.isEmpty ? nil : .title(context: context, title: payload?["title"]?.string ?? "")
        case "propertyInspectorDidAppear": return context.isEmpty ? nil : .panelOpened(action: message["action"]?.string ?? "", context: context)
        case "propertyInspectorDidDisappear": return context.isEmpty ? nil : .panelClosed(context: context)
        case "sendToPlugin":
            guard !context.isEmpty, let payload else { return nil }
            return .panelSaid(action: message["action"]?.string ?? "", context: context, payload: payload)
        case "deviceDidConnect":
            return message["device"]?.string.map { .deckConnected(id: $0, type: message["deviceInfo"]?["type"]?.int) }
        case "deviceDidDisconnect": return message["device"]?.string.map(DeckEvent.deckDisconnected)
        case "systemDidWakeUp": return .wokeUp
        default: return nil
        }
    }
}

/// What the plugin says to the Stream Deck app.
enum DeckCommand {
    static func register(_ arguments: LaunchArguments) -> [String: Any] {
        ["event": arguments.registerEvent, "uuid": arguments.pluginUUID]
    }

    static func image(_ png: Data, context: String) -> [String: Any] {
        ["event": "setImage", "context": context, "payload": ["image": dataURI(png), "target": 0]]
    }

    /// A dial's part of the strip, drawn whole by the plugin (`layouts/strip.json` is one picture).
    static func strip(_ png: Data, context: String) -> [String: Any] {
        ["event": "setFeedback", "context": context, "payload": ["strip": dataURI(png)]]
    }

    static func alert(_ context: String) -> [String: Any] { ["event": "showAlert", "context": context] }

    static func settings(_ settings: JSONValue, context: String) -> [String: Any] {
        ["event": "setSettings", "context": context, "payload": plain(settings)]
    }

    static func panel(_ payload: [String: Any], action: String, context: String) -> [String: Any] {
        ["event": "sendToPropertyInspector", "action": action, "context": context, "payload": payload]
    }

    static func log(_ text: String) -> [String: Any] { ["event": "logMessage", "payload": ["message": text]] }

    private static func dataURI(_ png: Data) -> String { "data:image/png;base64," + png.base64EncodedString() }

    static func plain(_ value: JSONValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let d): return d == d.rounded() && abs(d) < 9e15 ? Int(d) as Any : d
        case .string(let s): return s
        case .array(let a): return a.map(plain)
        case .object(let o): return o.mapValues(plain)
        }
    }
}
