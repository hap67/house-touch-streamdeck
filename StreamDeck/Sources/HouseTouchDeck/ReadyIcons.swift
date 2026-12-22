import IndigoHomeCore

/// The short list behind "Icon" in the panel: a few pictures in plain words, to fit what the key is about. Each is an
/// icon of the library and is stored like any other; "Automatic" comes before them and the whole library after.
enum ReadyIcons {
    struct Ready: Equatable, Sendable {
        /// The library's name (the off shape), which is what a key keeps.
        let icon: String
        let words: String
    }

    static let power = list(["lamp.table": "Lamp", "lamp.ceiling": "Ceiling Light", "ih.light.shelf": "Cabinet or Shelf Lights", "ih.light.string": "String Lights", "ih.light.porch": "Porch Light",
                             "ih.tree.medium": "Christmas Tree", "poweroutlet.type.b": "Outlet", "lightswitch.off": "Switch", "fan": "Fan", "heater.vertical": "Heater", "roller.shade.closed": "Shade", "tv": "TV"])
    static let shade = list(["roller.shade.closed": "Shade", "blinds.horizontal.closed": "Blinds", "curtains.closed": "Curtains", "window.vertical.closed": "Window"])
    static let door = list(["door.left.hand.closed": "Door", "door.garage.closed": "Garage Door", "lock.fill": "Lock", "window.vertical.closed": "Window", "key": "Key"])
    static let sensor = list(["thermometer.medium": "Temperature", "humidity": "Humidity", "bolt": "Power", "battery.25percent": "Battery", "figure.stand": "Motion", "door.left.hand.closed": "Door",
                              "window.vertical.closed": "Window", "drop": "Water", "smoke": "Smoke", "bell": "Alarm"])
    static let group = list(["roller.shade.closed": "Shades", "lightbulb.2": "Lights", "ih.light.shelf": "Cabinet or Shelf Lights", "ih.tree.medium": "Christmas Tree", "tv": "TV", "popcorn": "Movie",
                             "sunrise": "Morning", "moon.stars": "Night", "bed.double": "Bedtime", "house": "Home", "car": "Away", "power": "Everything Off"])
    static let variable = list(["roller.shade.closed": "Shades", "lightbulb": "Light", "lightswitch.off": "Switch", "house": "Home", "car": "Away", "moon.stars": "Night", "person.2": "Guests", "calendar": "Calendar",
                                "gift": "Holiday", "bell": "Alarm"])

    /// What fits this key. A picture only: nothing else asks.
    @MainActor
    static func fitting(_ settings: KeySettings, _ devices: [DeviceFacts]?, isReading: Bool) -> [Ready] {
        switch settings.what {
        case .group: return group
        case .variable: return variable
        case .device:
            if isReading { return sensor }
            switch devices?.first?.style.semantics {
            case .position: return shade
            case .openAlert, .lock: return door
            case .power, .info, nil: return power
            }
        }
    }

    /// Plain words for an icon on any key's button.
    static let words: [String: String] = Dictionary([power, shade, door, sensor, group, variable].joined().map { ($0.icon, $0.words) }, uniquingKeysWith: { first, _ in first })

    private static func list(_ icons: KeyValuePairs<String, String>) -> [Ready] { icons.map { Ready(icon: $0.key, words: $0.value) } }
}
