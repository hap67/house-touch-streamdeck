import Foundation

extension LayoutStore {
    /// Raised whenever the demo plan below changes, so a demo plan saved by an older build is replaced.
    private static let demoPlanRevision = 4     // 3: the Study's color bulb. 4: state images
    private static let demoPlanRevisionKey = "demoPlanRevision"

    /// The demo house (`-IndigoHomeDemo`) gets one plan, "Sample Floor", drawn on the bundled
    /// `Sample Floor.png`, with a handful of its devices placed: floorplans are the app's headline feature,
    /// and a tester never saw one (polish audit 3.2, 17 November 2026).
    ///
    /// Only ever used on the demo house's own store (`LayoutStore(demo: true)`), which reads and writes its
    /// own file and nothing else: never the real house's cached plan, never Indigo's variables, never the
    /// plugin. Edits a tester makes are kept in that file until the demo plan itself changes
    /// (`demoPlanRevision`), or `-IndigoHomeResetDemoPlan` is given.
    public func installDemo(from indigo: IndigoStore) {
        guard isDemo, indigo.isDemo else { return }
        let defaults = UserDefaults.standard
        let reset = ProcessInfo.processInfo.arguments.contains("-IndigoHomeResetDemoPlan")
        guard reset || layout.areas.isEmpty || defaults.integer(forKey: Self.demoPlanRevisionKey) < Self.demoPlanRevision
        else { return }

        func device(_ name: String) -> Int? { indigo.devices.values.first { $0.name == name }?.id }
        func action(_ name: String) -> Int? { indigo.actionGroups.values.first { $0.name == name }?.id }
        var items: [Placement] = []
        func put(_ name: String, _ x: Double, _ y: Double, _ style: DeviceStyle = .auto, label: String? = nil) {
            guard let id = device(name) else { return }
            items.append(Placement(kind: .device, objectId: id, x: x, y: y, style: style, label: label))
        }

        // The drawing's rooms, as fractions of its 1600 x 1100 points: Living Room (the demo's Great Room)
        // top left, Kitchen below it, Office (Study) and Hall in the middle, Bedroom and Garage at the right.
        put("Great Room Cans", 0.17, 0.17, .can, label: "Cans")
        put("Great Room Lamps", 0.32, 0.40, .lamp, label: "Lamps")
        put("Great Room Fan", 0.12, 0.38, .fan, label: "Fan")
        put("Great Room Motion", 0.39, 0.12, .motion, label: "Motion")
        put("Kitchen Cans", 0.14, 0.63, .can, label: "Cans")
        put("Kitchen Island Pendants", 0.30, 0.82, .light, label: "Island")
        put("Kitchen Shade", 0.06, 0.74, .shade, label: "Shade")
        put("Kitchen Sink Leak Sensor", 0.13, 0.85, .water, label: "Sink Leak")
        put("Study Outlet - East wall {White Tree}", 0.64, 0.36, .tree, label: "White Tree")
        put("Study Temperature", 0.48, 0.12, .temperature, label: "Study")
        put("Study Hue Bulb", 0.54, 0.31, .lamp, label: "Hue Bulb")
        put("Main Hall Thermostat", 0.62, 0.54, label: "Thermostat")
        put("Basement Heat", 0.80, 0.52, label: "Basement Heat")
        put("Front Door Lock", 0.44, 0.565, .lock, label: "Front Door")
        put("Master Bedroom Lamps", 0.76, 0.14, .lamp, label: "Lamps")
        put("Master Bedroom Patio Door Lock", 0.955, 0.42, .lock, label: "Patio Door")
        put("Two-Car Garage Door", 0.83, 0.935, .garage, label: "Garage Door")
        put("Two-Car Garage Lights", 0.76, 0.75, .light, label: "Lights")
        // Images for many states: the cans and the island in five steps, both thermostats by what they do.
        for index in items.indices {
            let name = indigo.devices[items[index].objectId]?.name ?? ""
            if ["Great Room Cans", "Kitchen Island Pendants", "Kitchen Cans"].contains(name) {
                items[index].stateImages = DemoStateImages.dimmer
            }
            if ["Main Hall Thermostat", "Basement Heat"].contains(name) {
                items[index].stateImages = DemoStateImages.thermostat
            }
        }
        if let goodnight = action("Goodnight") {
            items.append(Placement(kind: .actionGroup, objectId: goodnight, x: 0.535, y: 0.66))
        }
        // The Great Room's two shades as one line along the Living Room's top wall.
        let shades = [device("Great Room Shade Left"), device("Great Room Shade Right")].compactMap { $0 }
        if shades.count == 2 {
            var run = Placement(kind: .shadeGroup, objectId: 0, x: 0.10, y: 0.06, label: "Great Room Shades")
            run.shades = shades
            run.path = [[0.10, 0.06], [0.38, 0.06]]
            items.append(run)
        }

        var area = Area(name: "Sample Floor", imageName: "Sample Floor.png", darkMode: .invert, showInfo: true)
        area.placements = items
        layout = FloorplanLayout(areas: [area])
        saveDemo()
        defaults.set(Self.demoPlanRevision, forKey: Self.demoPlanRevisionKey)
    }
}
