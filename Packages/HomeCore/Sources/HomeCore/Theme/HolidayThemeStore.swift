import Foundation
import Observation

/// How holiday themes are chosen on this device.
public enum HolidayMode: String, CaseIterable, Identifiable, Sendable {
    /// No holiday themes.
    case off
    /// By date (the default): the holiday whose window today is in, if it is switched on.
    case automatic
    /// One chosen holiday, whatever the date (local-dashboard's manual mode).
    case always

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .automatic: return "Automatic (by date)"
        case .always: return "Always Show One"
        }
    }
}

/// What is showing right now, and why.
public struct HolidayShowing: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case automatic(HolidayWindow)
        case always
        case tryOut
        case developer
    }

    public let holiday: Holiday
    /// A built-in theme's id (`christmas.holly`) or `HolidayThemeStore.imported`.
    public let themeID: String
    public let reason: Reason

    public init(holiday: Holiday, themeID: String, reason: Reason) {
        self.holiday = holiday
        self.themeID = themeID
        self.reason = reason
    }
}

/// Holiday themes, per device (owner, 19 November 2026: "Holiday themes (dark and light) for the app"):
/// off, automatic by date, or always one holiday; each holiday on or off and its theme, built-in or an image
/// the person imported. Imported images are kept in Application Support/HolidayThemes on this device only
/// (no sharing yet). Developer mode and `-IndigoHomeHoliday christmas:1` can show any holiday for a look.
@Observable
public final class HolidayThemeStore {
    public static let shared = HolidayThemeStore(launchArguments: ProcessInfo.processInfo.arguments)

    /// The theme id that means "the person's own image".
    public static let imported = "imported"

    private enum Keys {
        static let mode = "holidayMode"
        static let always = "holidayAlways"
        static let off = "holidaysOff"
        static let themes = "holidayThemes"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let folder: URL

    /// Choosing a mode (in Settings) also ends a launch's `-IndigoHomeHoliday off`, so the choice shows.
    public var mode: HolidayMode {
        didSet {
            defaults.set(mode.rawValue, forKey: Keys.mode)
            launchOff = false
        }
    }
    /// The holiday "Always Show One" shows.
    public var alwaysHoliday: Holiday { didSet { defaults.set(alwaysHoliday.rawValue, forKey: Keys.always) } }
    /// Holidays switched off for automatic mode.
    public private(set) var switchedOff: Set<Holiday> {
        didSet { defaults.set(switchedOff.map(\.rawValue).sorted(), forKey: Keys.off) }
    }
    /// The theme chosen for each holiday (missing: its first built-in theme).
    public private(set) var chosen: [Holiday: String] {
        didSet { defaults.set(Dictionary(uniqueKeysWithValues: chosen.map { ($0.key.rawValue, $0.value) }), forKey: Keys.themes) }
    }

    /// Developer mode (and the launch argument): show this holiday whatever the settings say. Not saved.
    public var developerHoliday: Holiday?
    /// With `developerHoliday`: which theme (nil: the one chosen for it).
    public var developerTheme: String?
    /// Developer mode: pretend today is this date for automatic mode. Not saved.
    public var developerDate: Date?
    /// `-IndigoHomeHoliday off`: no theme for this launch. Not saved: launch arguments never change the
    /// device's own settings (before, `off` set `mode` and so saved Off for every later launch).
    public private(set) var launchOff = false

    /// "Try for 2 minutes" from the Settings page.
    public private(set) var tryOut: HolidayShowing?
    @ObservationIgnored private var tryOutTask: Task<Void, Never>?

    /// Changes whenever an imported image is added or removed, so views reload it.
    public private(set) var importedVersion = 0

    public init(defaults: UserDefaults = .standard, folder: URL? = nil, launchArguments: [String] = []) {
        self.defaults = defaults
        self.folder = folder ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("HolidayThemes", isDirectory: true)
        mode = HolidayMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .automatic
        alwaysHoliday = Holiday(rawValue: defaults.string(forKey: Keys.always) ?? "") ?? .christmas
        switchedOff = Set((defaults.stringArray(forKey: Keys.off) ?? []).compactMap(Holiday.init(rawValue:)))
        var themes: [Holiday: String] = [:]
        for (key, value) in (defaults.dictionary(forKey: Keys.themes) as? [String: String]) ?? [:] {
            if let holiday = Holiday(rawValue: key) { themes[holiday] = value }
        }
        chosen = themes
        if let index = launchArguments.firstIndex(of: "-IndigoHomeHoliday"), index + 1 < launchArguments.count {
            applyLaunch(launchArguments[index + 1])
        }
    }

    // MARK: - Per holiday

    public func isOn(_ holiday: Holiday) -> Bool { !switchedOff.contains(holiday) }

    public func setOn(_ holiday: Holiday, _ on: Bool) {
        if on { switchedOff.remove(holiday) } else { switchedOff.insert(holiday) }
    }

    /// The theme a holiday shows: the chosen one if it still exists (an imported image that was removed
    /// falls back), otherwise its first built-in.
    public func theme(for holiday: Holiday) -> String {
        resolve(chosen[holiday], for: holiday)
    }

    public func setTheme(_ id: String, for holiday: Holiday) {
        chosen[holiday] = id
    }

    private func resolve(_ id: String?, for holiday: Holiday) -> String {
        let builtIn = holiday.builtInThemes
        if let id {
            if id == Self.imported, hasImported(holiday, dark: false) { return id }
            if builtIn.contains(where: { $0.id == id }) { return id }
        }
        return builtIn.first?.id ?? ""
    }

    // MARK: - What shows

    /// What shows at this moment (pass `ServerSettings.now()`), or nil.
    public func showing(at now: Date, calendar: Calendar = HolidayCalendar.deviceCalendar) -> HolidayShowing? {
        if let holiday = developerHoliday {
            return HolidayShowing(holiday: holiday, themeID: resolve(developerTheme ?? chosen[holiday], for: holiday), reason: .developer)
        }
        if let tryOut { return tryOut }
        if launchOff { return nil }
        switch mode {
        case .off:
            return nil
        case .always:
            return HolidayShowing(holiday: alwaysHoliday, themeID: theme(for: alwaysHoliday), reason: .always)
        case .automatic:
            guard let window = HolidayCalendar.active(at: developerDate ?? now, calendar: calendar, isOn: isOn) else { return nil }
            return HolidayShowing(holiday: window.holiday, themeID: theme(for: window.holiday), reason: .automatic(window))
        }
    }

    /// "Now: Thanksgiving (automatic, Nov 1 – Nov 30)" or "Now: none".
    public func statusText(at now: Date, calendar: Calendar = HolidayCalendar.deviceCalendar) -> String {
        guard let showing = showing(at: now, calendar: calendar) else { return "Now: none" }
        let why: String
        switch showing.reason {
        case .automatic(let window): why = "automatic, \(window.text)"
        case .always: why = "always"
        case .tryOut: why = "trying it out"
        case .developer: why = "developer mode"
        }
        return "Now: \(showing.holiday.name) (\(why))"
    }

    /// Shows a theme everywhere for two minutes, then goes back to the settings.
    @MainActor
    public func tryFor(_ holiday: Holiday, theme: String, seconds: Double = 120) {
        tryOutTask?.cancel()
        tryOut = HolidayShowing(holiday: holiday, themeID: resolve(theme, for: holiday), reason: .tryOut)
        tryOutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.tryOut = nil
        }
    }

    @MainActor
    public func endTryOut() {
        tryOutTask?.cancel()
        tryOut = nil
    }

    // MARK: - Imported images

    public func importedURL(_ holiday: Holiday, dark: Bool) -> URL {
        folder.appendingPathComponent("\(holiday.rawValue)-\(dark ? "dark" : "light")")
    }

    public func hasImported(_ holiday: Holiday, dark: Bool) -> Bool {
        FileManager.default.fileExists(atPath: importedURL(holiday, dark: dark).path)
    }

    /// Keeps an image (PNG, JPEG, HEIC…, as picked) for a holiday; Light, or the separate one for Dark mode.
    public func importImage(_ data: Data, for holiday: Holiday, dark: Bool) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: importedURL(holiday, dark: dark), options: .atomic)
        if !dark { chosen[holiday] = Self.imported }
        importedVersion += 1
    }

    /// Removes a holiday's imported images (both, or only the Dark mode one); the holiday goes back to its
    /// first built-in theme when the main one goes.
    public func removeImported(_ holiday: Holiday, darkOnly: Bool = false) {
        try? FileManager.default.removeItem(at: importedURL(holiday, dark: true))
        if !darkOnly {
            try? FileManager.default.removeItem(at: importedURL(holiday, dark: false))
            if chosen[holiday] == Self.imported { chosen[holiday] = nil }
        }
        importedVersion += 1
    }

    // MARK: - Launch argument

    /// `-IndigoHomeHoliday christmas:2` (the second built-in theme), `christmas:winter`, `christmas:imported`,
    /// `christmas` (its chosen theme), or `off`; for screenshots.
    func applyLaunch(_ value: String) {
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return }
        if first == "off" {
            launchOff = true
            return
        }
        guard let holiday = Holiday(rawValue: first) else { return }
        developerHoliday = holiday
        guard parts.count > 1 else { return }
        let themes = holiday.builtInThemes
        if let n = Int(parts[1]), n >= 1, n <= themes.count {
            developerTheme = themes[n - 1].id
        } else if parts[1] == Self.imported {
            developerTheme = Self.imported
        } else {
            developerTheme = "\(holiday.rawValue).\(parts[1])"
        }
    }
}
