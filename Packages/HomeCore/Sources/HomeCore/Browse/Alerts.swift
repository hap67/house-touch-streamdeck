import Foundation
import Observation

/// One thing in the house that needs attention.
public struct HomeAlert: Identifiable, Equatable {
    public enum Kind: Int { case error, open, battery, quiet, log }
    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    public let symbol: String
    public let deviceID: Int?

    public init(id: String, kind: Kind, title: String, detail: String, symbol: String, deviceID: Int?) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.deviceID = deviceID
    }
}

/// Works out the alerts from what Indigo's feeds already send: no plugin needed.
///
/// - devices reporting an error;
/// - doors, garage doors and locks left open or unlocked for a while;
/// - low batteries;
/// - devices that haven't been heard from for days;
/// - errors in Indigo's log since the app connected.
///
/// Alerts that Indigo raised on purpose (`IndigoAlert`, in IndigoAlerts.swift) are kept apart in
/// `indigoAlerts` and shown above these.
@MainActor
@Observable
public final class AlertsModel {
    public let indigo: IndigoStore
    public let layout: LayoutStore

    /// How long a door, garage door or lock may stay open before it's an alert.
    public static let openMinutes = 10.0
    /// Devices with a battery are expected to report at least this often.
    public static let quietDays = 3.0

    /// The companion plugin, which keeps House Touch alerts; nil in the demo house.
    public let plugin: CompanionPlugin?

    public init(indigo: IndigoStore, layout: LayoutStore, plugin: CompanionPlugin?) {
        self.indigo = indigo
        self.layout = layout
        self.plugin = plugin
    }

    /// Bumped once a minute so "open for 12 minutes" stays current.
    public var tick = 0

    /// The alerts the plugin keeps, as last fetched (the demo house's sample in the demo).
    public var pluginAlerts: [IndigoAlert] = []
    /// Why the latest fetch or acknowledgment failed, shown under the Indigo alerts.
    public var alertProblem: String?
    @ObservationIgnored public var fetchedAlertsVersion: Int?
    /// Critical alerts already announced with a sound, by key and time raised.
    @ObservationIgnored public var announcedAlerts: Set<String> = []

    public var count: Int { items.count + indigoAlerts.count }

    /// Worked out once per change of what it reads (devices, plans, the log, settings, the minute tick)
    /// and kept: the sidebar's count, the alerts list and the badges all read it, and it used to be worked
    /// out again for each of them on every device change (review, 18 November 2026).
    public var items: [HomeAlert] { worked.items }

    /// Every door, garage door and lock left open, for notifications: also one whose error stands in for it in `items`
    /// (an error may be something nobody wants to hear about, an open garage door isn't), and never a closed one with an
    /// error.
    public var openings: [HomeAlert] { worked.openings }

    private struct Worked {
        var items: [HomeAlert] = []
        var openings: [HomeAlert] = []
    }

    private var worked: Worked {
        _ = itemsGeneration                     // so whoever reads it is told when it changes
        if let cachedItems { return cachedItems }
        itemsComputed += 1
        let fresh = withObservationTracking { computeItems() } onChange: { [weak self] in
            // Told as something it read is about to change (on the main thread, where the stores live).
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.forgetItems() }
            } else {
                Task { @MainActor in self?.forgetItems() }
            }
        }
        cachedItems = fresh
        return fresh
    }

    private var itemsGeneration = 0
    @ObservationIgnored private var cachedItems: Worked?
    /// Counts how often `items` was worked out, for tests.
    @ObservationIgnored public private(set) var itemsComputed = 0

    private func forgetItems() {
        guard cachedItems != nil else { return }
        cachedItems = nil
        itemsGeneration &+= 1
    }

    private func computeItems() -> Worked {
        _ = tick
        var openings: [HomeAlert] = []
        var found: [HomeAlert] = []
        let now = Date()
        let quietZWave = indigo.settings.hideZWaveAlerts
        for device in indigo.devices.values where device.enabled {
            guard let facts = DeviceFacts.make(device.id, indigo: indigo, layout: layout) else { continue }
            // "no ack" is what Indigo records when a Z-Wave device didn't answer.
            let noAnswer = device.errorState.localizedCaseInsensitiveContains("no ack")
            let errorShown = !device.errorState.isEmpty && !(quietZWave && noAnswer)
            if errorShown {
                // Titled by what Indigo says, not "not responding" for every error (review, 16 November 2026).
                found.append(HomeAlert(id: "error-\(device.id)", kind: .error,
                                       title: noAnswer ? "\(device.name): not responding" : "\(device.name): \(device.errorState)",
                                       detail: noAnswer ? "Indigo got no answer from it (\(device.errorState))." : "Error reported by Indigo.",
                                       symbol: "exclamationmark.triangle.fill", deviceID: device.id))
            }
            // From the door's own state: an error gives the device the color and the words of a problem, open or not.
            let isLock = facts.style.semantics == .lock
            if facts.style.needsConfirmation, ((facts.device.onState ?? false) != facts.invert) != isLock,
               let since = Self.date(facts.device.lastChanged), now.timeIntervalSince(since) >= Self.openMinutes * 60 {
                let open = HomeAlert(id: "open-\(device.id)", kind: .open,
                                     title: "\(device.name) \(isLock ? "unlocked" : "open") \(Self.duration(now.timeIntervalSince(since) / 60))",
                                     detail: "Since \(IndigoStamp.tidy(facts.device.lastChanged))",
                                     symbol: facts.look.symbol, deviceID: device.id)
                openings.append(open)
                // A door left open still shows when its error is one being left out (a "no ack" with Z-Wave
                // trouble hidden); before, such a door showed nothing at all (review, 16 November 2026). A shown
                // error stands in for it, as before.
                if !errorShown { found.append(open) }
            }
            if let battery = device.batteryLevel, battery <= BatteryLook.lowLevel {
                found.append(HomeAlert(id: "battery-\(device.id)", kind: .battery, title: "\(device.name): battery \(battery)%",
                                       detail: "Replace or recharge it soon.", symbol: BatteryLook.symbol(battery), deviceID: device.id))
            }
            if device.batteryLevel != nil, let heard = Self.date(device.lastSuccessfulComm) {
                let days = now.timeIntervalSince(heard) / 86_400
                if days >= Self.quietDays {
                    found.append(HomeAlert(id: "quiet-\(device.id)", kind: .quiet,
                                           title: "\(device.name): not heard from for \(Int(days)) days",
                                           detail: "Last heard \(IndigoStamp.tidy(device.lastSuccessfulComm))",
                                           symbol: "antenna.radiowaves.left.and.right.slash", deviceID: device.id))
                }
            }
        }
        for line in indigo.log.suffix(100) where line.isError
            && !(quietZWave && line.type.localizedCaseInsensitiveContains("Z-Wave")) {
            found.append(HomeAlert(id: "log-\(line.id)", kind: .log, title: line.type,
                                   detail: line.message, symbol: "xmark.octagon.fill", deviceID: nil))
        }
        return Worked(items: found.sorted {
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }, openings: openings)
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    public static func date(_ text: String) -> Date? {
        // A device's times are the same from one change of the house to the next, and reading them all each time was half
        // of what the alerts cost. Indigo's times are local, so a new time zone starts again.
        let text = String(text.prefix(19)), zone = TimeZone.current
        if zone != readDatesZone || readDates.count >= 2000 { readDates = [:]; readDatesZone = zone }
        if let read = readDates[text] { return read }
        let date = stamp.date(from: text)
        readDates.updateValue(date, forKey: text)
        return date
    }
    private static var readDates: [String: Date?] = [:]
    private static var readDatesZone = TimeZone.current

    public static func duration(_ minutes: Double) -> String {
        if minutes < 90 { return "for \(Int(minutes)) minutes" }
        if minutes < 48 * 60 { return "for \(Int((minutes / 60).rounded())) hours" }
        return "for \(Int(minutes / 1440)) days"
    }
}
