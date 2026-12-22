import Foundation
import Observation
import UserNotifications

/// The system's notifications, as much of them as is used here; a stand-in in tests.
@MainActor
protocol NotificationSystem: AnyObject {
    func allowed() async -> HomeNotifications.Allowed
    /// Asks the person, once; the system answers for itself after that.
    func ask() async -> Bool
    func show(title: String, text: String, sound: Bool) async
    func withdrawAll()
}

/// Notifications at home: shown by the app itself, on this device, from the alerts it already has (`AlertsModel`),
/// **while it is running and connected**. No push service, background mode or extension: when the app is closed, or an
/// iPhone or iPad has put it in the background, nothing arrives (Docs/Notifications.md).
///
/// - Off until switched on in Settings › Notifications, for the Profile in use on this device (or for the device, with no
///   Profile). Only then does the system ask for permission. Never anything in the demo house.
/// - One store for all windows, so an alert shows once however many are open.
/// - What is told, and when, is `AlertLedger`'s. It is kept in memory only: an alert that was there when the app started,
///   or when this was switched on, isn't news.
@MainActor @Observable
public final class HomeNotifications {
    public enum Allowed: Sendable { case notAsked, yes, no }

    struct Setting: Codable, Equatable {
        var on = false
        var choices = AlertChoices()

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            on = try values.decodeIfPresent(Bool.self, forKey: .on) ?? false
            choices = try values.decodeIfPresent(AlertChoices.self, forKey: .choices) ?? AlertChoices()
        }
    }

    public static let shared = HomeNotifications()
    static let key = "homeNotifications"
    /// After a connection, before the first look: the plans, names and Indigo's alerts are still being read.
    static let settle: Double = 20
    /// Between two looks at what changes with time only ("open for 10 minutes").
    static let every: Double = 60

    /// What the system says, as last asked.
    public private(set) var allowed = Allowed.notAsked
    /// Counts the notifications tapped: a window then opens Alerts (`takeTap`).
    public private(set) var taps = 0

    /// By Profile, or "device" for no Profile. One that a newer build wrote and this one can't read counts as off.
    private var stored: [String: Setting]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var system: NotificationSystem?
    @ObservationIgnored private let makeSystem: @MainActor () -> NotificationSystem?
    @ObservationIgnored private let features: TestingFeatures
    @ObservationIgnored private var tapTaken = 0

    @ObservationIgnored private var ledger = AlertLedger()
    @ObservationIgnored private var fresh = Set(LedgerAlert.Kind.allCases)
    /// Whose house, and whose choices, the ledger is about.
    @ObservationIgnored private var session: ObjectIdentifier?
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private var round: (number: Int, since: Double)?
    @ObservationIgnored private var lastTick = 0.0

    init(defaults: UserDefaults = .standard, features: TestingFeatures? = nil,
         system: @escaping @MainActor () -> NotificationSystem? = SystemNotifications.make) {
        self.defaults = defaults
        self.features = features ?? .shared
        makeSystem = system
        stored = (defaults.dictionary(forKey: Self.key) as? [String: Data] ?? [:])
            .compactMapValues { try? JSONDecoder().decode(Setting.self, from: $0) }
    }

    private static func name(_ profile: UUID?) -> String { profile?.uuidString ?? "device" }

    // MARK: Settings

    public func isOn(_ profile: UUID?) -> Bool { stored[Self.name(profile)]?.on ?? false }

    public func choices(_ profile: UUID?) -> AlertChoices { stored[Self.name(profile)]?.choices ?? AlertChoices() }

    /// Whether something is to be watched for now.
    public func watches(_ profile: UUID?, demo: Bool) -> Bool { !demo && features.isOn(.notifications) && isOn(profile) }

    /// Switches them on or off for the Profile in use. Switching on asks for the system's permission, and stays off
    /// without it. Refused in the demo house.
    @discardableResult
    public func set(_ on: Bool, for profile: UUID?, demo: Bool) async -> Bool {
        guard !demo, features.isOn(.notifications) else { return false }
        if on {
            guard let system = open() else { return false }
            allowed = await system.allowed()
            if allowed == .notAsked { allowed = await system.ask() ? .yes : .no }
            guard allowed == .yes, features.isOn(.notifications) else { return false }
        }
        var setting = stored[Self.name(profile)] ?? Setting()
        guard setting.on != on else { return true }
        setting.on = on
        store(setting, profile)
        startAfresh()
        if !on { system?.withdrawAll() }
        return true
    }

    public func set(_ choices: AlertChoices, for profile: UUID?, demo: Bool) {
        guard !demo else { return }
        var setting = stored[Self.name(profile)] ?? Setting()
        // What goes on already, of a kind wanted from now on, isn't news.
        if owner == Self.name(profile) { fresh.formUnion(choices.added(since: setting.choices)) }
        setting.choices = choices
        store(setting, profile)
    }

    private func store(_ setting: Setting, _ profile: UUID?) {
        stored[Self.name(profile)] = setting
        defaults.set(stored.compactMapValues { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }

    /// What the system allows, asked again: it can be changed in the system's settings at any time. Asks nobody anything.
    public func refreshAllowed(demo: Bool) async {
        guard !demo, features.isOn(.notifications), let system = open() else { return }
        allowed = await system.allowed()
    }

    /// Shows one now, so it can be seen that it works.
    public func showTest(_ profile: UUID?, demo: Bool) async {
        guard watches(profile, demo: demo), let system = open() else { return }
        await system.show(title: "Test notification", text: "This is how an alert from your house shows on this device.",
                          sound: true)
    }

    /// The feature is switched off: nothing more shows, and what was shown goes. The choices stay for another try.
    func stop() {
        startAfresh()
        if stored.values.contains(where: \.on) { open()?.withdrawAll() }
    }

    /// Reset This Device's Connection: as if never switched on.
    func reset() {
        stop()
        stored = [:]
        defaults.removeObject(forKey: Self.key)
    }

    /// At launch: the system has to know whom to tell that a notification was tapped.
    func start(demo: Bool) {
        guard !demo, features.isOn(.notifications), stored.values.contains(where: \.on) else { return }
        _ = open()
    }

    private func open() -> NotificationSystem? {
        if system == nil { system = makeSystem() }
        return system
    }

    private func startAfresh() {
        ledger = AlertLedger()
        fresh = Set(LedgerAlert.Kind.allCases)
        round = nil
    }

    // MARK: Taps

    func tapped() { taps += 1 }

    /// Whether a notification was tapped and no window has opened Alerts for it yet.
    public func takeTap() -> Bool {
        guard tapTaken < taps else { return false }
        tapTaken = taps
        return true
    }

    // MARK: Looking

    /// Looks at the alerts there are now and shows what is news. Every window may call it, as often as it likes.
    public func look(_ alerts: AlertsModel, profile: UUID?) async {
        await look(alerts, profile: profile, now: Date().timeIntervalSince1970)
    }

    func look(_ alerts: AlertsModel, profile: UUID?, now: Double) async {
        let indigo = alerts.indigo
        guard watches(profile, demo: indigo.isDemo), let system = open() else { return }
        if session != ObjectIdentifier(indigo) || owner != Self.name(profile) {
            session = ObjectIdentifier(indigo)
            owner = Self.name(profile)
            startAfresh()
        }
        // Not connected, or just connected: what is there may be old or half read.
        guard let number = indigo.freshRound else {
            round = nil
            return
        }
        if round?.number != number || (round?.since ?? 0) > now { round = (number, now) }
        guard let since = round?.since, now - since >= Self.settle else { return }
        if abs(now - lastTick) >= Self.every {
            lastTick = now
            alerts.tick += 1
        }
        var scanned: Set<LedgerAlert.Kind> = [.open, .battery, .error, .quiet]
        // Indigo's alerts only once the ones the plugin has now have been fetched.
        let version = alerts.plugin?.alertsVersion ?? 0
        if version == 0 || version == alerts.fetchedAlertsVersion { scanned.insert(.indigo) }
        let messages = ledger.decide(now, Self.all(alerts), scanned: scanned, choices: choices(profile),
                                     fresh: fresh.intersection(scanned))
        fresh.subtract(scanned)
        for message in messages {
            // The app sounds a critical alert by itself while it is open (`announceNewCritical`).
            await system.show(title: message.title, text: message.text, sound: message.level == .warning)
        }
    }

    /// Indigo's alerts and the app's own.
    static func all(_ alerts: AlertsModel) -> [LedgerAlert] {
        alerts.indigoAlerts.map {
            LedgerAlert(id: "indigo:" + $0.id, kind: .indigo, level: $0.level, title: $0.title, text: $0.message,
                        raised: $0.raised.timeIntervalSince1970, acknowledged: $0.isAcknowledged)
        } + (alerts.items.filter { $0.kind != .open } + alerts.openings).compactMap(LedgerAlert.init(home:))
    }
}

extension LedgerAlert {
    /// One of the app's own alerts; nil for an error in Indigo's log, which is only in the app's list.
    init?(home alert: HomeAlert) {
        let kind: Kind, level: IndigoAlert.Level
        switch alert.kind {
        case .open: (kind, level) = (.open, .warning)
        case .error: (kind, level) = (.error, .warning)
        case .battery: (kind, level) = (.battery, .info)
        case .quiet: (kind, level) = (.quiet, .info)
        case .log: return nil
        }
        // "Since …" moves with each change of the device and is in the title already.
        self.init(id: "\(kind.rawValue):\(alert.deviceID ?? 0)", kind: kind, level: level, title: alert.title,
                  text: kind == .open || kind == .quiet ? "" : alert.detail)
    }
}

/// The real ones. Made only when somebody switches notifications on (or has), never in the demo house.
@MainActor
final class SystemNotifications: NSObject, NotificationSystem, UNUserNotificationCenterDelegate {
    /// Nil outside a real app: in a test tool the notification center stops the process.
    static func make() -> NotificationSystem? {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return nil }
        return SystemNotifications()
    }

    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    func allowed() async -> HomeNotifications.Allowed {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied: return .no
        default: return .yes
        }
    }

    func ask() async -> Bool { (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false }

    func show(title: String, text: String, sound: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        if sound { content.sound = .default }
        content.threadIdentifier = "alerts"
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func withdrawAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// Also while the app is in front, which is most of the time these can show at all.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let opened = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async {
            if opened { HomeNotifications.shared.tapped() }
            done()
        }
    }
}
