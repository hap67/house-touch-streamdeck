import Foundation

/// The demo house's examples of images for many states (`-IndigoHomeDemo`): a dimmer in five steps and a
/// thermostat by what it is doing, used on the demo plan and on the "State Images" demo dashboard.
public enum DemoStateImages {
    /// A dimmer: off, then four quarters, the bulb brighter in each.
    public static let dimmer = StateImageSet(rules: [
        StateImageRule(state: "brightness", test: .range, from: 0, to: 0,
                       look: StateImageLook(symbol: "lightbulb", tint: .gray), name: "Off"),
        StateImageRule(state: "brightness", test: .range, from: 1, to: 25,
                       look: StateImageLook(symbol: "lightbulb.fill", tint: .yellow, opacity: 0.35)),
        StateImageRule(state: "brightness", test: .range, from: 26, to: 50,
                       look: StateImageLook(symbol: "lightbulb.fill", tint: .yellow, opacity: 0.6)),
        StateImageRule(state: "brightness", test: .range, from: 51, to: 75,
                       look: StateImageLook(symbol: "lightbulb.fill", tint: .yellow, opacity: 0.85)),
        StateImageRule(state: "brightness", test: .range, from: 76, to: 100,
                       look: StateImageLook(symbol: "lightbulb.max.fill", tint: .yellow)),
    ])

    /// A thermostat by what its equipment is doing, with a thermometer when it says nothing known.
    public static let thermostat = StateImageSet(rules: [
        StateImageRule(state: "hvacActivity", test: .equals, text: "Heating",
                       look: StateImageLook(symbol: "heater.vertical.fill", tint: .orange)),
        StateImageRule(state: "hvacActivity", test: .equals, text: "Cooling",
                       look: StateImageLook(symbol: "air.conditioner.horizontal.fill", tint: .blue)),
        StateImageRule(state: "hvacActivity", test: .equals, text: "Fan only",
                       look: StateImageLook(symbol: "fan.fill", tint: .blue)),
        StateImageRule(state: "hvacActivity", test: .equals, text: "Idle",
                       look: StateImageLook(symbol: "moon.zzz.fill", tint: .gray)),
        StateImageRule(state: "hvacActivity", test: .equals, text: "Off",
                       look: StateImageLook(symbol: "power", tint: .gray)),
    ], otherwise: StateImageLook(symbol: "thermometer.medium", tint: .gray))

    /// Make Steps' own result: 0 to 100 in 5s, one bulb getting brighter (20 rules).
    public static var twentySteps: StateImageSet {
        StateImageSet(rules: StateImageSet.steps(state: "brightness", from: 0, to: 100, step: 5) { i, n in
            StateImageLook(symbol: "lightbulb.fill", tint: .yellow, opacity: 0.2 + 0.8 * Double(i) / Double(n - 1))
        } ?? [])
    }
}

extension ScreenStore {
    /// The "State Images" demo dashboard's fixed ID, so it is replaced rather than repeated.
    private static let demoStateImagesID = UUID(uuidString: "5A7E1A6E-0000-4000-8000-000000000015")!
    /// Raised whenever the dashboard below changes.
    private static let demoStateImagesRevision = 1
    private static let demoStateImagesKey = "demoStateImagesRevision"

    /// Adds the "State Images" dashboard to the demo house: dimmers at different levels and both thermostats,
    /// each showing the image its rule picks, and one with Make Steps' twenty steps. Kept apart from the
    /// other demo dashboards (its own revision), and made again whenever it is missing.
    func installDemoStateImages(from indigo: IndigoStore) {
        guard indigo.isDemo, isDemo else { return }
        let defaults = UserDefaults.standard
        let current = defaults.integer(forKey: Self.demoStateImagesKey) >= Self.demoStateImagesRevision
        guard !current || !screens.contains(where: { $0.id == Self.demoStateImagesID }) else { return }

        func device(_ name: String) -> JSONValue? {
            indigo.devices.values.first { $0.name == name }.map { .number(Double($0.id)) }
        }
        func widget(_ name: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, label: String, _ set: StateImageSet) -> ScreenWidget {
            ScreenWidget(type: "device", target: device(name), x: x, y: y, w: w, h: h, label: label,
                         settings: [StateImagesKey.widget: set.json, "slider": .bool(false)])
        }
        var screen = ScreenDocument(name: "State Images", symbol: "photo.stack")
        screen.id = Self.demoStateImagesID
        screen.widgets = [
            ScreenWidget(type: "text", x: 0, y: 0, w: 12, h: 1, label: "A dimmer in five steps: off, 1 to 25, 26 to 50, 51 to 75, 76 to 100"),
            widget("Great Room Lamps", 0, 1, 2, 2, label: "Lamps (0)", DemoStateImages.dimmer),
            widget("Kitchen Island Pendants", 2, 1, 2, 2, label: "Island (40)", DemoStateImages.dimmer),
            widget("Great Room Cans", 4, 1, 2, 2, label: "Cans (60)", DemoStateImages.dimmer),
            widget("Kitchen Cans", 6, 1, 2, 2, label: "Kitchen (80)", DemoStateImages.dimmer),
            widget("Great Room Cans", 8, 1, 4, 2, label: "Make Steps: 20 steps of 5", DemoStateImages.twentySteps),
            ScreenWidget(type: "text", x: 0, y: 3, w: 12, h: 1, label: "Thermostats by what they are doing"),
            widget("Main Hall Thermostat", 0, 4, 3, 2, label: "Main Hall", DemoStateImages.thermostat),
            widget("Basement Heat", 3, 4, 3, 2, label: "Basement", DemoStateImages.thermostat),
            widget("Main Hall Thermostat", 6, 4, 2, 1, label: "Main Hall", DemoStateImages.thermostat),
            widget("Basement Heat", 8, 4, 2, 1, label: "Basement", DemoStateImages.thermostat),
        ]
        save(screen)
        defaults.set(Self.demoStateImagesRevision, forKey: Self.demoStateImagesKey)
    }
}
