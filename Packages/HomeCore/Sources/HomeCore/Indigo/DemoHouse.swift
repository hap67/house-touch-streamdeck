import Foundation

/// A made-up house for trying the app in the simulator (start it with `-IndigoHomeDemo`).
/// Commands only change what's on screen, as in practice mode.
@MainActor
public enum DemoHouse {
    public static func load(into indigo: IndigoStore) {
        var devices: [JSONValue] = []
        var nextID = 1000
        // Indigo 2026.1's own tags: every object carries a `tags` list (most empty), and the library has
        // one tag nothing carries, as a real one can.
        // "light" is on every light, to turn them all on or off at once; "evening" is a mix of things, some of
        // which a tag's On and Off leave out (a shade, a lock, a garage door opener, a sensor).
        let tagged: [String: [String]] = [
            "Great Room Cans": ["light", "lighting"], "Kitchen Cans": ["light", "lighting"],
            "Kitchen Island Pendants": ["light", "lighting"], "Great Room Lamps": ["light", "evening"],
            "Study Switch {Fan Light}": ["light"], "Study Hue Bulb": ["light"],
            "Master Bedroom Reading Lamp": ["light", "evening"], "Master Bedroom Lamps": ["light"],
            "Two-Car Garage Lights": ["light"],
            "Front Porch Lights": ["light", "outdoor", "lighting"], "Back Porch String Lights": ["light", "outdoor", "lighting"],
            "Front Porch String Lights": ["light", "outdoor", "lighting"], "Back Porch Lamp": ["light", "outdoor", "evening"],
            "Great Room Fan": ["evening"], "Study Outlet - East wall {White Tree}": ["evening"],
            "Great Room Shade Left": ["evening"], "Great Room Motion": ["evening"], "Workshop Opener": ["evening"],
            "Front Door Lock": ["security", "evening"], "Master Bedroom Patio Door Lock": ["security"],
            "Two-Car Garage Door": ["security"], "Great Room Receiver": ["media"], "Office TV": ["media"],
            "Office Apple TV": ["media"], "Master Bedroom TV": ["media"],
        ]
        func tags(_ name: String) -> JSONValue { .array((tagged[name] ?? []).map { .string($0) }) }
        func add(_ name: String, _ cls: String, folder: Int, on: Bool? = nil, extra: [String: JSONValue] = [:]) {
            nextID += 1
            var d: [String: JSONValue] = [
                "id": .number(Double(nextID)), "name": .string(name), "class": .string("indigo.\(cls)"),
                "folderId": .number(Double(folder)), "enabled": .bool(true), "errorState": .string(""),
                "protocol": .string("indigo.kProtocol.ZWave"), "address": .string("\(nextID - 1000)"),
                "model": .string("Demo device"), "lastChanged": .string(stamp(minutesAgo: Double((nextID * 7) % 300))),
                "lastSuccessfulComm": .string(stamp(minutesAgo: 3)), "tags": tags(name),
            ]
            if let on {
                d["onState"] = .bool(on)
                d["supportsOnState"] = .bool(true)
                d["displayStateValUi"] = .string(on ? "on" : "off")
            }
            for (key, value) in extra { d[key] = value }
            devices.append(.object(d))
        }
        let folders = [1: "Great Room", 2: "Kitchen", 3: "Study", 4: "Master Bedroom", 5: "Two-Car Garage",
                       6: "Front Porch", 7: "Back Porch", 8: "Humidity"]
        add("Great Room Cans", "DimmerDevice", folder: 1, on: true, extra: ["brightness": .number(60)])
        add("Great Room Lamps", "DimmerDevice", folder: 1, on: false, extra: ["brightness": .number(0)])
        add("Great Room Fan", "SpeedControlDevice", folder: 1, on: false, extra: ["speedLevel": .number(0)])
        add("Great Room Shade Left", "DimmerDevice", folder: 1, on: true, extra: ["brightness": .number(45)])
        add("Great Room Shade Right", "DimmerDevice", folder: 1, on: true, extra: ["brightness": .number(45)])
        add("Great Room Motion", "SensorDevice", folder: 1, on: false, extra: ["batteryLevel": .number(88)])
        add("Kitchen Cans", "DimmerDevice", folder: 2, on: true, extra: ["brightness": .number(80)])
        add("Kitchen Island Pendants", "DimmerDevice", folder: 2, on: true, extra: ["brightness": .number(40)])
        add("Kitchen Shade", "DimmerDevice", folder: 2, on: true, extra: ["brightness": .number(100)])
        add("Kitchen Sink Leak Sensor", "SensorDevice", folder: 2, on: false, extra: ["batteryLevel": .number(12)])
        add("Study Switch {Fan Light}", "DimmerDevice", folder: 3, on: true, extra: ["brightness": .number(65)])
        add("Study Switch {Fan}", "RelayDevice", folder: 3, on: false)
        add("Study Outlet - East wall {White Tree}", "RelayDevice", folder: 3, on: true)
        add("Study Shade", "DimmerDevice", folder: 3, on: true, extra: ["brightness": .number(60)])
        add("Study Temperature", "SensorDevice", folder: 3, extra: [
            "sensorValue": .number(73.7), "displayStateValUi": .string("73.7 \u{00B0}F"), "batteryLevel": .number(100)])
        // Color lights, with Indigo's own keys: an RGBW bulb (Hue-like: color, a white channel and its
        // temperature), showing purple at 70%, and a white-temperature bulb (no color) at soft white.
        add("Study Hue Bulb", "DimmerDevice", folder: 3, on: true, extra: [
            "brightness": .number(70), "supportsRGB": .bool(true), "supportsWhite": .bool(true),
            "supportsWhiteTemperature": .bool(true), "model": .string("Demo RGBW bulb"),
            "redLevel": .number(42), "greenLevel": .number(0), "blueLevel": .number(70),
            "whiteLevel": .number(0), "whiteTemperature": .number(2700),
            "pluginProps": .object(["WhiteTemperatureMin": .number(2000), "WhiteTemperatureMax": .number(6500)])])
        add("Master Bedroom Reading Lamp", "DimmerDevice", folder: 4, on: true, extra: [
            "brightness": .number(55), "supportsRGB": .bool(false), "supportsWhite": .bool(true),
            "supportsWhiteTemperature": .bool(true), "model": .string("Demo tunable white bulb"),
            "whiteLevel": .number(55), "whiteTemperature": .number(2700),
            "pluginProps": .object(["WhiteTemperatureMin": .number(2200), "WhiteTemperatureMax": .number(6500)])])
        add("Master Bedroom Lamps", "DimmerDevice", folder: 4, on: false, extra: ["brightness": .number(0)])
        add("Master Bedroom Shade", "DimmerDevice", folder: 4, on: false, extra: ["brightness": .number(0)])
        add("Master Bedroom Patio Door Lock", "RelayDevice", folder: 4, on: true)
        add("Two-Car Garage Door", "RelayDevice", folder: 5, on: true,
            extra: ["lastChanged": .string(stamp(minutesAgo: 25))])
        add("Two-Car Garage Lights", "RelayDevice", folder: 5, on: false)
        // Plugin devices whose names and models say nothing: Indigo's own subtype makes them a garage door and
        // a lock, so they ask before acting (like Virtual Garage Door's opener and SmartRent's lock).
        add("Workshop Opener", "RelayDevice", folder: 5, on: false, extra: [
            "subType": .string("GarageController"), "model": .string("Opener"),
            "pluginId": .string("com.example.virtualgaragedoor"), "deviceTypeId": .string("opener")])
        add("Side Entry", "RelayDevice", folder: 6, on: true, extra: [
            "subType": .string("Lock"), "model": .string("SmartRent device"),
            "pluginId": .string("com.example.smartrent"), "deviceTypeId": .string("lock"),
            "pluginProps": .object(["IsLockSubType": .bool(true)])])
        add("Front Porch Lights", "RelayDevice", folder: 6, on: true)
        add("Front Door Lock", "RelayDevice", folder: 6, on: true, extra: ["model": .string("Door Lock")])   // a real lock says so in its model
        add("Back Porch Lamp", "RelayDevice", folder: 7, on: false)
        add("Back Porch String Lights", "RelayDevice", folder: 7, on: true)
        add("Front Porch String Lights", "RelayDevice", folder: 6, on: false)
        // An Indigo Device Group (Virtual Devices), set to "All On" as Indigo's are by default: Indigo calls it off
        // while two of its four members are on; the app shows "2 of 4 on" (owner, 22 December 2026).
        let porchIDs = ["Front Porch Lights", "Back Porch Lamp", "Back Porch String Lights", "Front Porch String Lights"]
            .compactMap { name in devices.first { $0["name"]?.string == name }?["id"] }
        add("All Porch Lights", "RelayDevice", folder: 6, on: false, extra: [
            "pluginId": .string(IndigoDevice.groupPluginID), "deviceTypeId": .string("relayGroup"),
            "protocol": .string("indigo.kProtocol.Plugin"), "model": .string("Device Group"),
            "ownerProps": .object(["deviceList": .array(porchIDs.map { .string(String($0.int ?? 0)) }),
                                   "onOffType": .string("allOn")])])
        add("Back Porch Shade", "DimmerDevice", folder: 7, on: true, extra: ["brightness": .number(49)])
        // A metering plug, for the Gauge and Bar widgets' power reading.
        add("Kitchen Fridge Plug", "RelayDevice", folder: 2, on: true, extra: [
            "energyCurLevel": .number(142), "supportsEnergyMeterCurPower": .bool(true)])
        // A full thermostat: heat, cool, auto and off, a fan, both setpoints, humidity, a remote sensor, and
        // what its equipment is doing. `-IndigoHomeDemoThermostat auto` (or heat, cool, off) starts it in
        // that mode, for screenshots. Fields and spellings are Indigo's own (`ThermostatDevice`).
        let demoMode = ProcessInfo.processInfo.arguments.firstIndex(of: "-IndigoHomeDemoThermostat")
            .flatMap { index in ProcessInfo.processInfo.arguments.dropFirst(index + 1).first }
            .flatMap(HvacMode.init(indigo:)) ?? .heat
        var hall: JSONValue = .object([
            "temperatures": .array([.number(68), .number(66.5)]), "humidities": .array([.number(38)]),
            "temperatureSensorCount": .number(2), "humiditySensorCount": .number(1),
            "heatSetpoint": .number(70), "coolSetpoint": .number(76),
            "hvacMode": .string(demoMode.indigoValue), "fanMode": .string("indigo.kFanMode.Auto"),
            "heatIsOn": .bool(false), "coolIsOn": .bool(false), "fanIsOn": .bool(false),
            "supportsHeatSetpoint": .bool(true), "supportsCoolSetpoint": .bool(true),
            "supportsHvacOperationMode": .bool(true), "supportsHvacFanMode": .bool(true),
            "displayStateValUi": .string("68 \u{00B0}F"), "model": .string("Demo Z-Wave thermostat"),
            "states": .object(["hvacHeaterIsOn": .bool(false), "hvacCoolerIsOn": .bool(false),
                               "hvacFanIsOn": .bool(false), "temperatureInput1.ui": .string("68.0 \u{00B0}F")]),
        ])
        if demoMode == .cool { hall["temperatures"] = .array([.number(78), .number(77)]) }
        ThermostatPractice.settle(&hall)
        add("Main Hall Thermostat", "ThermostatDevice", folder: 0, extra: hall.object ?? [:])
        // A heat-only one, as a boiler or baseboard thermostat reports itself: no cool setpoint, no fan.
        var basement: JSONValue = .object([
            "temperatures": .array([.number(65)]), "humidities": .array([]),
            "temperatureSensorCount": .number(1), "humiditySensorCount": .number(0),
            "heatSetpoint": .number(64), "hvacMode": .string(HvacMode.heat.indigoValue),
            "heatIsOn": .bool(false), "coolIsOn": .bool(false), "fanIsOn": .bool(false),
            "supportsHeatSetpoint": .bool(true), "supportsCoolSetpoint": .bool(false),
            "supportsHvacOperationMode": .bool(true), "supportsHvacFanMode": .bool(false),
            "displayStateValUi": .string("65 \u{00B0}F"), "model": .string("Demo heat-only thermostat"),
        ])
        ThermostatPractice.settle(&basement)
        add("Basement Heat", "ThermostatDevice", folder: 0, extra: basement.object ?? [:])
        add("Study Humidity", "SensorDevice", folder: 8, extra: [
            "sensorValue": .number(38), "displayStateValUi": .string("38%"), "batteryLevel": .number(64)])
        add("Basement Humidity", "SensorDevice", folder: 8, extra: [
            "sensorValue": .number(50), "displayStateValUi": .string("50%"), "batteryLevel": .number(71),
            "errorState": .string("No reply from device")])

        add("Great Room Receiver", "RelayDevice", folder: 1, on: true, extra: [
            "pluginId": .string(CompanionPlugin.pluginID), "deviceTypeId": .string("receiver"),
            "protocol": .string("indigo.kProtocol.Plugin"),
            "states": .object(["volume": .number(42), "volumeMax": .number(98), "mute": .bool(false),
                               "input": .string("MPLAY"), "inputName": .string("Apple TV"), "twoWay": .bool(true),
                               "link": .string("connected"), "linkNote": .string(""),
                               "inputs": .string("[{\"code\":\"MPLAY\",\"name\":\"Apple TV\"},{\"code\":\"SAT/CBL\",\"name\":\"Cable\"},{\"code\":\"GAME\",\"name\":\"PS5\"},{\"code\":\"BD\",\"name\":\"Blu-ray\"}]")])])
        add("Office TV", "RelayDevice", folder: 1, on: true, extra: [
            "pluginId": .string(CompanionPlugin.pluginID), "deviceTypeId": .string("tv"),
            "protocol": .string("indigo.kProtocol.Plugin"),
            "states": .object(["volume": .number(12), "volumeMax": .number(100), "mute": .bool(false),
                               "input": .string("HDMI_1"), "inputName": .string("Apple TV"), "twoWay": .bool(true),
                               "app": .string("com.webos.app.hdmi1"), "screen": .bool(true),
                               "link": .string("connected"), "linkNote": .string(""),
                               "inputs": .string("[{\"code\":\"HDMI_1\",\"name\":\"Apple TV\"},{\"code\":\"HDMI_2\",\"name\":\"Mac mini\"},{\"code\":\"HDMI_3\",\"name\":\"HDMI 3\"},{\"code\":\"HDMI_4\",\"name\":\"HDMI 4\"}]"),
                               "apps": .string("[{\"code\":\"always\",\"name\":\"Always Ready\"},{\"code\":\"hub\",\"name\":\"Home Hub\"},{\"code\":\"media\",\"name\":\"Media Player\"},{\"code\":\"web\",\"name\":\"Web Browser\"}]")])])
        add("Office Apple TV", "RelayDevice", folder: 1, on: true, extra: [
            "pluginId": .string(CompanionPlugin.pluginID), "deviceTypeId": .string("appleTV"),
            "protocol": .string("indigo.kProtocol.Plugin"),
            "states": .object(["title": .string("Bluey"), "playing": .bool(true), "twoWay": .bool(true),
                               "link": .string("connected"), "linkNote": .string(""),
                               "buttons": .string("[\"UP\",\"DOWN\",\"LEFT\",\"RIGHT\",\"SELECT\",\"MENU\",\"HOME\",\"PLAY_PAUSE\",\"VOLUME_UP\",\"VOLUME_DOWN\"]")])])
        add("Master Bedroom TV", "RelayDevice", folder: 4, on: true, extra: [
            "pluginId": .string(CompanionPlugin.pluginID), "deviceTypeId": .string("irDevice"),
            "protocol": .string("indigo.kProtocol.Plugin"),
            "states": .object(["lastSent": .string("HDMI 1"), "lastSentAt": .number(Date().timeIntervalSince1970 - 900),
                               "twoWay": .bool(false), "link": .string("connected"), "linkNote": .string(""),
                               "buttons": .string("[\"Power On\",\"Power Off\",\"Volume Up\",\"Volume Down\",\"Mute\",\"HDMI 1\",\"HDMI 2\"]")])])
        // A second A/V system in the Great Room (systems, 18 November 2026): a projector worked by IR,
        // with a Power toggle only, so the remote offers "Something not on?".
        add("Great Room Projector", "RelayDevice", folder: 1, on: false, extra: [
            "pluginId": .string(CompanionPlugin.pluginID), "deviceTypeId": .string("irDevice"),
            "protocol": .string("indigo.kProtocol.Plugin"),
            "states": .object(["lastSent": .string("Power"), "lastSentAt": .number(Date().timeIntervalSince1970 - 3600),
                               "twoWay": .bool(false), "link": .string("connected"), "linkNote": .string(""),
                               "buttons": .string("[\"Power\",\"Volume Up\",\"Volume Down\",\"Mute\",\"HDMI 1\"]")])])

        // A thermostat's remote sensors, named as an Ecobee names them: long, alike, the room after the dash
        // (for a widget's Short Name, 17 December 2026). Added last, so every other device keeps its id.
        add("Ecobee Main Floor Remote - Craft Room", "SensorDevice", folder: 0, extra: [
            "sensorValue": .number(70.2), "displayStateValUi": .string("70.2 \u{00B0}F"), "batteryLevel": .number(90)])
        add("Ecobee Main Floor Remote - Office", "SensorDevice", folder: 0, extra: [
            "sensorValue": .number(68.4), "displayStateValUi": .string("68.4 \u{00B0}F"), "batteryLevel": .number(85)])

        func named(_ id: Int, _ name: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
            var d: [String: JSONValue] = ["id": .number(Double(id)), "name": .string(name), "folderId": .number(0),
                                          "tags": .array(name == "Movie" ? [.string("media")] : [])]
            for (key, value) in extra { d[key] = value }
            return .object(d)
        }
        let actions = ["Open Shades", "Close Shades", "Back Porch Shades Open", "Movie", "Goodnight", "All Lights Off"]
            .enumerated().map { named(2000 + $0.offset, $0.element) }
        let variables = [
            named(3001, "isDaylight", ["value": .string("true"), "readOnly": .bool(true)]),
            named(3002, "house_mode", ["value": .string("Home")]),
            named(3003, "shade_desired_state", ["value": .string("45")]),
            // A numeric variable, for a graph of a variable (20 November 2026).
            named(3004, "outdoor_temperature", ["value": .string("41.5")]),
            // A true/false variable, for a Variable widget that is a switch (18 December 2026).
            named(3005, "guestMode", ["value": .string("false")]),
        ]
        let log: [JSONValue] = [
            ("Z-Wave", "received \"Study Temperature\" sensor update to 73.7 \u{00B0}F", 6),
            ("Z-Wave", "sent \"Great Room Cans\" on to 60", 5),
            ("Action Group", "Movie", 4),
            ("Z-Wave Error", "No reply from \"Basement Humidity\"", 3),
            ("Web Server Warning", "HTTP API v2 GET call received for indigo.devices from 127.0.0.1", 2),
            ("Z-Wave", "received \"Two-Car Garage Door\" status update is on", 1),
        ].map { .object(["typeStr": .string($0.0), "message": .string($0.1), "typeVal": .number(0),
                         "timeStamp": .string(stamp(minutesAgo: Double($0.2)) + ".000000")]) }
        let schedules = demoSchedules()
        indigo.loadDemo(devices: devices, variables: variables, actions: actions,
                        deviceFolders: folders, log: log,
                        schedules: schedules.list, scheduleFolders: [1: "Lights", 2: "Shades", 3: "Holidays"],
                        skips: schedules.skips, scheduleWindows: schedules.windows,
                        triggers: demoTriggers(), triggerFolders: [1: "Shades", 2: "Security"],
                        tags: [IndigoTag(name: "light", color: "F2C744"), IndigoTag(name: "evening", color: "2F6FD6"),
                               IndigoTag(name: "lighting", color: "F2C744"), IndigoTag(name: "outdoor", color: "E8833A"),
                               IndigoTag(name: "security", color: "C8332B"), IndigoTag(name: "media", color: "7B5CD6"),
                               IndigoTag(name: "never-used", color: "8E8E93")])
    }

    /// Schedules as Indigo's schedule feed sends them, with next runs worked out from now: morning and
    /// evening ones, two by the sun (the demo's sunrise is 7:05 AM, sunset 4:52 PM), one off, one whose
    /// next run is skipped (turned off until then, as the plugin does), and three folders. "Close Shades" has a
    /// window (not before 4:45 PM, not after 6:30 PM) that holds its sunset −15 min run (4:37) to 4:45.
    private static func demoSchedules() -> (list: [JSONValue], skips: [Int: Date], windows: [Int: ScheduleWindow]) {
        let calendar = Calendar.current
        let now = Date()
        /// The next time it is hour:minute, at least `days` days from today.
        func next(_ hour: Int, _ minute: Int, days: Int = 0, weekday: Int? = nil) -> Date {
            var date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
            date = calendar.date(byAdding: .day, value: days, to: date) ?? date
            while date <= now || (weekday != nil && calendar.component(.weekday, from: date) != weekday) {
                date = calendar.date(byAdding: .day, value: 1, to: date) ?? date
            }
            return date
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        func schedule(_ id: Int, _ name: String, folder: Int, enabled: Bool = true, next run: Date?,
                      timeType: Int = 0, sunDelta: Int = 0, notes: String = "") -> JSONValue {
            .object([
                "class": .string("indigo.Schedule"), "id": .number(Double(id)), "name": .string(name),
                "description": .string(notes), "enabled": .bool(enabled), "folderId": .number(Double(folder)),
                "nextExecution": run.map { .string(f.string(from: $0)) } ?? .null,
                "dateType": .number(1), "timeType": .number(Double(timeType)), "sunDelta": .number(Double(sunDelta)),
                "randomizeBy": .number(0), "remoteDisplay": .bool(true),
                "tags": .array(name == "Porch Lights On" ? [.string("outdoor"), .string("lighting")] : []),
            ])
        }
        let bedroom = next(6, 45)
        let list = [
            schedule(4001, "Morning Lights", folder: 1, next: next(6, 0)),
            schedule(4002, "Porch Lights On", folder: 1, next: next(15, 52), timeType: 2, sunDelta: -3600,
                     notes: "An hour before sunset"),
            schedule(4003, "Open Shades", folder: 2, next: next(7, 20), timeType: 1, sunDelta: 900),
            schedule(4004, "Close Shades", folder: 2, next: next(16, 45), timeType: 2, sunDelta: -900),
            schedule(4005, "Goodnight", folder: 0, next: next(22, 30)),
            schedule(4006, "Master Bedroom Shades Open", folder: 2, enabled: false, next: bedroom),
            schedule(4007, "Christmas Tree Lights", folder: 3, enabled: false, next: nil,
                     notes: "Turned on in December"),
            schedule(4008, "Water the Lawn", folder: 0, next: next(5, 30, days: 2, weekday: 7)),
        ]
        return (list, [4006: bedroom], [4004: ScheduleWindow(notBefore: 16 * 3600 + 45 * 60, notAfter: 18 * 3600 + 30 * 60)])
    }

    /// Triggers as Indigo's trigger feed sends them: two folders, one off, and kinds given by subclass names
    /// (as the Python API names them) plus one plain "indigo.Trigger" with no kind to show.
    private static func demoTriggers() -> [JSONValue] {
        func trigger(_ id: Int, _ name: String, folder: Int, kind: String, enabled: Bool = true) -> JSONValue {
            .object([
                "class": .string(kind), "id": .number(Double(id)), "name": .string(name),
                "description": .string(""), "enabled": .bool(enabled), "folderId": .number(Double(folder)),
                "configured": .bool(true), "remoteDisplay": .bool(true), "suppressLogging": .bool(false),
                "pluginProps": .object([:]), "sharedProps": .object([:]),
            ])
        }
        return [
            trigger(5001, "Great Room Shades (open)", folder: 1, kind: "indigo.VariableChangeTrigger"),
            trigger(5002, "Great Room Shades (closed)", folder: 1, kind: "indigo.VariableChangeTrigger"),
            trigger(5003, "Front Door Unlocked at Night", folder: 2, kind: "indigo.DeviceStateChangeTrigger"),
            trigger(5004, "Garage Door Left Open", folder: 2, kind: "indigo.DeviceStateChangeTrigger", enabled: false),
            trigger(5005, "Power Restored", folder: 0, kind: "indigo.PowerFailureTrigger"),
            trigger(5006, "Indigo Started", folder: 0, kind: "indigo.ServerStartupTrigger"),
            trigger(5007, "Doorbell Email", folder: 0, kind: "indigo.EmailReceivedTrigger"),
            trigger(5008, "Movie Night", folder: 0, kind: "indigo.Trigger"),
        ]
    }

    /// One House Touch alert, as the plugin would keep it, so the alert line and Alerts can be seen in
    /// screenshots. Nothing is asked or sent.
    public static var alerts: [IndigoAlert] {
        [IndigoAlert(id: "server-closet-heat", title: "Server closet temperature high",
                     message: "The server closet is at 88 \u{00B0}F; the fan should be checked.",
                     level: .warning, raised: Date().addingTimeInterval(-14 * 60),
                     acknowledged: nil, acknowledgedBy: nil, source: .plugin)]
        // `-IndigoHomeDemoCritical`: a critical one too, for simulator checks of the red line and its sound.
        + (ProcessInfo.processInfo.arguments.contains("-IndigoHomeDemoCritical")
           ? [IndigoAlert(id: "wiring-closet-heat", title: "Wiring closet overheating",
                          message: "The wiring closet is at 104 \u{00B0}F.", level: .critical,
                          raised: Date().addingTimeInterval(-2 * 60), acknowledged: nil, acknowledgedBy: nil,
                          source: .plugin)] : [])
    }

    private static func stamp(minutesAgo: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: Date().addingTimeInterval(-minutesAgo * 60))
    }
}
