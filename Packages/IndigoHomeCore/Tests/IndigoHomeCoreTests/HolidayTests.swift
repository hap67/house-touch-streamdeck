import XCTest
@testable import IndigoHomeCore

final class HolidayTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }

    private func on(_ y: Int, _ m: Int, _ d: Int) -> Holiday? {
        HolidayCalendar.active(on: HolidayDay(y, m, d), calendar: calendar)?.holiday
    }

    func testEaster() {
        let known: [(Int, Int, Int)] = [(2008, 3, 23), (2019, 4, 21), (2024, 3, 31), (2025, 4, 20),
                                        (2026, 4, 5), (2027, 3, 28), (2038, 4, 25), (2285, 3, 22)]
        for (y, m, d) in known {
            XCTAssertEqual(HolidayCalendar.easter(y), HolidayDay(y, m, d), "Easter \(y)")
        }
    }

    func testEasterWeek() {
        XCTAssertNil(on(2026, 3, 29))
        XCTAssertEqual(on(2026, 3, 30), .easter)
        XCTAssertEqual(on(2026, 4, 5), .easter)
        XCTAssertNil(on(2026, 4, 6))
    }

    func testFixedWindowsAndEdges() {
        XCTAssertEqual(on(2026, 12, 31), .newYear)
        XCTAssertEqual(on(2027, 1, 1), .newYear)
        XCTAssertNil(on(2027, 1, 2))
        XCTAssertNil(on(2026, 2, 6))
        XCTAssertEqual(on(2026, 2, 7), .valentines)
        XCTAssertEqual(on(2026, 2, 14), .valentines)
        XCTAssertNil(on(2026, 2, 15))
        XCTAssertEqual(on(2026, 3, 10), .stPatricks)
        XCTAssertEqual(on(2026, 3, 17), .stPatricks)
        XCTAssertNil(on(2026, 6, 27))
        XCTAssertEqual(on(2026, 6, 28), .july4)
        XCTAssertEqual(on(2026, 7, 5), .july4)
        XCTAssertNil(on(2026, 7, 6))
        XCTAssertNil(on(2026, 10, 14))
        XCTAssertEqual(on(2026, 10, 15), .halloween)
        XCTAssertEqual(on(2026, 10, 31), .halloween)
        XCTAssertNil(on(2026, 11, 30))     // Thanksgiving 2026 is Nov 26: its window ends Sunday Nov 29
        XCTAssertNil(on(2026, 12, 27))
        XCTAssertEqual(on(2026, 12, 1), .christmas)
        XCTAssertEqual(on(2026, 12, 26), .christmas)
    }

    func testThanksgivingAndVeterans() {
        XCTAssertEqual(on(2026, 11, 1), .thanksgiving)
        XCTAssertEqual(on(2026, 11, 10), .thanksgiving)
        XCTAssertEqual(on(2026, 11, 11), .veterans)            // the shorter window wins
        XCTAssertEqual(on(2026, 11, 12), .thanksgiving)
        XCTAssertEqual(on(2026, 11, 29), .thanksgiving)
        XCTAssertEqual(on(2025, 11, 30), .thanksgiving)        // 2025: Thanksgiving Nov 27, so to Nov 30
        let w = HolidayCalendar.active(on: HolidayDay(2026, 11, 19), calendar: calendar)
        XCTAssertEqual(w?.text, "Nov 1 \u{2013} Nov 29")
    }

    func testLongWeekends() {
        // 2026: Memorial Day May 25, Labor Day Sep 7.
        XCTAssertNil(on(2026, 5, 22))
        XCTAssertEqual(on(2026, 5, 23), .memorial)
        XCTAssertEqual(on(2026, 5, 25), .memorial)
        XCTAssertNil(on(2026, 5, 26))
        XCTAssertEqual(on(2026, 9, 5), .labor)
        XCTAssertEqual(on(2026, 9, 7), .labor)
        XCTAssertNil(on(2026, 9, 8))
        // 2027: Memorial Day May 31 (the last Monday is the 31st), Labor Day Sep 6.
        XCTAssertEqual(on(2027, 5, 29), .memorial)
        XCTAssertEqual(on(2027, 5, 31), .memorial)
        XCTAssertEqual(on(2027, 9, 4), .labor)
    }

    func testEasterOverlapsStPatricks() {
        // 2008: Easter Mar 23, so its week (Mar 17–23, 6 days) beats St. Patrick's (Mar 10–17, 7 days) on the 17th.
        XCTAssertEqual(on(2008, 3, 17), .easter)
        XCTAssertEqual(on(2008, 3, 16), .stPatricks)
    }

    func testSwitchedOffFallsThrough() {
        let w = HolidayCalendar.active(on: HolidayDay(2026, 11, 11), calendar: calendar) { $0 != .veterans }
        XCTAssertEqual(w?.holiday, .thanksgiving)
        XCTAssertNil(HolidayCalendar.active(on: HolidayDay(2026, 12, 5), calendar: calendar) { $0 != .christmas })
    }

    func testDateInTimeZone() {
        // 23:30 on Oct 14 in Chicago is already Oct 15 in UTC: the device's zone decides.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 23, minute: 30))!
        XCTAssertNil(HolidayCalendar.active(at: date, calendar: calendar))
        XCTAssertEqual(HolidayCalendar.active(at: date, calendar: utc)?.holiday, .halloween)
    }

    func testEveryHolidayHasThemes() {
        for holiday in Holiday.allCases {
            XCTAssertEqual(holiday.builtInThemes.count, holiday.isMajor ? 2 : 1, holiday.name)
            XCTAssertEqual(Set(holiday.builtInThemes.map(\.id)).count, holiday.builtInThemes.count)
        }
    }

    // MARK: - Store

    private func makeStore(_ args: [String] = []) -> (HolidayThemeStore, URL) {
        let suite = "HolidayTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        return (HolidayThemeStore(defaults: defaults, folder: folder, launchArguments: args), folder)
    }

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    func testStoreModes() {
        let (store, _) = makeStore()
        XCTAssertEqual(store.mode, .automatic)
        XCTAssertEqual(store.showing(at: date(2026, 12, 10), calendar: calendar)?.themeID, "christmas.holly")
        XCTAssertEqual(store.statusText(at: date(2026, 11, 19), calendar: calendar),
                       "Now: Thanksgiving (automatic, Nov 1 \u{2013} Nov 29)")
        XCTAssertEqual(store.statusText(at: date(2026, 8, 1), calendar: calendar), "Now: none")
        store.setOn(.christmas, false)
        XCTAssertNil(store.showing(at: date(2026, 12, 10), calendar: calendar))
        store.mode = .always
        store.alwaysHoliday = .halloween
        store.setTheme("halloween.spooky", for: .halloween)
        XCTAssertEqual(store.showing(at: date(2026, 8, 1), calendar: calendar),
                       HolidayShowing(holiday: .halloween, themeID: "halloween.spooky", reason: .always))
        store.mode = .off
        XCTAssertNil(store.showing(at: date(2026, 10, 31), calendar: calendar))
        store.developerHoliday = .easter
        XCTAssertEqual(store.showing(at: date(2026, 10, 31), calendar: calendar)?.themeID, "easter.eggs")
    }

    func testStoreUnknownThemeFallsBack() {
        let (store, _) = makeStore()
        store.setTheme("christmas.nonsense", for: .christmas)
        XCTAssertEqual(store.theme(for: .christmas), "christmas.holly")
        store.setTheme(HolidayThemeStore.imported, for: .christmas)    // no image yet
        XCTAssertEqual(store.theme(for: .christmas), "christmas.holly")
    }

    func testStoreImportedImages() throws {
        let (store, folder) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.importImage(Data([1, 2, 3]), for: .easter, dark: false)
        XCTAssertEqual(store.theme(for: .easter), HolidayThemeStore.imported)
        try store.importImage(Data([4]), for: .easter, dark: true)
        XCTAssertTrue(store.hasImported(.easter, dark: true))
        store.removeImported(.easter, darkOnly: true)
        XCTAssertFalse(store.hasImported(.easter, dark: true))
        XCTAssertEqual(store.theme(for: .easter), HolidayThemeStore.imported)
        store.removeImported(.easter)
        XCTAssertFalse(store.hasImported(.easter, dark: false))
        XCTAssertEqual(store.theme(for: .easter), "easter.eggs")
    }

    func testStoreSettingsPersist() {
        let suite = "HolidayTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let a = HolidayThemeStore(defaults: defaults)
        a.mode = .always
        a.alwaysHoliday = .july4
        a.setOn(.labor, false)
        a.setTheme("july4.fireworks", for: .july4)
        let b = HolidayThemeStore(defaults: defaults)
        XCTAssertEqual(b.mode, .always)
        XCTAssertEqual(b.alwaysHoliday, .july4)
        XCTAssertFalse(b.isOn(.labor))
        XCTAssertEqual(b.theme(for: .july4), "july4.fireworks")
    }

    func testLaunchArgument() {
        XCTAssertEqual(makeStore(["-IndigoHomeHoliday", "christmas:2"]).0.showing(at: date(2026, 8, 1), calendar: calendar)?.themeID,
                       "christmas.winter")
        XCTAssertEqual(makeStore(["-IndigoHomeHoliday", "halloween:spooky"]).0.showing(at: date(2026, 8, 1), calendar: calendar)?.themeID,
                       "halloween.spooky")
        XCTAssertEqual(makeStore(["-IndigoHomeHoliday", "easter"]).0.showing(at: date(2026, 8, 1), calendar: calendar)?.holiday, .easter)
        let off = makeStore(["-IndigoHomeHoliday", "off"]).0
        XCTAssertNil(off.showing(at: date(2026, 11, 20), calendar: calendar), "off shows nothing, even on Thanksgiving's days")
        XCTAssertEqual(off.mode, .automatic, "off is for this launch only; the saved mode is untouched")
        off.mode = .automatic
        XCTAssertEqual(off.showing(at: date(2026, 11, 20), calendar: calendar)?.holiday, .thanksgiving,
                       "Choosing a mode in Settings ends the launch's off")
    }

    /// Launch arguments never write the device's own settings: every form of `-IndigoHomeHoliday`, then a
    /// launch without it, finds the settings as they were (a saved Always / Valentine's here).
    func testLaunchArgumentNeverSaves() {
        for value in ["off", "christmas", "christmas:1", "christmas:2", "christmas:winter", "christmas:imported", "halloween:spooky",
                      "nonsense", "off:2"] {
            let suite = "HolidayTests-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let saved = HolidayThemeStore(defaults: defaults)
            saved.mode = .always
            saved.alwaysHoliday = .valentines
            saved.setTheme("christmas.holly", for: .christmas)
            let before = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("holiday") }.mapValues { "\($0)" }

            let launched = HolidayThemeStore(defaults: defaults, launchArguments: ["-IndigoHomeHoliday", value])
            XCTAssertEqual(launched.mode, .always, value)
            let after = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("holiday") }.mapValues { "\($0)" }
            XCTAssertEqual(after, before, "-IndigoHomeHoliday \(value) changed the saved settings")

            let next = HolidayThemeStore(defaults: defaults)
            XCTAssertEqual(next.mode, .always, value)
            XCTAssertEqual(next.alwaysHoliday, .valentines, value)
            XCTAssertEqual(next.theme(for: .christmas), "christmas.holly", value)
            XCTAssertEqual(next.showing(at: date(2026, 8, 1), calendar: calendar)?.holiday, .valentines, value)
        }
    }
}
