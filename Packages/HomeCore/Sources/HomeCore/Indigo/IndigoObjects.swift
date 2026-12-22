import Foundation

/// Anything Indigo sends as an object dictionary on a feed.
public protocol IndigoObject {
    init(raw: JSONValue)
    var raw: JSONValue { get set }
    var id: Int { get }
}

public enum DeviceKind {
    case dimmer, relay, sensor, thermostat, speedControl, sprinkler, multiIO, other

    public init(className: String) {
        switch className {
        case "indigo.DimmerDevice": self = .dimmer
        case "indigo.RelayDevice": self = .relay
        case "indigo.SensorDevice": self = .sensor
        case "indigo.ThermostatDevice": self = .thermostat
        case "indigo.SpeedControlDevice": self = .speedControl
        case "indigo.SprinklerDevice": self = .sprinkler
        case "indigo.MultiIODevice": self = .multiIO
        default: self = .other
        }
    }
}

public struct IndigoDevice: IndigoObject, Identifiable, Equatable {
    public var raw: JSONValue

    public init(raw: JSONValue) { self.raw = raw }

    public var id: Int { raw["id"]?.int ?? 0 }
    /// What the family calls it: the alias given in the app when there is one, else Indigo's name.
    public var name: String { DeviceAliases.name(for: id) ?? indigoName }
    /// The name in Indigo itself.
    public var indigoName: String { raw["name"]?.string ?? "Device \(id)" }
    public var className: String { raw["class"]?.string ?? "" }
    public var kind: DeviceKind { DeviceKind(className: className) }

    public var onState: Bool? { raw["onState"]?.bool }
    public var supportsOnState: Bool { raw["supportsOnState"]?.bool ?? (onState != nil) }
    public var brightness: Int? { raw["brightness"]?.int }
    public var speedLevel: Int? { raw["speedLevel"]?.int }
    public var sensorValue: Double? { raw["sensorValue"]?.double }

    /// Indigo's own human-readable state ("72.5 °F", "on", "45").
    public var displayText: String { raw["displayStateValUi"]?.string ?? "" }
    public var errorState: String { raw["errorState"]?.string ?? "" }
    public var enabled: Bool { raw["enabled"]?.bool ?? true }
    public var folderId: Int { raw["folderId"]?.int ?? 0 }
    public var lastChanged: String { raw["lastChanged"]?.string ?? "" }
    public var model: String { raw["model"]?.string ?? "" }
    /// Indigo's own word for what kind of device this is within its class: "Plug-In", "Lock",
    /// "GarageController"… A plugin declares it in Devices.xml (`subType="kRelayDeviceSubType.Lock"`); the feed
    /// carries it as `subType`, with `subModel` beside it. Empty when Indigo has none.
    public var subType: String { raw["subType"]?.string ?? "" }
    public var subModel: String { raw["subModel"]?.string ?? "" }
    /// A plugin relay that Indigo treats as a lock (its `IsLockSubType` property: Indigo's lock and unlock
    /// commands only work on these).
    /// A plugin can store it as the text "true". Read from `ownerProps`, where Indigo's feed puts the plugin's
    /// settings (22 December 2026: only `pluginProps` was read, which the feed fills with the web server's own).
    public var isLockSubType: Bool {
        let value = ownProp("IsLockSubType")
        return value?.bool ?? (value?.string?.lowercased() == "true")
    }
    public var address: String { raw["address"]?.string ?? "" }
    /// "indigo.kProtocol.ZWave" → "Z-Wave".
    public var protocolName: String {
        let name = (raw["protocol"]?.string ?? "").replacingOccurrences(of: "indigo.kProtocol.", with: "")
        switch name {
        case "ZWave": return "Z-Wave"
        case "Plugin": return "Plugin"
        default: return name
        }
    }
    /// Indigo's battery level, or a plugin device's own `batteryLevel` state (House Touch Network's Protect
    /// sensors keep it there), so either kind shows in battery badges and battery lists.
    public var batteryLevel: Int? { raw["batteryLevel"]?.int ?? state("batteryLevel")?.int }
    public var lastSuccessfulComm: String { raw["lastSuccessfulComm"]?.string ?? "" }
    public var pluginId: String { raw["pluginId"]?.string ?? "" }
    public var deviceTypeId: String { raw["deviceTypeId"]?.string ?? "" }
    public var notes: String { raw["description"]?.string ?? "" }
    /// A plugin device's own state ("volume", "input"…), or a native device's state by name.
    public func state(_ key: String) -> JSONValue? { raw["states"]?[key] }
    /// The watts a metering device (a smart plug) reports now, if it reports them.
    public var watts: Double? {
        let value = raw["energyCurLevel"]?.double ?? state("curEnergyLevel")?.double
        return value.flatMap { $0.isFinite ? $0 : nil }
    }
    /// True for a device that reports the power it passes, in watts.
    public var reportsWatts: Bool { raw["supportsEnergyMeterCurPower"]?.bool ?? (watts != nil) }

    // Thermostat fields
    public var temperature: Double? { raw["temperatures"]?.array?.first?.double }
    public var humidity: Double? { raw["humidities"]?.array?.first?.double }
    public var heatSetpoint: Double? { raw["heatSetpoint"]?.double }
    public var coolSetpoint: Double? { raw["coolSetpoint"]?.double }
    public var hvacMode: String? { raw["hvacMode"]?.string }
}

public struct IndigoVariable: IndigoObject, Identifiable, Equatable {
    public var raw: JSONValue

    public init(raw: JSONValue) { self.raw = raw }

    public var id: Int { raw["id"]?.int ?? 0 }
    public var name: String { raw["name"]?.string ?? "Variable \(id)" }
    public var value: String { raw["value"]?.string ?? "" }
    public var readOnly: Bool { raw["readOnly"]?.bool ?? false }
    public var folderId: Int { raw["folderId"]?.int ?? 0 }
}

public struct IndigoActionGroup: IndigoObject, Identifiable, Equatable {
    public var raw: JSONValue

    public init(raw: JSONValue) { self.raw = raw }

    public var id: Int { raw["id"]?.int ?? 0 }
    public var name: String { raw["name"]?.string ?? "Action \(id)" }
    public var folderId: Int { raw["folderId"]?.int ?? 0 }
    public var notes: String { raw["description"]?.string ?? "" }
}

/// An Indigo schedule (`indigo.Schedule`, from the schedule feed). Indigo's docs show `nextExecution` only
/// as null and give no format for it, so it is read leniently: ISO 8601 text with or without fractions and a
/// time zone (no zone is the Indigo Mac's local time, taken as this device's), a space in place of the T, or
/// epoch seconds. `timeType` is Indigo's `kTimeType` (Absolute, Sunrise, Sunset, Countdown, in that order:
/// 0 to 3 as a number, or its name as text); `sunDelta` is seconds, negative before the sun event.
public struct IndigoSchedule: IndigoObject, Identifiable, Equatable {
    public var raw: JSONValue

    public init(raw: JSONValue) { self.raw = raw }

    public enum SunEvent { case sunrise, sunset }

    public var id: Int { raw["id"]?.int ?? 0 }
    public var name: String { raw["name"]?.string ?? "Schedule \(id)" }
    public var notes: String { raw["description"]?.string ?? "" }
    public var enabled: Bool { raw["enabled"]?.bool ?? false }
    public var folderId: Int { raw["folderId"]?.int ?? 0 }
    /// Minutes either way Indigo randomizes the run by.
    public var randomizeBy: Int { raw["randomizeBy"]?.int ?? 0 }
    public var sunDelta: Int { raw["sunDelta"]?.int ?? 0 }

    public var nextExecution: Date? { Self.date(raw["nextExecution"]) }

    public var sunEvent: SunEvent? {
        guard let value = raw["timeType"] else { return nil }
        if let number = value.int {
            switch number {
            case 1: return .sunrise
            case 2: return .sunset
            default: return nil
            }
        }
        let text = (value.string ?? "").lowercased()
        if text.contains("sunrise") { return .sunrise }
        if text.contains("sunset") { return .sunset }
        return nil
    }

    private static let isoFull: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let local: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    public static func date(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        if let seconds = value.double, seconds.isFinite, seconds > 0 {
            return Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds)
        }
        guard var text = value.string?.trimmingCharacters(in: .whitespaces), text.count >= 19 else { return nil }
        if text[text.index(text.startIndex, offsetBy: 10)] == " " {
            text.replaceSubrange(text.index(text.startIndex, offsetBy: 10)...text.index(text.startIndex, offsetBy: 10), with: "T")
        }
        if let date = isoFull.date(from: text) ?? iso.date(from: text) { return date }
        return local.date(from: String(text.prefix(19)))
    }
}

/// One of Indigo's triggers, from the trigger feed. Indigo's documentation shows only "indigo.Trigger" with
/// name, description, enabled, folderId and props; a subclass name in "class" (the Python API's
/// `indigo.VariableChangeTrigger` and the like), when the feed sends one, gives the kind of trigger.
public struct IndigoTrigger: IndigoObject, Identifiable, Equatable {
    public var raw: JSONValue

    public init(raw: JSONValue) { self.raw = raw }

    public var id: Int { raw["id"]?.int ?? 0 }
    public var name: String { raw["name"]?.string ?? "Trigger \(id)" }
    public var notes: String { raw["description"]?.string ?? "" }
    public var enabled: Bool { raw["enabled"]?.bool ?? false }
    public var folderId: Int { raw["folderId"]?.int ?? 0 }

    /// What sets it off, in a few words, from its class ("Variable changed"); nil when the feed only says
    /// "indigo.Trigger".
    public var kindWords: String? {
        guard let name = raw["class"]?.string, name.hasPrefix("indigo."), name.hasSuffix("Trigger") else { return nil }
        let bare = String(name.dropFirst("indigo.".count).dropLast("Trigger".count))
        guard !bare.isEmpty else { return nil }
        if let known = Self.kinds[bare] { return known }
        // Any other kind: its class name in words ("ZWaveCommandReceived" → "Z wave command received").
        var words = ""
        for character in bare {
            if character.isUppercase, !words.isEmpty { words += " " }
            words.append(character)
        }
        return words.prefix(1).uppercased() + words.dropFirst().lowercased()
    }

    /// The Python API's trigger classes, in words.
    private static let kinds: [String: String] = [
        "DeviceStateChange": "Device state changed",
        "VariableChange": "Variable changed",
        "EmailReceived": "Email received",
        "PluginEvent": "Plugin event",
        "ServerStartup": "Indigo started",
        "PowerFailure": "Power failure",
        "InterfaceFailure": "Interface failed",
        "InterfaceInitialized": "Interface connected",
        "InsteonCommandReceived": "INSTEON command received",
        "X10CommandReceived": "X10 command received",
        "UpdateAvailable": "Indigo update available",
    ]
}

/// A schedule's "not before / not after" window, in seconds after local midnight. Indigo keeps it only in
/// its database, so it comes from the companion plugin (`CompanionPlugin.Status.scheduleWindows`).
public struct ScheduleWindow: Equatable {
    public var notBefore: Int?
    public var notAfter: Int?

    public var isEmpty: Bool { notBefore == nil && notAfter == nil }

    /// Which end of the window a run sits on (within half a minute), if either: a run held to its window.
    public enum Edge { case start, end }

    public func edge(of date: Date, calendar: Calendar = .current) -> Edge? {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let seconds = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
        if let notBefore, abs(seconds - notBefore) <= 30 { return .start }
        if let notAfter, abs(seconds - notAfter) <= 30 { return .end }
        return nil
    }

    public init(notBefore: Int? = nil, notAfter: Int? = nil) {
        self.notBefore = notBefore
        self.notAfter = notAfter
    }
}

/// One line of Indigo's event log.
public struct IndigoLogEvent: Identifiable, Equatable {
    public let id: Int
    public let message: String
    /// The source: "Z-Wave", "Application", "Web Server Warning", a plugin's name…
    public let type: String
    /// Indigo's level number (0 is ordinary).
    public let level: Int
    public let time: Date?

    public var isError: Bool { type.localizedCaseInsensitiveContains("error") }
    public var isWarning: Bool { type.localizedCaseInsensitiveContains("warning") }

    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS"
        return f
    }()
    private static let parserNoFraction: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    public init(id: Int, raw: JSONValue) {
        self.id = id
        message = raw["message"]?.string ?? ""
        type = raw["typeStr"]?.string ?? ""
        level = raw["typeVal"]?.int ?? 0
        let stamp = raw["timeStamp"]?.string ?? ""
        time = Self.parser.date(from: stamp) ?? Self.parserNoFraction.date(from: String(stamp.prefix(19)))
    }
}
