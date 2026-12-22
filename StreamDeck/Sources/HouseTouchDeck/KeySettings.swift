import Foundation
import IndigoHomeCore

public enum DeckAction {
    public static let pluginUUID = "com.5th-imperium.indigohome.streamdeck"
    /// The one action in the Stream Deck app's list, for keys and dials.
    public static let uuid = pluginUUID + ".control"

    /// Stream Deck may hand the identifier back in another case.
    static func isOurs(_ action: String) -> Bool { action.lowercased() == uuid }
}

/// What a key was set up to do. Stream Deck keeps this with the key, so copying a key to another deck brings it
/// along; it never holds anything about the connection. Read leniently: an unknown or missing value is the usual one, except
/// for what a press does.
struct KeySettings: Equatable {
    enum What: String { case device, group, variable }
    enum Press: String {
        case toggle, on, off
        /// Where every chosen device dims.
        case level, brighter, dimmer
        /// Where the device has speeds.
        case nextSpeed, speed
        /// Nothing: the key shows what the device measures.
        case read
        /// Something this version doesn't know, from a newer one or a damaged key: nothing is sent, and the key says so.
        case unknown
    }

    var what = What.device
    /// Usually one.
    var devices: [Int] = []
    var group: Int?
    var variable: Int?
    var press = Press.toggle
    var level = 50
    var step = 10
    var speed = 1
    var reading = "auto"

    /// The value a variable key sets; nil only shows the variable. With a second one, a press switches between the two.
    var value: String?
    var otherValue: String?

    /// One device as an action group leaves it: at a level (a shade's height, a light's brightness), or on or off.
    /// One device as the key leaves it: Core's, the same as the dashboard's On / Off widget uses.
    typealias Left = WantedState
    /// "Lit when": the key is lit while all of these are so. Empty: an action group's key never is, and a variable's while
    /// the variable has the key's value.
    var lit: [Left] = []

    /// The picture the person chose, from the app's icon library; nil is the automatic one. Only a picture: nothing that
    /// decides what a press does looks at it.
    var icon: String?

    /// An action group's key: true asks for a second press, false runs on one press, nil is automatic (asks when the
    /// group works a lock or garage door, or, where nobody can tell what it works, when its name says it might). False
    /// never overrides a lock the House Touch plugin found in the group.
    var askFirst: Bool?

    /// What turning a dial does to a dimmer or fan: nil or false changes it at once; true only chooses a level, which a
    /// press of the dial then sets. Shades always choose first, whatever this says: turning never moves them.
    var dialChooses: Bool?

    /// The name on the key, when the person typed one.
    var name: String?
    /// The chosen thing's name when it was chosen, shown until Indigo has answered for the first time.
    var lastName: String?

    init() {}

    init(_ raw: JSONValue) {
        func text(_ key: String) -> String? {
            guard let text = raw[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return String(text.prefix(200))
        }
        func id(_ key: String) -> Int? { raw[key]?.int.flatMap { $0 > 0 ? $0 : nil } }
        func number(_ key: String, _ usual: Int, _ most: Int) -> Int { min(max(raw[key]?.int ?? usual, 1), most) }
        what = text("what").flatMap(What.init) ?? .device
        var seen = Set<Int>()
        devices = (raw["devices"]?.array ?? []).prefix(60).compactMap(\.int).filter { $0 > 0 && seen.insert($0).inserted }
        group = id("group")
        variable = id("variable")
        let told = raw["press"]
        press = told == nil || told == .null || told == .string("") ? .toggle : text("press").flatMap(Press.init) ?? .unknown
        level = number("level", 50, 100)
        step = number("step", 10, 50)
        speed = number("speed", 1, 20)
        reading = text("reading") ?? "auto"
        value = text("value")
        otherValue = text("otherValue")
        var listed = Set<Int>()
        lit = (raw["lit"]?.array ?? []).prefix(60).compactMap { one in
            guard let id = one["id"]?.int, id > 0, listed.insert(id).inserted else { return nil }
            if let level = one["level"]?.int { return Left(id: id, level: min(max(level, 0), 100)) }
            return one["on"]?.bool.map { Left(id: id, on: $0) }
        }
        // One this version doesn't have is the automatic one.
        icon = text("icon").flatMap { IconLibrary.contains($0) ? $0 : nil }
        askFirst = raw["askFirst"]?.bool
        dialChooses = raw["dialChooses"]?.bool
        name = text("name")
        lastName = text("lastName")
    }

    /// A key just dragged out, with nothing chosen yet.
    var isNew: Bool { devices.isEmpty && group == nil && variable == nil }

    /// What the key acts on. Keys on several decks with the same one wait, move and switch as one.
    var subject: String {
        switch what {
        case .device: return "devices \(devices.sorted())"
        case .group: return "group \(group ?? 0)"
        case .variable: return "variable \(variable ?? 0)"
        }
    }
}
