import Foundation
import CoreGraphics

/// The whole floorplan layout. Stored as JSON in the Indigo variable `floorplan_layout`
/// so every family device sees the same plan.
public struct FloorplanLayout: Codable, Equatable {
    public var version: Int = 1
    public var areas: [Area] = []
    /// Areas this build couldn't read (damaged, or from a newer build), kept exactly as they came so a
    /// save writes them back unchanged instead of deleting them for everyone. Not shown.
    public var keptAreas: [JSONValue] = []

    fileprivate enum CodingKeys: String, CodingKey { case version, areas }

    /// Every area ID in the stored plan, including the ones this build couldn't read.
    public var allAreaIDs: Set<String> {
        Set(areas.map(\.id.uuidString) + keptAreas.compactMap { $0["id"]?.string })
    }

    public init(version: Int = 1, areas: [Area] = [], keptAreas: [JSONValue] = []) {
        self.version = version
        self.areas = areas
        self.keptAreas = keptAreas
    }
}

/// One person's own layer on top of the shared plan. Stored as JSON in the Indigo
/// variable `floorplan_user_<name>`, so all of that person's devices stay in step.
public struct PersonalLayout: Codable, Equatable {
    public var version: Int = 1
    /// Extra items, keyed by area ID.
    public var placements: [String: [Placement]] = [:]
    /// Shared items this person has chosen to hide.
    public var hidden: Set<UUID> = []
    /// The area the app opens on for this person (nil: the first area).
    public var startArea: UUID? = nil
    /// Items this build couldn't read, by area ID, kept as they came and written back unchanged.
    public var keptPlacements: [String: [JSONValue]] = [:]

    fileprivate enum CodingKeys: String, CodingKey { case version, placements, hidden, startArea }

    public init(version: Int = 1, placements: [String: [Placement]] = [:], hidden: Set<UUID> = [], startArea: UUID? = nil, keptPlacements: [String: [JSONValue]] = [:]) {
        self.version = version
        self.placements = placements
        self.hidden = hidden
        self.startArea = startArea
        self.keptPlacements = keptPlacements
    }
}

/// A floor or major area (Main Floor, Upstairs, Workshop…).
public struct Area: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name: String
    /// A PNG/JPG/PDF bundled in the app's Floorplans folder, e.g. "Main Floor.png".
    public var imageName: String? = nil
    /// Or an image served on the LAN, e.g. "http://192.168.1.10/floorplans/workshop.png".
    public var imageURL: String? = nil
    /// Or an image kept on the Indigo Mac by the companion plugin, e.g. "Main Floor.png".
    /// Takes priority over the other two. (Older app builds ignore it.)
    public var serverImage: String? = nil
    /// How the floorplan image is drawn in Dark mode.
    public var darkMode: DarkModeStyle = .dim
    /// Show the stylized plan drawn on the Indigo Mac by the companion plugin (walls, floors, paint,
    /// lit by the area's lights) instead of the plain image. (Older app builds ignore it.)
    public var stylized: Bool = false
    /// Once asked for a small "i" beside each item. The "i" buttons were dropped (17 November 2026); the
    /// stored field is still read and written back, unused.
    public var showInfo: Bool? = nil
    public var placements: [Placement] = []
    /// Items this build couldn't read (damaged, or of a kind from a newer build), kept exactly as they came
    /// so a save writes them back unchanged. Not shown.
    public var keptPlacements: [JSONValue] = []
    /// Fields this build doesn't know (from a newer build), kept as they came and written back, so an
    /// older device saving the plan doesn't wipe them for everyone.
    public var extra: [String: JSONValue] = [:]

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, imageName, imageURL, serverImage, darkMode, stylized, showInfo, placements
    }


    public var imageKey: String { "\(serverImage ?? "")|\(imageName ?? "")|\(imageURL ?? "")" }

    public init(id: UUID = UUID(), name: String, imageName: String? = nil, imageURL: String? = nil, serverImage: String? = nil, darkMode: DarkModeStyle = .dim, stylized: Bool = false, showInfo: Bool? = nil, placements: [Placement] = [], keptPlacements: [JSONValue] = []) {
        self.id = id
        self.name = name
        self.imageName = imageName
        self.imageURL = imageURL
        self.serverImage = serverImage
        self.darkMode = darkMode
        self.stylized = stylized
        self.showInfo = showInfo
        self.placements = placements
        self.keptPlacements = keptPlacements
    }
}

/// How a floorplan image is drawn in Dark mode.
public enum DarkModeStyle: String, Codable, CaseIterable, Identifiable {
    /// Darken the whole image; suits colour-filled plans.
    case dim
    /// Swap light and dark; suits plain line drawings (dark lines on a clear background).
    case invert
    /// Draw it unchanged.
    case none

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .dim: return "Dim (color plans)"
        case .invert: return "Invert (line drawings)"
        case .none: return "Keep as is"
        }
    }
}

/// Something pinned to a floorplan. Positions are fractions (0–1) of the image size,
/// so the same layout works on iPhone and iPad in either orientation.
public struct Placement: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Identifiable {
        case device, actionGroup, variable, text
        /// Several shades shown as one line along their windows (the name is in `label`).
        case shadeGroup
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .device: return "Devices"
            case .actionGroup: return "Action Groups"
            case .variable: return "Variables"
            case .text: return "Text"
            case .shadeGroup: return "Shades"
            }
        }
    }

    public var id = UUID()
    public var kind: Kind
    public var objectId: Int
    public var x: Double
    public var y: Double
    public var style: DeviceStyle = .auto { didSet { unknownStyle = nil } }
    /// An icon this build doesn't know (from a newer build), drawn as Automatic. Kept and written back until someone
    /// here chooses another, so saving the plan doesn't take it off for everyone.
    public private(set) var unknownStyle: String? = nil
    /// The icon as the plan stores it.
    public var storedStyle: String { unknownStyle ?? style.rawValue }
    /// Swap open/closed (or locked/unlocked) for sensors that report the other way round.
    public var invert: Bool = false
    /// Optional short name to show instead of the Indigo name.
    public var label: String? = nil
    /// The wall switch that powers this device (a fan or light that should never be commanded
    /// directly). Taps and controls act on the switch, and the marker shows the switch's state.
    public var controlledBy: Int? = nil
    /// A fan's own light, controlled separately (a ring around the fan shows it; a tap asks which).
    public var lightDevice: Int? = nil

    /// Christmas trees: which tree to draw and the colour of its lights.
    public var treeSize: TreeSize = .medium
    public var treeLights: TreeLights = .colour
    /// Text items (room names, notes): the words are in `label`; this is how big they are.
    public var textSize: TextSize = .medium
    /// String lights: where the far end of the string is (0–1 on the flat plan, like `x` and `y`).
    /// Without it the string runs a short way to the right of its start.
    public var endX: Double? = nil
    public var endY: Double? = nil
    /// Shade groups: the shades in the group, and the line along their windows as [x, y] points on the
    /// flat plan (two or more; bends follow a bay or a curve).
    public var shades: [Int]? = nil
    public var path: [[Double]]? = nil
    /// Ask before a tap acts ("Close Dining Room?"): true always, false never, nil as this device's
    /// Settings say for the kind of thing (shades ask, lights don't). Doors, garage doors and locks ask anyway.
    public var confirm: Bool? = nil
    /// Images for many states (devices only): up to 20 rules, each a range or value of one of the device's
    /// states and the icon to show then (`StateImageSet`). Nil shows the usual icon.
    public var stateImages: StateImageSet? = nil
    /// Fields this build doesn't know (from a newer build), kept as they came and written back, so an
    /// older device saving the plan doesn't wipe them for everyone.
    public var extra: [String: JSONValue] = [:]

    /// Every stored field but `extra`; read in `init(from:)` and written in `encode(to:)`, both by hand.
    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case id, kind, objectId, x, y, style, invert, label, controlledBy, lightDevice, treeSize, treeLights,
             textSize, endX, endY, shades, path, confirm, stateImages
    }

    /// The device that taps, controls and the shown state belong to.
    public var actingDeviceID: Int { controlledBy ?? objectId }

    /// The device a tap works and whose state shows, given what the fixture is: a light or fan behind a wall
    /// switch is worked through the switch; a shade or blind is always itself, with its own icon and position
    /// (owner, 29 November 2026: the Master Bedroom and Craft Room shades, set behind their wall switches,
    /// showed as on/off switches with a switch's icon). Its wall switch is kept in step by Indigo's triggers.
    @MainActor public func actingDeviceID(in indigo: IndigoStore) -> Int {
        guard let switchID = controlledBy else { return objectId }
        if let fixture = indigo.devices[objectId], style.resolved(for: fixture).semantics == .position {
            return objectId
        }
        return switchID
    }

    /// Shade groups: the line's points, with a short default line for a new group.
    public var runPoints: [CGPoint] {
        let points = (path ?? []).compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        if points.count >= 2 { return points }
        return [CGPoint(x: x, y: y), CGPoint(x: x > 0.8 ? x - 0.2 : x + 0.2, y: y)]
    }

    /// String lights: the far end, with a default for strings placed before ends were stored.
    public var stringEnd: CGPoint {
        if let endX, let endY { return CGPoint(x: endX, y: endY) }
        return CGPoint(x: x > 0.85 ? x - 0.15 : x + 0.15, y: y)
    }

    public init(id: UUID = UUID(), kind: Kind, objectId: Int, x: Double, y: Double, style: DeviceStyle = .auto, invert: Bool = false, label: String? = nil, controlledBy: Int? = nil, lightDevice: Int? = nil, treeSize: TreeSize = .medium, treeLights: TreeLights = .colour, textSize: TextSize = .medium, endX: Double? = nil, endY: Double? = nil, shades: [Int]? = nil, path: [[Double]]? = nil, confirm: Bool? = nil, stateImages: StateImageSet? = nil) {
        self.id = id
        self.kind = kind
        self.objectId = objectId
        self.x = x
        self.y = y
        self.style = style
        self.invert = invert
        self.label = label
        self.controlledBy = controlledBy
        self.lightDevice = lightDevice
        self.treeSize = treeSize
        self.treeLights = treeLights
        self.textSize = textSize
        self.endX = endX
        self.endY = endY
        self.shades = shades
        self.path = path
        self.confirm = confirm
        self.stateImages = stateImages
    }
}

public enum TreeSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
}

public enum TextSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
    public var points: CGFloat {
        switch self {
        case .small: return 12
        case .medium: return 16
        case .large: return 22
        }
    }
}

public enum TreeLights: String, Codable, CaseIterable, Identifiable {
    case colour, white
    public var id: String { rawValue }
    public var label: String { self == .colour ? "Colored" : "White" }
}

/// How a device is drawn and how a tap behaves.
public enum DeviceStyle: String, Codable, CaseIterable, Identifiable {
    case auto, light, lamp, can, dome, porch, led4, led8, string, outlet, fan, shade, blind, door, window, garage, lock, motion, temperature, water, tree, generic

    public var id: String { rawValue }

    public enum Semantics {
        case power      // on = lit up
        case openAlert  // on = open / active (red), off = closed / clear (blue)
        case lock       // on = locked (blue), off = unlocked (red)
        case info       // shows a reading
        case position   // on = up / open, off = down / closed (blinds); not "lit"
    }

    public var label: String {
        switch self {
        case .auto: return "Automatic"
        case .light: return "Light"
        case .lamp: return "Lamp"
        case .can: return "Can light"
        case .dome: return "Dome ceiling light"
        case .porch: return "Porch light"
        case .led4: return "LED ceiling panel, 4 ft"
        case .led8: return "LED ceiling panel, 8 ft"
        case .string: return "String lights"
        case .outlet: return "Outlet / relay"
        case .fan: return "Fan"
        case .shade: return "Shade"
        case .blind: return "Blind"
        case .door: return "Door"
        case .window: return "Window"
        case .garage: return "Garage door"
        case .lock: return "Lock"
        case .motion: return "Motion sensor"
        case .temperature: return "Temperature / reading"
        case .water: return "Sprinkler / water"
        case .tree: return "Christmas tree"
        case .generic: return "Generic on/off"
        }
    }

    public func resolved(for device: IndigoDevice) -> DeviceStyle {
        // Automatic means: what a person confirmed this device is ("What is this?"), else the guess.
        if self == .auto, let confirmed = DeviceKinds.kind(for: device.id), confirmed != .auto {
            return confirmed.resolved(for: device)
        }
        guard self == .auto else {
            // A chosen icon or "Show as" never turns off asking first: when Indigo's own subtype says the
            // device is a lock or a garage door, that wins over a style that wouldn't ask (review, 18
            // November 2026). A door style already asks, so it is kept.
            if !needsConfirmation, device.kind != .sensor, device.supportsOnState,
               let safety = Self.safety(subType: device.subType, lockProperty: device.isLockSubType) {
                return safety
            }
            return self
        }
        return Self.guess(for: device).style
    }

    /// Whether what this device is changes how it acts and the app can only guess it: a switchable
    /// device of one of Indigo's general kinds (dimmer, relay, multi-I/O, other). These are the ones
    /// "What is this?" asks about (owner, 18 November 2026: the house's shades are "Motor, Class C").
    public static func isGeneric(_ device: IndigoDevice) -> Bool {
        [.dimmer, .relay, .multiIO, .other].contains(device.kind) && device.supportsOnState
    }

    /// The app's guess at what a device is, and what it was guessed from, in words for "What is this?".
    public static func guess(for device: IndigoDevice) -> (style: DeviceStyle, reason: String) {
        if [.dimmer, .relay, .multiIO, .other].contains(device.kind), device.supportsOnState {
            // Locks, garage doors and doors first, so they ask before acting instead of showing as an
            // outlet with a one-tap "Turn off" (16 November 2026). Sensors never get here: they stay read-only.
            // Indigo's own subtype says so for certain (a plugin's lock or garage door opener); a name only
            // suggests it.
            if let safety = Self.safety(subType: device.subType, lockProperty: device.isLockSubType) {
                return (safety, "Indigo says so")
            }
            // Indigo says it's a plain switch or outlet (a plugin declares it): a word in its name doesn't make
            // it a door. "Utility Door Announce" (House Touch Network's Protect Announce) showed as a door
            // "open for 11 minutes" (owner, 29 November 2026).
            if Self.plainSwitch(subType: device.subType) {
                if let result = Self.result(fromName: device.name) { return (result, "from its name") }
                return (.outlet, "Indigo says it\u{2019}s a switch")
            }
            // An Indigo Device Group stands for its members, so "door" in its name ("All Door Chimes", owner, 22
            // December 2026) doesn't make it a door; a lock or a garage door in its name still asks first.
            let group = device.pluginId == IndigoDevice.groupPluginID
            if let safety = Self.safety(fromName: device.name, model: device.model), !(group && safety == .door) {
                return (safety, "from its name")
            }
            if group {
                if let result = Self.result(fromName: device.name) { return (result, "from its name") }
                return (.outlet, "an Indigo Device Group")
            }
            // Show what the switch does, not what it is: a plug named "Back Porch Lamp" is a light.
            if let result = Self.result(fromName: device.name) { return (result, "from its name") }
        }
        switch device.kind {
        case .dimmer: return (.light, "from Indigo\u{2019}s type, dimmer")
        case .relay: return (.outlet, "from Indigo\u{2019}s type, relay")
        case .speedControl: return (.fan, "from Indigo\u{2019}s type")
        case .thermostat: return (.temperature, "from Indigo\u{2019}s type")
        case .sprinkler: return (.water, "from Indigo\u{2019}s type")
        case .sensor: return (device.supportsOnState ? .generic : .temperature, "from Indigo\u{2019}s type")
        case .multiIO, .other: return (device.supportsOnState ? .generic : .temperature, "from Indigo\u{2019}s type")
        }
    }

    /// A lock or garage door by Indigo's own subtype (`subType` on the device feed), which a plugin declares in
    /// its Devices.xml: `kRelayDeviceSubType.Lock` (SmartRent's lock) and `kRelayDeviceSubType.GarageController`
    /// (Virtual Garage Door) are relays to Indigo, so before this they showed as plain outlets that switched on
    /// one tap. The feed's spelling isn't documented (its one example is "Plug-In" for `PlugIn`), so the value
    /// is compared as letters only, after any "kRelayDeviceSubType." prefix. A plugin relay with the
    /// `IsLockSubType` property is a lock to Indigo too. Found by the plugin survey of 18 November 2026.
    public static func safety(subType: String, lockProperty: Bool = false) -> DeviceStyle? {
        if lockProperty { return .lock }
        let last = subType.split(separator: ".").last.map(String.init) ?? subType
        switch last.lowercased().filter(\.isLetter) {
        case "lock", "doorlock", "deadbolt", "smartlock": return .lock
        case "garagecontroller", "garagedoor", "garagedooropener", "garageopener", "garage": return .garage
        default: return nil
        }
    }

    /// Whether Indigo's relay subtype says it's an ordinary switch, outlet or plug (`kRelayDeviceSubType.Switch`,
    /// `.Outlet`, `.PlugIn`), compared as letters only like `safety(subType:)`.
    public static func plainSwitch(subType: String) -> Bool {
        let last = subType.split(separator: ".").last.map(String.init) ?? subType
        return ["switch", "outlet", "plugin", "plug"].contains(last.lowercased().filter(\.isLetter))
    }

    /// A switchable device whose name (or Indigo's model, "Door Lock") says it is a lock, a garage door
    /// or a door: these ask before acting. Only used for devices that can be switched, never for sensors,
    /// so "Back Door Sensor" stays a read-only sensor.
    ///
    /// The house names wall switches by where they are, with what they work in braces: "Great Room Switch -
    /// North wall near back porch doors {Porch Fans}" is a fan switch, not a door, and "Relay {Workshop
    /// Garage Door}" is a garage door. So when a name has braces only the part inside them counts, and
    /// anything that names what it powers (a light, fan, shade, tree: `result(fromName:)`) is never a door
    /// ("Front Door Light", "Kitchen Door Shade"). A lock named only in the device's name, with nothing in
    /// Indigo's model to say it is one, is treated as a door: it asks first, and is switched on and off like
    /// the relay it may well be, not sent Indigo's lock commands (owner's devices read from Indigo's
    /// database, 16 November 2026).
    public static func safety(fromName name: String, model: String = "") -> DeviceStyle? {
        NameGuesses.safety.value(for: name + "\u{0}" + model) { readSafety(fromName: name, model: model) }
    }

    private static func readSafety(fromName name: String, model: String) -> DeviceStyle? {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        }
        var subject = name
        if let open = name.firstIndex(of: "{"), let close = name[open...].firstIndex(where: { $0 == "}" || $0 == "]" }),
           name.index(after: open) < close {
            subject = String(name[name.index(after: open)..<close])
        }
        let named = words(subject), modelWords = words(model)
        let locks: Set = ["lock", "locks", "deadbolt", "deadbolts"]
        if !modelWords.isDisjoint(with: locks) { return .lock }
        if result(fromName: subject) != nil { return nil }
        let lights: Set = ["lamp", "lamps", "light", "lights", "lighting", "lantern", "lanterns", "sconce", "sconces",
                           "chandelier", "pendant", "pendants", "bulb", "bulbs", "spotlight", "floodlight", "led",
                           "fan", "fans", "shade", "shades", "blind", "blinds", "outlet", "outlets", "plug"]
        if !named.isDisjoint(with: lights) { return nil }
        let doors: Set = ["door", "doors", "gate", "gates"]
        if named.contains("garage") && !named.isDisjoint(with: doors.union(["opener", "openers"]))
            || modelWords.contains("garage") && !modelWords.isDisjoint(with: doors.union(["opener"])) {
            return .garage
        }
        if !named.isDisjoint(with: locks) || !named.isDisjoint(with: doors) { return .door }
        return nil
    }

    /// Words in a device's name that say what it powers. Keep in step with the plugin's `name_result`.
    public static func result(fromName name: String) -> DeviceStyle? {
        NameGuesses.result.value(for: name) { readResult(fromName: name) }
    }

    private static func readResult(fromName name: String) -> DeviceStyle? {
        let words = Set(name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        if words.contains("tree") || words.contains("christmas") || words.contains("xmas") { return .tree }
        let lights: Set = ["lamp", "lamps", "light", "lights", "lighting", "lantern", "lanterns", "sconce", "sconces"]
        if (words.contains("string") || words.contains("strings")) && !words.isDisjoint(with: lights.union(["bulbs", "led"])) { return .string }
        if words.contains("porch") && !words.isDisjoint(with: lights) { return .porch }
        if !words.isDisjoint(with: ["can", "cans", "recessed", "downlight", "downlights"]) { return .can }
        if words.contains("dome") { return .dome }
        if words.contains("lamp") || words.contains("lamps") { return .lamp }
        if words.contains("led") && !words.isDisjoint(with: ["panel", "panels", "shop"]) { return .led4 }
        let anyLight: Set = ["lamp", "lamps", "light", "lights", "lighting", "sconce", "sconces", "chandelier",
                           "pendant", "pendants", "bulb", "bulbs", "lantern", "lanterns", "spotlight", "floodlight"]
        if !words.isDisjoint(with: anyLight) { return .light }
        if words.contains("fan") || words.contains("fans") { return .fan }
        if words.contains("blind") || words.contains("blinds") { return .blind }
        let shades: Set = ["shade", "shades", "curtain", "curtains", "drape", "drapes"]
        if !words.isDisjoint(with: shades) { return .shade }
        return nil
    }

    public var semantics: Semantics {
        switch self {
        case .door, .window, .garage, .motion: return .openAlert
        case .lock: return .lock
        case .temperature: return .info
        case .shade, .blind: return .position
        case .auto, .light, .lamp, .can, .dome, .porch, .led4, .led8, .string, .outlet, .fan, .water, .tree, .generic: return .power
        }
    }

    /// Doors, garages and locks ask before acting so a stray tap can't open the house.
    public var needsConfirmation: Bool {
        self == .garage || self == .lock || self == .door
    }

    /// `active` means on / open / unlocked.
    public func symbol(active: Bool) -> String {
        switch self {
        case .light: return active ? "lightbulb.fill" : "lightbulb"
        case .lamp: return active ? "lamp.table.fill" : "lamp.table"
        case .can, .dome, .porch, .led4, .led8, .string: return "ih.light.\(rawValue)" + (active ? ".lit" : "")
        case .outlet: return active ? "poweroutlet.type.b.fill" : "poweroutlet.type.b"
        case .fan: return active ? "fan.fill" : "fan"
        case .shade: return active ? "roller.shade.open" : "roller.shade.closed"
        case .blind: return active ? "blinds.horizontal.open" : "blinds.horizontal.closed"
        case .door: return active ? "door.left.hand.open" : "door.left.hand.closed"
        case .window: return active ? "window.vertical.open" : "window.vertical.closed"
        case .garage: return active ? "door.garage.open" : "door.garage.closed"
        case .lock: return active ? "lock.open.fill" : "lock.fill"
        case .motion: return active ? "figure.walk.motion" : "figure.stand"
        case .temperature: return "thermometer.medium"
        case .water: return active ? "drop.fill" : "drop"
        case .tree: return Self.treeSymbol(.medium, lit: active)
        case .generic, .auto: return active ? "power.circle.fill" : "power.circle"
        }
    }

    /// The app's own symbols (in Assets.xcassets, drawn by scripts/make_symbols.py) rather than Apple's.
    public var isCustomSymbol: Bool { [.tree, .can, .dome, .porch, .led4, .led8, .string].contains(self) }

    /// Kinds of light: lit yellow when on, and they light the stylized plan.
    public var isLight: Bool { [.light, .lamp, .can, .dome, .porch, .led4, .led8, .string].contains(self) }

    /// Font size for the app's own symbols in a marker (wide ones smaller so they fit the circle).
    public var markerSymbolSize: CGFloat {
        switch self {
        case .led8, .string: return 22
        case .led4: return 26
        case .can, .dome, .porch: return 30
        case .tree: return 28
        default: return 23
        }
    }

    public static func treeSymbol(_ size: TreeSize, lit: Bool) -> String {
        "ih.tree.\(size.rawValue)" + (lit ? ".lit" : "")
    }

    public var alertWord: String { self == .motion ? "Motion" : "Open" }
    public var calmWord: String { self == .motion ? "Clear" : "Closed" }
}

/// What names were read as: the same name always reads the same, and every device's name was taken apart again, two or
/// three times, for every change of any device (19 December 2026).
private final class NameGuesses: @unchecked Sendable {
    static let safety = NameGuesses(), result = NameGuesses()
    /// More than any house has names, so typing in a name field can't make it grow for ever.
    private static let most = 2000
    private let lock = NSLock()
    private var read: [String: DeviceStyle?] = [:]

    func value(for key: String, _ work: () -> DeviceStyle?) -> DeviceStyle? {
        lock.lock()
        let kept = read[key]
        lock.unlock()
        if let kept { return kept }
        let found = work()
        lock.lock()
        if read.count >= Self.most { read.removeAll() }
        read.updateValue(found, forKey: key)
        lock.unlock()
        return found
    }
}

// MARK: - Lenient decoding, so older or hand-edited layouts still load

/// One entry of a stored list: read when this build can, otherwise kept exactly as it came, so that saving
/// writes it back unchanged. Before 16 November 2026 one unreadable item made the whole shared plan
/// unreadable; the device then kept its old copy and its next edit saved that over everyone's.
public struct Readable<Value: Decodable>: Decodable {
    public let value: Value?
    public let raw: JSONValue?

    public init(from decoder: Decoder) throws {
        if let value = try? Value(from: decoder) {
            self.value = value
            raw = nil
        } else {
            value = nil
            raw = try JSONValue(from: decoder)
        }
    }

    /// Splits a list into what could be read and what is kept as it came.
    public static func split(_ entries: [Readable<Value>]) -> (read: [Value], kept: [JSONValue]) {
        var read: [Value] = [], kept: [JSONValue] = []
        for entry in entries {
            if let value = entry.value { read.append(value) } else if let raw = entry.raw { kept.append(raw) }
        }
        return (read, kept)
    }
}

extension FloorplanLayout {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        let (read, kept) = Readable.split(try c.decodeIfPresent([Readable<Area>].self, forKey: .areas) ?? [])
        // Two areas with one ID would confuse the plan's lists: the second gets a new one.
        var seen = Set<UUID>()
        areas = read.map { area in
            var area = area
            if !seen.insert(area.id).inserted { area.id = UUID(); seen.insert(area.id) }
            return area
        }
        keptAreas = kept
    }

    /// Written by hand so the areas this build couldn't read go back into `areas` with the rest.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        var list = c.nestedUnkeyedContainer(forKey: .areas)
        for area in areas { try list.encode(area) }
        for raw in keptAreas { try list.encode(raw) }
    }
}

extension PersonalLayout {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        let byArea = try c.decodeIfPresent([String: [Readable<Placement>]].self, forKey: .placements) ?? [:]
        placements = [:]
        keptPlacements = [:]
        for (area, entries) in byArea {
            let (read, kept) = Readable.split(entries)
            placements[area] = Placement.withUniqueIDs(read)
            if !kept.isEmpty { keptPlacements[area] = kept }
        }
        let hiddenIDs = (try? c.decodeIfPresent([JSONValue].self, forKey: .hidden)) ?? []
        hidden = Set(hiddenIDs.compactMap { $0.string.flatMap(UUID.init(uuidString:)) })
        startArea = try? c.decodeIfPresent(UUID.self, forKey: .startArea)
    }

    /// Written by hand so the items this build couldn't read go back with the rest of their area's.
    /// Every stored field must be written here, as in `init(from:)`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        var byArea = c.nestedContainer(keyedBy: AnyKey.self, forKey: .placements)
        for area in Set(placements.keys).union(keptPlacements.keys) {
            var list = byArea.nestedUnkeyedContainer(forKey: AnyKey(area))
            for placement in placements[area] ?? [] { try list.encode(placement) }
            for raw in keptPlacements[area] ?? [] { try list.encode(raw) }
        }
        try c.encode(hidden, forKey: .hidden)
        try c.encodeIfPresent(startArea, forKey: .startArea)
    }
}

/// A coding key made from any text (area IDs as dictionary keys).
private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension Area {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Area"
        imageName = try? c.decodeIfPresent(String.self, forKey: .imageName)
        imageURL = try? c.decodeIfPresent(String.self, forKey: .imageURL)
        serverImage = try? c.decodeIfPresent(String.self, forKey: .serverImage)
        darkMode = (try? c.decodeIfPresent(DarkModeStyle.self, forKey: .darkMode)) ?? .dim
        stylized = (try? c.decodeIfPresent(Bool.self, forKey: .stylized)) ?? false
        // Every stored field must be read here and written in `encode(to:)` below (both by hand).
        showInfo = try? c.decodeIfPresent(Bool.self, forKey: .showInfo)
        let entries = try c.decodeIfPresent([Readable<Placement>].self, forKey: .placements) ?? []
        let (read, kept) = Readable.split(entries)
        placements = Placement.withUniqueIDs(read)
        keptPlacements = kept
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    /// Written by hand so the items this build couldn't read go back into `placements` with the rest.
    /// Every stored field must be written here, as in `init(from:)`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(imageName, forKey: .imageName)
        try c.encodeIfPresent(imageURL, forKey: .imageURL)
        try c.encodeIfPresent(serverImage, forKey: .serverImage)
        try c.encode(darkMode, forKey: .darkMode)
        try c.encode(stylized, forKey: .stylized)
        try c.encodeIfPresent(showInfo, forKey: .showInfo)
        var list = c.nestedUnkeyedContainer(forKey: .placements)
        for placement in placements { try list.encode(placement) }
        for raw in keptPlacements { try list.encode(raw) }
        try UnknownKeys.write(extra, to: encoder)
    }
}

extension Placement {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        // No kind is a device (the oldest plans). A kind this build doesn't know (from a newer build) is
        // refused, so the plan keeps the item as it came instead of rewriting it as a device.
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .device
        objectId = try c.decode(Int.self, forKey: .objectId)
        x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? 0.5
        y = (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? 0.5
        let icon = (try? c.decodeIfPresent(String.self, forKey: .style)) ?? DeviceStyle.auto.rawValue
        style = DeviceStyle(rawValue: icon) ?? .auto
        unknownStyle = DeviceStyle(rawValue: icon) == nil && !icon.isEmpty ? icon : nil
        invert = (try? c.decodeIfPresent(Bool.self, forKey: .invert)) ?? false
        label = try? c.decodeIfPresent(String.self, forKey: .label)
        controlledBy = try? c.decodeIfPresent(Int.self, forKey: .controlledBy)
        lightDevice = try? c.decodeIfPresent(Int.self, forKey: .lightDevice)
        treeSize = (try? c.decodeIfPresent(TreeSize.self, forKey: .treeSize)) ?? .medium
        treeLights = (try? c.decodeIfPresent(TreeLights.self, forKey: .treeLights)) ?? .colour
        textSize = (try? c.decodeIfPresent(TextSize.self, forKey: .textSize)) ?? .medium
        // Every stored field must be read here: this decoder is written by hand, so a field left out is
        // silently dropped when a plan is read back (string lights lost their far end and shade groups
        // their line and shades that way: right on the device that drew them, wrong everywhere else).
        endX = try? c.decodeIfPresent(Double.self, forKey: .endX)
        endY = try? c.decodeIfPresent(Double.self, forKey: .endY)
        shades = try? c.decodeIfPresent([Int].self, forKey: .shades)
        path = try? c.decodeIfPresent([[Double]].self, forKey: .path)
        confirm = try? c.decodeIfPresent(Bool.self, forKey: .confirm)
        stateImages = (try? c.decodeIfPresent(StateImageSet.self, forKey: .stateImages)).flatMap { $0.isEmpty ? nil : $0 }
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
        // Positions are held to the plan (0 to 1): a damaged position such as 1e300 crashed or hung the
        // app when the item was drawn (16 November 2026).
        self = sanitized
    }

    /// Written by hand to add `extra`; the other keys are written exactly as the synthesized encoder did
    /// (optionals left out when nil). Every stored field must be written here, as in `init(from:)`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(objectId, forKey: .objectId)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(storedStyle, forKey: .style)
        try c.encode(invert, forKey: .invert)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(controlledBy, forKey: .controlledBy)
        try c.encodeIfPresent(lightDevice, forKey: .lightDevice)
        try c.encode(treeSize, forKey: .treeSize)
        try c.encode(treeLights, forKey: .treeLights)
        try c.encode(textSize, forKey: .textSize)
        try c.encodeIfPresent(endX, forKey: .endX)
        try c.encodeIfPresent(endY, forKey: .endY)
        try c.encodeIfPresent(shades, forKey: .shades)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(confirm, forKey: .confirm)
        try c.encodeIfPresent(stateImages, forKey: .stateImages)
        try UnknownKeys.write(extra, to: encoder)
    }

    /// This item with every position held to the plan (0 to 1), NaN and infinity replaced, and path points
    /// that aren't an x and a y dropped. Used when reading a plan and for every change made on this device
    /// (a drag through a tilted view could in theory give NaN, which would also make the plan impossible
    /// to save, since JSON has no NaN).
    public var sanitized: Placement {
        var copy = self
        copy.x = x.unitClamped()
        copy.y = y.unitClamped()
        copy.endX = endX.flatMap { $0.isFinite ? $0.unitClamped() : nil }
        copy.endY = endY.flatMap { $0.isFinite ? $0.unitClamped() : nil }
        copy.path = path?.compactMap { point in
            guard point.count == 2, point[0].isFinite, point[1].isFinite else { return nil }
            return [point[0].unitClamped(), point[1].unitClamped()]
        }
        return copy
    }

    /// Two items with one ID would be confused for each other (moved, edited or hidden together): any
    /// repeat gets a new ID.
    public static func withUniqueIDs(_ placements: [Placement]) -> [Placement] {
        var seen = Set<UUID>()
        return placements.map { placement in
            var placement = placement
            if !seen.insert(placement.id).inserted { placement.id = UUID(); seen.insert(placement.id) }
            return placement
        }
    }
}
