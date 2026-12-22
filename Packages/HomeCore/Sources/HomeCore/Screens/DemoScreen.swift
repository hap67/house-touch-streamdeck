import Foundation

extension ScreenStore {
    /// Raised whenever the example dashboard below changes. The demo's dashboards live in their own folder
    /// ("Screens Demo") and were only made when it was empty, so a device kept whatever an older build had
    /// written there (the 13-inch iPad simulator still showed a "Rooms" heading, polish batch 4, 17 November
    /// 2026). An older revision is thrown away and the example made again. 3: the two remotes by room. 4: Climate, the thermostat tile in each size. 8: On / Off widgets at five sizes on Sensors.
    /// 5: Sensors, the Gauge and Bar widgets in several sizes, two of them past a mark.
    /// 6: the two color lights on Evening. 7: graphs of humidity, power, a shade's level, a battery and a
    /// variable on Sensors. 9: Climate, a thermostat with its mode buttons hidden ("Simple").
    private static let demoScreenRevision = 9
    private static let demoScreenRevisionKey = "demoScreenRevision"

    /// The demo house (`-IndigoHomeDemo`) gets an example screen, "Evening", when it has none.
    /// Never used with a real house (its store is the demo's own, `isDemo`). `-IndigoHomeResetDemoScreens`
    /// throws the demo's screens away first.
    public func installDemo(from indigo: IndigoStore) {
        guard indigo.isDemo, isDemo else { return }
        // Images for many states have their own demo dashboard (DemoStateImages.swift), added last.
        defer { installDemoStateImages(from: indigo) }
        let defaults = UserDefaults.standard
        if ProcessInfo.processInfo.arguments.contains("-IndigoHomeResetDemoScreens")
            || defaults.integer(forKey: Self.demoScreenRevisionKey) < Self.demoScreenRevision {
            for screen in screens { delete(screen.id) }
            defaults.set(Self.demoScreenRevision, forKey: Self.demoScreenRevisionKey)
        }
        guard screens.isEmpty else { return }

        func device(_ name: String) -> JSONValue? {
            indigo.devices.values.first { $0.name == name }.map { .number(Double($0.id)) }
        }
        func action(_ name: String) -> JSONValue? {
            indigo.actionGroups.values.first { $0.name == name }.map { .number(Double($0.id)) }
        }
        func room(_ name: String) -> JSONValue? {
            indigo.deviceFolders.first { $0.value == name }.map { .number(Double($0.key)) }
        }
        var widgets: [ScreenWidget] = []
        func put(_ type: String, _ target: JSONValue? = nil, _ x: Int, _ y: Int, _ w: Int, _ h: Int,
                 label: String? = nil, settings: [String: JSONValue] = [:]) {
            widgets.append(ScreenWidget(type: type, target: target, x: x, y: y, w: w, h: h, label: label, settings: settings))
        }

        put("clock", nil, 0, 0, 3, 2)
        put("device", device("Main Hall Thermostat"), 3, 0, 2, 2, label: "Thermostat")
        put("alerts", nil, 5, 0, 4, 2)
        put("device", device("Two-Car Garage Door"), 9, 0, 3, 1, settings: ["style": .string("garage")])
        put("device", device("Front Door Lock"), 9, 1, 3, 1, settings: ["style": .string("lock")])

        put("text", nil, 0, 2, 8, 1, label: "Lights and scenes")
        // Color lights: the dot beside the icon shows the light's color.
        put("device", device("Study Hue Bulb"), 8, 2, 2, 1, label: "Hue Bulb")
        put("device", device("Master Bedroom Reading Lamp"), 10, 2, 2, 1, label: "Reading Lamp")
        put("device", device("Great Room Cans"), 0, 3, 2, 2)
        put("device", device("Kitchen Cans"), 2, 3, 2, 2)
        put("device", device("Great Room Lamps"), 4, 3, 2, 1)
        put("device", device("Front Porch Lights"), 6, 3, 2, 1)
        put("device", device("Kitchen Island Pendants"), 4, 4, 2, 1, label: "Island Pendants")
        put("device", device("Study Outlet - East wall {White Tree}"), 6, 4, 2, 1, label: "White Tree")
        put("action", action("Movie"), 8, 3, 2, 1)
        put("action", action("Goodnight"), 10, 3, 2, 1)
        put("action", action("All Lights Off"), 8, 4, 2, 1)
        put("action", action("Close Shades"), 10, 4, 2, 1)

        put("group", nil, 0, 5, 6, 3, label: "Shades")
        put("text", nil, 6, 5, 6, 1, label: "Around the House")
        put("shade", device("Great Room Shade Left"), 0, 6, 2, 2, label: "Great Room Left")
        put("shade", device("Kitchen Shade"), 2, 6, 2, 2)
        put("shadeSet", nil, 4, 6, 2, 2, label: "Great Room and Kitchen",
            settings: ["shades": .array([device("Great Room Shade Left"), device("Kitchen Shade")].compactMap { $0 })])
        put("room", room("Great Room"), 6, 6, 2, 1)
        put("room", room("Kitchen"), 8, 6, 2, 1)
        put("room", room("Master Bedroom"), 10, 6, 2, 1)
        put("variable", indigo.variable(named: "house_mode").map { .number(Double($0.id)) }, 6, 7, 2, 1, label: "House mode")
        put("device", device("Study Temperature"), 8, 7, 2, 1, label: "Study")
        put("device", device("Great Room Motion"), 10, 7, 1, 1, label: "Motion", settings: ["style": .string("motion")])
        put("device", device("Kitchen Sink Leak Sensor"), 11, 7, 1, 1, label: "Sink Leak")

        put("text", nil, 0, 8, 12, 1, label: "House")
        put("log", nil, 0, 9, 4, 2)
        put("graph", device("Study Temperature"), 4, 9, 4, 2, label: "Study, 24 hours")
        put("device", device("Great Room Fan"), 8, 9, 2, 2)
        put("device", device("Two-Car Garage Lights"), 10, 9, 1, 1, label: "Garage")
        put("device", device("Back Porch Lamp"), 11, 9, 1, 1, label: "Porch Lamp")
        put("shade", device("Back Porch Shade"), 10, 10, 1, 1, label: "Porch")
        put("device", device("Master Bedroom Patio Door Lock"), 11, 10, 1, 1, label: "Patio", settings: ["style": .string("lock")])

        var evening = ScreenDocument(name: "Evening", symbol: "moon.stars")
        evening.widgets = widgets
        save(evening)

        installDemoRemotes(device: device, room: room)

        // Climate (revision 4): the thermostat widget at 2 x 1, 2 x 2 and 3 x 2, and the heat-only one.
        var climate = ScreenDocument(name: "Climate", symbol: "thermometer.medium")
        climate.widgets = [
            ScreenWidget(type: "text", target: nil, x: 0, y: 0, w: 12, h: 1, label: "Thermostats", settings: [:]),
            ScreenWidget(type: "device", target: device("Main Hall Thermostat"), x: 0, y: 1, w: 3, h: 2, label: "Main Hall", settings: [:]),
            ScreenWidget(type: "device", target: device("Main Hall Thermostat"), x: 3, y: 1, w: 2, h: 2, label: "Main Hall", settings: [:]),
            ScreenWidget(type: "device", target: device("Main Hall Thermostat"), x: 5, y: 1, w: 2, h: 1, label: "Main Hall", settings: [:]),
            ScreenWidget(type: "device", target: device("Basement Heat"), x: 5, y: 2, w: 2, h: 1, settings: [:]),
            ScreenWidget(type: "device", target: device("Basement Heat"), x: 7, y: 1, w: 2, h: 2, settings: [:]),
            ScreenWidget(type: "device", target: device("Basement Heat"), x: 9, y: 1, w: 3, h: 2, settings: [:]),
            // Revision 8: a thermostat one row tall and 3 wide (with − / +), and A/V at 2 x 2 and 4 x 1 (with volume).
            ScreenWidget(type: "device", target: device("Main Hall Thermostat"), x: 0, y: 3, w: 3, h: 1, label: "Main Hall", settings: [:]),
            ScreenWidget(type: "av", target: device("Great Room Receiver"), x: 3, y: 3, w: 2, h: 2, settings: [:]),
            ScreenWidget(type: "av", target: device("Great Room Receiver"), x: 5, y: 3, w: 4, h: 1, settings: [:]),
            // Revision 9: the same 3 x 2 thermostat with its mode buttons hidden, beside nothing else.
            ScreenWidget(type: "device", target: device("Main Hall Thermostat"), x: 9, y: 3, w: 3, h: 2, label: "Simple",
                         settings: [ThermostatModeButtons.key: .string(ThermostatModeButtons.hide)]),
        ]
        save(climate)

        // Sensors (revision 5): gauges and bars. The study's temperature is past its high mark of 72 and
        // the leak sensor's battery (12%) is under the battery's low mark of 20, so both show the warning.
        let study = device("Study Temperature"), humidity = device("Study Humidity")
        let leak = device("Kitchen Sink Leak Sensor"), fridge = device("Kitchen Fridge Plug")
        var sensors = ScreenDocument(name: "Sensors", symbol: "gauge.with.dots.needle.33percent")
        sensors.widgets = [
            ScreenWidget(type: "text", target: nil, x: 0, y: 0, w: 12, h: 1, label: "Gauges", settings: [:]),
            ScreenWidget(type: "gauge", target: study, x: 0, y: 1, w: 2, h: 2, label: "Study",
                         settings: ["lowMark": .string("62"), "highMark": .string("72")]),
            ScreenWidget(type: "gauge", target: humidity, x: 2, y: 1, w: 2, h: 2,
                         settings: ["lowMark": .string("30"), "highMark": .string("60")]),
            ScreenWidget(type: "gauge", target: device("Main Hall Thermostat"), x: 4, y: 1, w: 2, h: 2, label: "Main Hall",
                         settings: ["value": .string("temperature")]),
            ScreenWidget(type: "gauge", target: fridge, x: 6, y: 1, w: 3, h: 3, label: "Fridge",
                         settings: ["top": .string("500"), "highMark": .string("400"), "decimals": .string("0")]),
            ScreenWidget(type: "gauge", target: leak, x: 9, y: 1, w: 3, h: 1, label: "Sink Leak battery",
                         settings: ["value": .string("battery")]),
            ScreenWidget(type: "bar", target: leak, x: 9, y: 2, w: 3, h: 1, label: "Sink Leak battery",
                         settings: ["value": .string("battery")]),
            ScreenWidget(type: "text", target: nil, x: 0, y: 4, w: 12, h: 1, label: "Bars", settings: [:]),
            ScreenWidget(type: "bar", target: study, x: 0, y: 5, w: 3, h: 1, label: "Study",
                         settings: ["lowMark": .string("62"), "highMark": .string("72")]),
            ScreenWidget(type: "bar", target: humidity, x: 3, y: 5, w: 2, h: 1, label: "Humidity",
                         settings: ["lowMark": .string("30"), "highMark": .string("60")]),
            ScreenWidget(type: "bar", target: fridge, x: 5, y: 5, w: 3, h: 2, label: "Fridge power",
                         settings: ["top": .string("500"), "highMark": .string("400")]),
            ScreenWidget(type: "bar", target: device("Great Room Motion"), x: 0, y: 6, w: 3, h: 1, label: "Motion battery",
                         settings: ["value": .string("battery")]),
            ScreenWidget(type: "bar", target: humidity, x: 8, y: 5, w: 2, h: 3, label: "Study humidity",
                         settings: ["lowMark": .string("30"), "highMark": .string("60")]),
            ScreenWidget(type: "bar", target: leak, x: 10, y: 5, w: 2, h: 3, label: "Sink Leak",
                         settings: ["value": .string("battery")]),
            // Graphs of the readings besides a sensor's own (revision 7): the demo makes up their history.
            ScreenWidget(type: "text", target: nil, x: 0, y: 8, w: 12, h: 1, label: "Graphs", settings: [:]),
            ScreenWidget(type: "graph", target: device("Main Hall Thermostat"), x: 0, y: 9, w: 4, h: 2,
                         label: "Main Hall humidity", settings: ["reading": .string("humidity")]),
            ScreenWidget(type: "graph", target: fridge, x: 4, y: 9, w: 4, h: 2, label: "Fridge power",
                         settings: ["reading": .string("power"), "zero": .bool(true)]),
            ScreenWidget(type: "graph", target: device("Great Room Shade Left"), x: 8, y: 9, w: 4, h: 2,
                         label: "Great Room shade", settings: ["reading": .string("level"), "hours": .string("72")]),
            ScreenWidget(type: "graph", target: leak, x: 0, y: 11, w: 4, h: 2, label: "Sink Leak battery",
                         settings: ["reading": .string("battery"), "hours": .string("720")]),
            ScreenWidget(type: "graph", target: indigo.variable(named: "outdoor_temperature").map { .number(Double($0.id)) },
                         x: 4, y: 11, w: 4, h: 2, label: "Outdoor temperature", settings: ["reading": .string("var")]),
        ]
        // On / Off at each size (revision 8, owner 29 November 2026: the buttons showed only on big ones).
        let shadesOnOff: [String: JSONValue] = [
            "on": .string("2000"), "off": .string("2001"), "onLabel": .string("Open"), "offLabel": .string("Close"),
            "devices": .array([device("Great Room Shade Left"), device("Back Porch Shade")].compactMap { $0 })]
        // At the top, where they're seen first; everything else moves down three rows.
        sensors.widgets = sensors.widgets.map { var moved = $0; moved.y += 3; return moved }
        sensors.widgets += [
            ScreenWidget(type: "text", target: nil, x: 0, y: 0, w: 12, h: 1, label: "On / Off", settings: [:]),
            ScreenWidget(type: "onOff", target: nil, x: 0, y: 1, w: 1, h: 1, label: "Shades", settings: shadesOnOff),
            ScreenWidget(type: "onOff", target: nil, x: 1, y: 1, w: 2, h: 1, label: "Shades", settings: shadesOnOff),
            ScreenWidget(type: "onOff", target: nil, x: 3, y: 1, w: 1, h: 2, label: "Shades", settings: shadesOnOff),
            ScreenWidget(type: "onOff", target: nil, x: 4, y: 1, w: 3, h: 1, label: "Shades", settings: shadesOnOff),
            ScreenWidget(type: "onOff", target: nil, x: 7, y: 1, w: 2, h: 2, label: "Shades", settings: shadesOnOff),
            // Shades by variable at 2 x 1 and 1 x 2, with their buttons.
            ScreenWidget(type: "shadeGroup", target: indigo.variable(named: "shade_desired_state").map { .number(Double($0.id)) },
                         x: 9, y: 1, w: 2, h: 1, label: "Shades", settings: [:]),
            ScreenWidget(type: "shadeGroup", target: indigo.variable(named: "shade_desired_state").map { .number(Double($0.id)) },
                         x: 11, y: 1, w: 1, h: 2, label: "Shades", settings: [:]),
        ]
        save(sensors)
    }

    /// Two remote dashboards by room (revision 3): the Great Room's, which names the Kitchen too (one
    /// zone, two rooms), and the Master Bedroom's. Each has its Remote Buttons, a Device Remote button for
    /// each device's full remote, Back and Home, and a link to the other remote.
    private func installDemoRemotes(device: (String) -> JSONValue?, room: (String) -> JSONValue?) {
        func key(_ type: String, _ target: JSONValue?, _ x: Int, _ y: Int, _ w: Int = 1, _ h: Int = 1,
                 label: String? = nil, command: String? = nil) -> ScreenWidget {
            ScreenWidget(type: type, target: target, x: x, y: y, w: w, h: h, label: label,
                         settings: command.map { ["command": .string($0)] } ?? [:])
        }
        func remote(_ name: String, _ symbol: String) -> ScreenDocument {
            var screen = ScreenDocument(name: name, symbol: symbol)
            screen.remote = true
            screen.showInfo = nil
            screen.columns = 9
            return screen
        }
        var great = remote("Great Room A/V", "av.remote")
        var bedroom = remote("Bedroom TV", "tv")
        great.rooms = [room("Great Room"), room("Kitchen")].compactMap { $0?.int }
        great.system = SystemStore.demoTVSystem
        bedroom.rooms = [room("Master Bedroom")].compactMap { $0?.int }

        let receiver = device("Great Room Receiver"), appleTV = device("Office Apple TV"), tv = device("Office TV")
        great.widgets = [
            key("navBack", nil, 0, 0, 2),
            key("text", nil, 2, 0, 5, label: "Great Room and Kitchen"),
            key("navHome", nil, 7, 0, 2),
            // Receiver: power, inputs, volume.
            key("remoteButton", receiver, 0, 1, command: "power"),
            key("remoteButton", receiver, 1, 1, command: "input:MPLAY"),
            key("remoteButton", receiver, 2, 1, command: "input:SAT/CBL"),
            key("remoteButton", receiver, 0, 2, command: "volumeDown"),
            key("remoteButton", receiver, 1, 2, command: "mute"),
            key("remoteButton", receiver, 2, 2, command: "volumeUp"),
            // Apple TV: the D-pad, with Back and Play / Pause.
            key("remoteButton", appleTV, 5, 1, command: "send:UP"),
            key("remoteButton", appleTV, 4, 2, command: "send:LEFT"),
            key("remoteButton", appleTV, 5, 2, command: "send:SELECT"),
            key("remoteButton", appleTV, 6, 2, command: "send:RIGHT"),
            key("remoteButton", appleTV, 5, 3, command: "send:DOWN"),
            key("remoteButton", appleTV, 4, 3, command: "send:MENU"),
            key("remoteButton", appleTV, 6, 3, command: "send:PLAY_PAUSE"),
            key("remoteButton", tv, 8, 1, command: "power"),
            key("remoteButton", tv, 8, 2, command: "screen"),
            // The full remotes, for when something isn't working.
            key("text", nil, 0, 4, 9, label: "Device remotes"),
            key("deviceRemote", receiver, 0, 5, 3, label: "Receiver"),
            key("deviceRemote", appleTV, 3, 5, 3, label: "Apple TV"),
            key("deviceRemote", tv, 6, 5, 3, label: "TV"),
            key("screen", .string(bedroom.id.uuidString), 0, 6, 3),
        ]

        let bedroomTV = device("Master Bedroom TV")
        bedroom.widgets = [
            key("navBack", nil, 0, 0, 2),
            key("text", nil, 2, 0, 5, label: "Master Bedroom"),
            key("navHome", nil, 7, 0, 2),
            key("remoteButton", bedroomTV, 0, 1, command: "send:Power On"),
            key("remoteButton", bedroomTV, 1, 1, command: "send:Power Off"),
            key("remoteButton", bedroomTV, 3, 1, command: "send:HDMI 1"),
            key("remoteButton", bedroomTV, 4, 1, command: "send:HDMI 2"),
            key("remoteButton", bedroomTV, 6, 1, command: "send:Volume Down"),
            key("remoteButton", bedroomTV, 7, 1, command: "send:Mute"),
            key("remoteButton", bedroomTV, 8, 1, command: "send:Volume Up"),
            key("deviceRemote", bedroomTV, 0, 2, 3, label: "TV"),
            key("screen", .string(great.id.uuidString), 3, 2, 3),
        ]
        save(great)
        save(bedroom)

        // The two A/V systems in the Great Room (18 November 2026), each with the remote Create System
        // makes: getting around, and a System Remote that follows what is on.
        func systemRemote(_ name: String, _ system: String) -> ScreenDocument {
            var screen = remote(name, "av.remote")
            screen.system = system
            screen.widgets = [
                key("navBack", nil, 0, 0, 2),
                key("text", nil, 2, 0, 5, label: name),
                key("navHome", nil, 7, 0, 2),
                ScreenWidget(type: "systemRemote", target: nil, x: 0, y: 1, w: 9, h: 9,
                             settings: ["system": .string(system)]),
            ]
            return screen
        }
        save(systemRemote("Great Room TV", SystemStore.demoTVSystem))
        save(systemRemote("Great Room Projector", SystemStore.demoProjectorSystem))
    }
}
