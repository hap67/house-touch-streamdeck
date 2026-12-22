import Foundation
import AudioToolbox
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// An alert that Indigo raised for people: from a trigger, schedule or action group running the plugin's
/// "Send House Touch Alert" action (kept by the plugin until "Clear House Touch Alert"), or, without the
/// plugin, a "Log Event" line typed "House Touch Alert" or "House Touch Critical" (or with the app's old name).
public struct IndigoAlert: Identifiable, Equatable {
    public enum Level: Int, Comparable {
        case info = 0, warning, critical

        public init?(stored: String) {
            switch stored.lowercased() {
            case "info", "information": self = .info
            case "warning": self = .warning
            case "critical": self = .critical
            default: return nil
            }
        }

        /// The plain-Indigo fallback: the type a trigger's "Log Event" action gave the line. The app was
        /// called Indigo Home until December 2026, and triggers made before then keep working.
        public init?(logType: String) {
            switch logType.trimmingCharacters(in: .whitespaces).lowercased() {
            case "house touch alert", "indigo home alert": self = .warning
            case "house touch critical", "indigo home critical": self = .critical
            default: return nil
            }
        }

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        public var word: String {
            switch self {
            case .info: return "Information"
            case .warning: return "Warning"
            case .critical: return "Critical"
            }
        }
    }

    public enum Source: Equatable {
        /// Kept by the plugin: survives the app being closed, and can be acknowledged.
        case plugin
        /// A line in Indigo's log, seen while the app was open.
        case log
    }

    /// The plugin's key, or "log-<type>-<message>" for a log line.
    public let id: String
    public let title: String
    public let message: String
    public let level: Level
    public let raised: Date
    public var acknowledged: Date?
    public var acknowledgedBy: String?
    public let source: Source

    public var key: String { id }
    public var isAcknowledged: Bool { acknowledged != nil }
    /// A critical alert nobody has acknowledged yet: red, first in the status line, sounds on arrival.
    public var isLoud: Bool { level == .critical && !isAcknowledged }
    public var canAcknowledge: Bool { source == .plugin && level == .critical && !isAcknowledged }

    /// Critical has its own shape (a beacon), so it never reads as one of the warning triangles.
    public var symbol: String {
        switch level {
        case .critical: return isAcknowledged ? "light.beacon.min.fill" : "light.beacon.max.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    public var tone: StateTone {
        switch level {
        case .critical, .warning: return .problem
        case .info: return .on
        }
    }

    /// "Critical, 4:05 PM", or "Acknowledged by Kitchen iPad at 4:12 PM".
    public var detailLine: String {
        let raisedText = Self.when(raised)
        var text = "\(level.word), \(raisedText)"
        if let acknowledged {
            text += ". Acknowledged by \(acknowledgedBy ?? "House Touch") \(Self.when(acknowledged, at: true))"
        }
        if source == .log { text += ". From Indigo\u{2019}s log" }
        return text
    }

    private static func when(_ date: Date, at: Bool = false) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return at ? "at \(time)" : time }
        return (at ? "on " : "") + date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// What the plugin's `alerts` and `alert_ack` requests answer: {"version", "alerts": [...]}.
    /// Read one alert at a time, so one odd entry never hides the others.
    public static func decodeList(_ data: Data) throws -> [IndigoAlert] {
        let reply = try JSONDecoder().decode(JSONValue.self, from: data)
        return (reply["alerts"]?.array ?? []).compactMap { item in
            guard let key = item["key"]?.string, !key.isEmpty,
                  let level = Level(stored: item["level"]?.string ?? "") else { return nil }
            let acknowledged = item["acknowledged"]?.double.map { Date(timeIntervalSince1970: $0) }
            return IndigoAlert(id: key, title: item["title"]?.string ?? key, message: item["message"]?.string ?? "",
                               level: level, raised: Date(timeIntervalSince1970: item["raised"]?.double ?? 0),
                               acknowledged: acknowledged,
                               acknowledgedBy: acknowledged == nil ? nil : item["acknowledgedBy"]?.string,
                               source: .plugin)
        }
    }

    /// A "Log Event" line as an alert: the line's text is the title.
    public init?(logEvent event: IndigoLogEvent) {
        guard let level = Level(logType: event.type) else { return nil }
        self.init(id: "log-\(event.type)-\(event.message)", title: event.message.isEmpty ? event.type : event.message,
                  message: "", level: level, raised: event.time ?? Date(), acknowledged: nil, acknowledgedBy: nil,
                  source: .log)
    }

    public init(id: String, title: String, message: String, level: Level, raised: Date,
         acknowledged: Date?, acknowledgedBy: String?, source: Source) {
        self.id = id
        self.title = title
        self.message = message
        self.level = level
        self.raised = raised
        self.acknowledged = acknowledged
        self.acknowledgedBy = acknowledgedBy
        self.source = source
    }
}

/// The once-only sound and haptic for a critical alert arriving while the app is open.
@MainActor
public enum CriticalAlertSound {
    /// A system alert sound: it follows the ring/silent switch as other alert sounds do (a vibration
    /// instead on a silenced iPhone), so no audio file of our own and no override of silent mode.
    private static let sound: SystemSoundID = 1005

    public static func play() {
        #if canImport(UIKit)
        AudioServicesPlayAlertSound(sound)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #elseif canImport(AppKit)
        // System sound 1005 is an iOS sound; the Mac plays its own alert sound (no haptic on a Mac).
        if let alert = NSSound(named: "Sosumi") { alert.play() } else { NSSound.beep() }
        #endif
    }
}

extension AlertsModel {
    /// Plain-Indigo log alerts are shown this long after they were logged, then dropped.
    public static let logAlertHours = 12.0

    /// Every Indigo alert to show now: the plugin's, then log lines from the last 12 hours, critical first.
    public var indigoAlerts: [IndigoAlert] {
        _ = tick
        let cutoff = Date().addingTimeInterval(-Self.logAlertHours * 3600)
        let fromLog = indigo.logAlertEvents.compactMap(IndigoAlert.init(logEvent:)).filter { $0.raised >= cutoff }
        return (pluginAlerts + fromLog).sorted {
            if $0.isLoud != $1.isLoud { return $0.isLoud }
            if $0.level != $1.level { return $0.level > $1.level }
            return $0.raised > $1.raised
        }
    }

    /// Asks the plugin for its alerts when its published `alerts` version moves (and on launch).
    public func refreshIndigoAlerts() async {
        if indigo.isDemo { return }                 // the demo's sample stays; nothing is asked
        guard let plugin, let version = plugin.alertsVersion, version > 0 else {
            pluginAlerts = []                       // no plugin, an older one, or never an alert
            return
        }
        guard version != fetchedAlertsVersion else { return }
        do {
            pluginAlerts = try await plugin.alerts()
            fetchedAlertsVersion = version
            alertProblem = nil
        } catch {
            // Replaced by a newer refresh (the version moved again): that one reports.
            if Task.isCancelled { return }
            // Keep what was shown: an alert never vanishes because one request failed.
            alertProblem = "Couldn\u{2019}t get the latest alerts: \(error.localizedDescription)"
        }
    }

    /// Acknowledges a critical alert for every device (through the plugin). It stays listed until Indigo
    /// clears it. Not a command to the house, so practice mode lets it through.
    public func acknowledge(_ alert: IndigoAlert) async {
        guard alert.canAcknowledge else { return }
        let by = PlatformDevice.name
        if indigo.isDemo {
            // Nothing is sent from the demo house: marked here only.
            if let index = pluginAlerts.firstIndex(where: { $0.id == alert.id }) {
                pluginAlerts[index].acknowledged = Date()
                pluginAlerts[index].acknowledgedBy = by
            }
            return
        }
        guard let plugin else { return }
        do {
            pluginAlerts = try await plugin.acknowledgeAlert(key: alert.key, by: by)
            alertProblem = nil
        } catch {
            alertProblem = "Couldn\u{2019}t acknowledge it: \(error.localizedDescription)"
        }
    }

    /// Plays the sound and haptic once for each critical alert that is new since the app opened.
    /// Call whenever `loudAlertIDs` changes.
    public func announceNewCritical() {
        let loud = indigoAlerts.filter(\.isLoud)
        let fresh = loud.filter { !announcedAlerts.contains("\($0.id)@\($0.raised.timeIntervalSince1970)") }
        for alert in fresh { announcedAlerts.insert("\(alert.id)@\(alert.raised.timeIntervalSince1970)") }
        if !fresh.isEmpty { CriticalAlertSound.play() }
    }

    /// Changes when a critical alert that nobody has acknowledged arrives (for `.onChange`).
    public var loudAlertIDs: [String] {
        indigoAlerts.filter(\.isLoud).map { "\($0.id)@\($0.raised.timeIntervalSince1970)" }
    }
}
