import Foundation

/// The holidays the app decorates for (owner, 19 November 2026), with the same dates and windows as the
/// local-dashboard project's displays (its D43): each holiday shows for a window of days, and where two
/// windows overlap the shorter one wins (Veterans Day inside the Thanksgiving weeks).
public enum Holiday: String, CaseIterable, Identifiable, Codable, Sendable {
    case newYear = "newyear"
    case valentines
    case stPatricks = "stpatricks"
    case easter
    case memorial
    case july4
    case labor
    case halloween
    case veterans
    case thanksgiving
    case christmas

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .newYear: return "New Year\u{2019}s"
        case .valentines: return "Valentine\u{2019}s Day"
        case .stPatricks: return "St. Patrick\u{2019}s Day"
        case .easter: return "Easter"
        case .memorial: return "Memorial Day"
        case .july4: return "Fourth of July"
        case .labor: return "Labor Day"
        case .halloween: return "Halloween"
        case .veterans: return "Veterans Day"
        case .thanksgiving: return "Thanksgiving"
        case .christmas: return "Christmas"
        }
    }

    /// Major holidays have two built-in themes, minor ones one.
    public var isMajor: Bool {
        switch self {
        case .newYear, .july4, .halloween, .thanksgiving, .christmas: return true
        default: return false
        }
    }

    /// When it shows, in words, for Settings.
    public var when: String {
        switch self {
        case .newYear: return "Dec 31 and Jan 1"
        case .valentines: return "Feb 7\u{2013}14"
        case .stPatricks: return "Mar 10\u{2013}17"
        case .easter: return "The week up to Easter Sunday"
        case .memorial, .labor: return "The long weekend"
        case .july4: return "Jun 28 \u{2013} Jul 5"
        case .halloween: return "Oct 15\u{2013}31"
        case .veterans: return "Nov 11"
        case .thanksgiving: return "Nov 1 to the Sunday after Thanksgiving"
        case .christmas: return "Dec 1\u{2013}26"
        }
    }

    /// The built-in themes, in the order Settings lists them; the first is the default.
    public var builtInThemes: [HolidayThemeInfo] {
        func t(_ key: String, _ name: String) -> HolidayThemeInfo { HolidayThemeInfo(id: "\(rawValue).\(key)", name: name, holiday: self) }
        switch self {
        case .newYear: return [t("confetti", "Balloons and Confetti"), t("midnight", "Midnight Clocks")]
        case .valentines: return [t("hearts", "Hearts")]
        case .stPatricks: return [t("shamrocks", "Shamrocks")]
        case .easter: return [t("eggs", "Easter Eggs")]
        case .memorial: return [t("flags", "Flags")]
        case .july4: return [t("stars", "Stars and Stripes"), t("fireworks", "Fireworks")]
        case .labor: return [t("pennants", "Pennants")]
        case .halloween: return [t("pumpkins", "Pumpkins and Bats"), t("spooky", "Ghosts and Black Cats")]
        case .veterans: return [t("stars", "Stars")]
        case .thanksgiving: return [t("leaves", "Leaves and Acorns"), t("harvest", "Turkey and Wheat")]
        case .christmas: return [t("holly", "Holly and Ornaments"), t("winter", "Trees, Presents and Snowmen")]
        }
    }
}

/// One built-in theme: its id (`christmas.holly`) names the drawing in the views.
public struct HolidayThemeInfo: Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let holiday: Holiday
}

/// A calendar day (no time), compared as year, month, day.
public struct HolidayDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(_ year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }

    public static func < (a: HolidayDay, b: HolidayDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Noon on this day in the calendar's time zone (noon, so a shift of days never lands on a DST edge).
    func date(_ calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? Date()
    }

    func adding(days: Int, _ calendar: Calendar) -> HolidayDay {
        HolidayDay(calendar.date(byAdding: .day, value: days, to: date(calendar)) ?? date(calendar), calendar: calendar)
    }

    /// Mon 1 … Sun 7.
    func weekday(_ calendar: Calendar) -> Int {
        let sundayFirst = calendar.component(.weekday, from: date(calendar))   // 1 = Sunday
        return sundayFirst == 1 ? 7 : sundayFirst - 1
    }

    /// "Nov 1", for the Settings page.
    public var short: String {
        let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(names[max(0, min(11, month - 1))]) \(day)"
    }
}

/// A holiday's window: first and last day, both shown.
public struct HolidayWindow: Hashable, Sendable {
    public let holiday: Holiday
    public let first: HolidayDay
    public let last: HolidayDay

    public func contains(_ day: HolidayDay) -> Bool { first <= day && day <= last }

    /// Days from first to last (0 for a one-day window), for the shorter-wins rule.
    func length(_ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: first.date(calendar), to: last.date(calendar)).day ?? 0
    }

    /// "Nov 1 – Nov 30", or "Nov 11" for one day.
    public var text: String { first == last ? first.short : "\(first.short) \u{2013} \(last.short)" }
}

/// Which holiday is on, by date. The calendar is Gregorian in the device's time zone unless a test says otherwise.
public enum HolidayCalendar {
    public static var deviceCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// Easter Sunday (Gregorian; the anonymous algorithm, as local-dashboard's `Holidays::easter`).
    public static func easter(_ y: Int) -> HolidayDay {
        let a = y % 19, b = y / 100, c = y % 100
        let d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = ((h + l - 7 * m + 114) % 31) + 1
        return HolidayDay(y, month, day)
    }

    /// The nth given weekday (Mon 1 … Sun 7) of a month.
    static func nth(_ year: Int, _ month: Int, weekday: Int, _ n: Int, _ calendar: Calendar) -> HolidayDay {
        let first = HolidayDay(year, month, 1)
        let offset = (weekday - first.weekday(calendar) + 7) % 7
        return HolidayDay(year, month, 1 + offset + 7 * (n - 1))
    }

    /// The last Monday of a month.
    static func lastMonday(_ year: Int, _ month: Int, _ calendar: Calendar) -> HolidayDay {
        let next = month == 12 ? HolidayDay(year + 1, 1, 1) : HolidayDay(year, month + 1, 1)
        let last = next.adding(days: -1, calendar)
        return last.adding(days: -(last.weekday(calendar) - 1), calendar)
    }

    /// Every window that can touch a day of this year (New Year's twice: the one ending on Jan 1 and the
    /// one starting on Dec 31).
    public static func windows(year: Int, calendar: Calendar = deviceCalendar) -> [HolidayWindow] {
        let easter = easter(year)
        let thanks = nth(year, 11, weekday: 4, 4, calendar)
        let memorial = lastMonday(year, 5, calendar)
        let labor = nth(year, 9, weekday: 1, 1, calendar)
        func w(_ h: Holiday, _ a: HolidayDay, _ b: HolidayDay) -> HolidayWindow { HolidayWindow(holiday: h, first: a, last: b) }
        return [
            w(.newYear, HolidayDay(year - 1, 12, 31), HolidayDay(year, 1, 1)),
            w(.newYear, HolidayDay(year, 12, 31), HolidayDay(year + 1, 1, 1)),
            w(.valentines, HolidayDay(year, 2, 7), HolidayDay(year, 2, 14)),
            w(.stPatricks, HolidayDay(year, 3, 10), HolidayDay(year, 3, 17)),
            w(.easter, easter.adding(days: -6, calendar), easter),
            w(.memorial, memorial.adding(days: -2, calendar), memorial),
            w(.july4, HolidayDay(year, 6, 28), HolidayDay(year, 7, 5)),
            w(.labor, labor.adding(days: -2, calendar), labor),
            w(.halloween, HolidayDay(year, 10, 15), HolidayDay(year, 10, 31)),
            w(.veterans, HolidayDay(year, 11, 11), HolidayDay(year, 11, 11)),
            w(.thanksgiving, HolidayDay(year, 11, 1), thanks.adding(days: 3, calendar)),
            w(.christmas, HolidayDay(year, 12, 1), HolidayDay(year, 12, 26)),
        ]
    }

    /// The holiday on a day, skipping the ones switched off; the shorter window wins an overlap.
    public static func active(on day: HolidayDay, calendar: Calendar = deviceCalendar,
                              isOn: (Holiday) -> Bool = { _ in true }) -> HolidayWindow? {
        var best: HolidayWindow?
        var bestLength = Int.max
        for window in windows(year: day.year, calendar: calendar) where window.contains(day) && isOn(window.holiday) {
            let length = window.length(calendar)
            if length < bestLength {
                best = window
                bestLength = length
            }
        }
        return best
    }

    public static func active(at date: Date, calendar: Calendar = deviceCalendar,
                              isOn: (Holiday) -> Bool = { _ in true }) -> HolidayWindow? {
        active(on: HolidayDay(date, calendar: calendar), calendar: calendar, isOn: isOn)
    }

    /// This year's window for one holiday (the one nearest the day, for New Year's).
    public static func window(of holiday: Holiday, near day: HolidayDay, calendar: Calendar = deviceCalendar) -> HolidayWindow? {
        let all = windows(year: day.year, calendar: calendar).filter { $0.holiday == holiday }
        return all.first { $0.contains(day) } ?? all.first { $0.last >= day } ?? all.last
    }
}
