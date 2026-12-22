import XCTest
@testable import IndigoHomeCore

final class DashboardThemeTests: XCTestCase {
    private func exists(_ ids: Set<String>) -> (String) -> Bool { { BuiltInThemes.ids.contains($0) || ids.contains($0) } }

    // MARK: Contrast

    func testContrastRatioMatchesWCAG() {
        let black = ThemeColor(hex: "#000000")!, white = ThemeColor(hex: "#FFFFFF")!
        XCTAssertEqual(ThemeContrast.ratio(black, white), 21, accuracy: 0.01)
        XCTAssertEqual(ThemeContrast.ratio(white, white), 1, accuracy: 0.001)
        // A known pair: #777777 on white is 4.48 to 1, just under AA.
        XCTAssertEqual(ThemeContrast.ratio(ThemeColor(hex: "#777777")!, white), 4.48, accuracy: 0.01)
        XCTAssertEqual(ThemeContrast.ratio(white, ThemeColor(hex: "#767676")!), 4.54, accuracy: 0.01)
    }

    func testHexRoundTrip() {
        XCTAssertEqual(ThemeColor(hex: "#1a3F8f")?.hex, "#1A3F8F")
        XCTAssertEqual(ThemeColor(hex: "F4EFE4")?.hex, "#F4EFE4")
        XCTAssertNil(ThemeColor(hex: "#12345"))
        XCTAssertNil(ThemeColor(hex: "#GGGGGG"))
    }

    func testEveryBuiltInIsReadableInLightAndDark() {
        for theme in BuiltInThemes.all {
            XCTAssertEqual(theme.contrastProblems.map(\.sentence), [], theme.name)
            XCTAssertFalse(theme.mixesRedAndGreen, theme.name)
            XCTAssertEqual(theme.checks.filter { !$0.dark }.count, theme.checks.filter(\.dark).count)
        }
    }

    func testGroupTitlesUseTheAccentOnlyWhereItCanBeRead() {
        // High Contrast's accent can't be read on a dark group (about 2 to 1), so that title is in the words colour.
        let hc = BuiltInThemes.highContrast
        XCTAssertFalse(hc.groupTitleUsesAccent(.dark, dark: false))
        XCTAssertFalse(hc.groupTitleUsesAccent(.dark, dark: true))
        XCTAssertTrue(hc.groupTitleUsesAccent(.grey, dark: false))
        // Standard has no accent: every title in the words colour, as before themes.
        for g in ThemeGroupColor.allCases {
            XCTAssertFalse(BuiltInThemes.standard.groupTitleUsesAccent(g, dark: false))
        }
        // A custom theme made from Standard gets the blue accent: unreadable on a dark group, so not used there,
        // and the check measures the colour drawn, so it passes.
        let custom = BuiltInThemes.standard.duplicate(named: "New Theme")
        XCTAssertFalse(custom.groupTitleUsesAccent(.dark, dark: false))
        XCTAssertEqual(custom.contrastProblems.map(\.sentence), [])
        // The check measures the colour drawn: a dark group's title check reads the words colour's ratio.
        for theme in BuiltInThemes.all + [custom] {
            for dark in [false, true] {
                let v = ThemeSystemColors.filled(theme.variant(dark: dark), dark: dark)
                let fill = v.groups[.dark]!.over(v.page!, opacity: ThemeGroupColor.dark.opacity)
                let drawn = theme.groupTitleUsesAccent(.dark, dark: dark) ? v.accent! : v.text!
                let check = theme.checks.first { $0.dark == dark && $0.what == "titles on dark groups" }!
                XCTAssertLessThanOrEqual(check.ratio, ThemeContrast.ratio(fill, drawn) + 0.001, theme.name)
            }
        }
    }

    func testStandardIsTheSystemLook() {
        let s = BuiltInThemes.standard
        XCTAssertEqual(s.light, ThemeVariant())
        XCTAssertEqual(s.dark, ThemeVariant())
        XCTAssertNil(s.cornerRadius)
        XCTAssertFalse(s.rounded || s.largeNumbers || s.heavyText)
    }

    @MainActor
    func testUnreadableThemeCantBeSaved() {
        var theme = BuiltInThemes.paper.duplicate(named: "Gray on gray")
        theme.light.text = ThemeColor(hex: "#B0B0B0")
        XCTAssertFalse(theme.contrastProblems.isEmpty)
        XCTAssertTrue(theme.contrastProblems.contains { $0.what == "words on panels" && !$0.dark })
        XCTAssertFalse(ThemeStore.shared.save(theme))
        XCTAssertFalse(ThemeStore.shared.save(BuiltInThemes.wallPanel), "A built-in can't be overwritten")
    }

    func testGlassIsMeasuredOverEachEndOfTheGradient() {
        var theme = BuiltInThemes.glass.duplicate(named: "Glass 2")
        // Light words on a light glass over a dark top: the light end makes them unreadable.
        theme.dark.page2 = ThemeColor(hex: "#F2F2F7")
        XCTAssertTrue(theme.contrastProblems.contains { $0.dark && $0.what == "words on the page" })
    }

    func testRedBesideGreenIsNoticed() {
        var theme = BuiltInThemes.paper.duplicate(named: "Xmas")
        theme.light.accent = ThemeColor(hex: "#D02020")
        XCTAssertFalse(theme.mixesRedAndGreen)
        theme.light.groups[.blue] = ThemeColor(hex: "#20A040")
        XCTAssertTrue(theme.mixesRedAndGreen)
        XCTAssertFalse(ThemePalette.swatches.contains { ThemePalette.isRed($0.color) || ThemePalette.isGreen($0.color) })
    }

    // MARK: Which theme shows

    func testPrecedenceProfileThenDashboardThenHouseThenStandard() {
        let all = exists(["mine"])
        func pick(_ levels: ThemeLevels) -> String { ThemeResolver.resolve(levels, isNight: false, increaseContrast: false, exists: all) }
        XCTAssertEqual(pick(ThemeLevels()), BuiltInThemes.standardID)
        XCTAssertEqual(pick(ThemeLevels(house: "paper")), "paper")
        XCTAssertEqual(pick(ThemeLevels(dashboard: "glass", house: "paper")), "glass")
        // The profile's own theme wins over the dashboard's (owner's correction, 19 November 2026).
        XCTAssertEqual(pick(ThemeLevels(dashboard: "glass", profile: "mine", house: "paper")), "mine")
        // A deleted theme passes the choice down.
        XCTAssertEqual(pick(ThemeLevels(dashboard: "gone", profile: "gone too", house: "paper")), "paper")
        XCTAssertEqual(pick(ThemeLevels(house: "gone")), BuiltInThemes.standardID)
    }

    func testNightThemes() {
        let all = exists([])
        func pick(_ levels: ThemeLevels, night: Bool) -> String {
            ThemeResolver.resolve(levels, isNight: night, increaseContrast: false, exists: all)
        }
        let house = ThemeLevels(house: "paper", houseNight: "wallPanel")
        XCTAssertEqual(pick(house, night: false), "paper")
        XCTAssertEqual(pick(house, night: true), "wallPanel")
        let dash = ThemeLevels(dashboard: "glass", dashboardNight: "wallPanel", house: "paper")
        XCTAssertEqual(pick(dash, night: false), "glass")
        XCTAssertEqual(pick(dash, night: true), "wallPanel")
        // A dashboard with only a night theme leaves the day to the house.
        let nightOnly = ThemeLevels(dashboardNight: "wallPanel", house: "paper")
        XCTAssertEqual(pick(nightOnly, night: false), "paper")
        XCTAssertEqual(pick(nightOnly, night: true), "wallPanel")
        // A profile's theme, with its own night theme, wins day and night.
        let profile = ThemeLevels(dashboard: "glass", dashboardNight: "glass", profile: "paper", profileNight: "highContrast")
        XCTAssertEqual(pick(profile, night: false), "paper")
        XCTAssertEqual(pick(profile, night: true), "highContrast")
        // A profile theme without a night theme stays all night (the dashboard's night doesn't break in).
        XCTAssertEqual(pick(ThemeLevels(dashboardNight: "wallPanel", profile: "paper"), night: true), "paper")
        // A deleted night theme falls back to that level's day theme.
        XCTAssertEqual(pick(ThemeLevels(house: "paper", houseNight: "gone"), night: true), "paper")
    }

    func testIncreaseContrastAlwaysGivesHighContrast() {
        let levels = ThemeLevels(dashboard: "glass", profile: "paper", house: "wallPanel")
        XCTAssertEqual(ThemeResolver.resolve(levels, isNight: true, increaseContrast: true, exists: exists([])),
                       BuiltInThemes.highContrastID)
    }

    func testDayOrNight() {
        XCTAssertFalse(ThemeResolver.isNight(darkness: nil, isDaylight: nil))
        XCTAssertFalse(ThemeResolver.isNight(darkness: nil, isDaylight: "true"))
        XCTAssertTrue(ThemeResolver.isNight(darkness: nil, isDaylight: "False"))
        // The plugin's sun times win over the variable.
        XCTAssertFalse(ThemeResolver.isNight(darkness: 0.2, isDaylight: "false"))
        XCTAssertTrue(ThemeResolver.isNight(darkness: 0.8, isDaylight: "true"))
        // Developer mode wins over both.
        XCTAssertTrue(ThemeResolver.isNight(darkness: 0, isDaylight: "true", developer: true))
        XCTAssertFalse(ThemeResolver.isNight(darkness: 1, isDaylight: "false", developer: false))
    }

    // MARK: Files

    func testDocumentRoundTripKeepsUnknownFields() throws {
        let profile = UUID()
        let text = """
        {"houseDefault": "paper", "houseNight": "wallPanel", "future": {"a": 1},
         "profiles": {"\(profile.uuidString)": "glass"}, "profileNights": {"\(profile.uuidString)": "wallPanel"},
         "themes": [
           {"id": "c1", "name": "Mine", "cornerRadius": 9, "rounded": true, "sparkle": true,
            "light": {"page": "#F4EFE4", "page2": "#EADFF5", "text": "#2B261F", "glass": true, "panelOpacity": 0.5,
                      "groups": {"blue": "#4A6FA5", "teal": "#00AAAA"}, "shine": 2},
            "dark": {"page": "#000000"}},
           {"id": "standard", "name": "Hijack"},
           "not a theme"
         ]}
        """
        let doc = try XCTUnwrap(ThemeDocument(data: Data(text.utf8)))
        XCTAssertEqual(doc.houseDefault, "paper")
        XCTAssertEqual(doc.houseNight, "wallPanel")
        XCTAssertEqual(doc.profiles[profile], "glass")
        XCTAssertEqual(doc.profileNights[profile], "wallPanel")
        XCTAssertEqual(doc.themes.count, 1)
        let mine = doc.themes[0]
        XCTAssertEqual(mine.cornerRadius, 9)
        XCTAssertTrue(mine.rounded)
        XCTAssertEqual(mine.light.page2?.hex, "#EADFF5")
        XCTAssertTrue(mine.light.glass)
        XCTAssertEqual(mine.light.panelOpacity, 0.5)
        XCTAssertEqual(mine.light.groups[.blue]?.hex, "#4A6FA5")
        XCTAssertEqual(doc.theme("standard")?.name, "Standard", "A custom theme can't take a built-in's id")

        let again = try XCTUnwrap(ThemeDocument(data: try doc.encoded()))
        XCTAssertEqual(again, doc)
        let json = again.json.object!
        XCTAssertEqual(json["future"], .object(["a": .number(1)]))
        let themes = json["themes"]!.array!
        XCTAssertEqual(themes.count, 3, "Unreadable entries are written back")
        let first = themes[0].object!
        XCTAssertEqual(first["sparkle"], .bool(true))
        XCTAssertEqual(first["light"]!.object!["shine"], .number(2))
    }

    func testDashboardKeepsItsThemes() throws {
        var screen = ScreenDocument(name: "Evening")
        screen.theme = "wallPanel"
        screen.nightTheme = "highContrast"
        let back = try XCTUnwrap(ScreenDocument(data: try screen.encoded()))
        XCTAssertEqual(back.theme, "wallPanel")
        XCTAssertEqual(back.nightTheme, "highContrast")
        XCTAssertNil(ScreenDocument(name: "Plain").json.object!["theme"], "No theme field unless one is chosen")
    }

    func testDuplicateFillsInSystemColours() {
        let copy = BuiltInThemes.standard.duplicate(named: "Mine")
        XCTAssertNotEqual(copy.id, BuiltInThemes.standardID)
        XCTAssertFalse(copy.isBuiltIn)
        XCTAssertEqual(copy.light.page?.hex, "#F2F2F7")
        XCTAssertEqual(copy.dark.panel?.hex, "#1C1C1E")
        XCTAssertEqual(copy.cornerRadius, 14)
        XCTAssertTrue(copy.contrastProblems.isEmpty)
    }
}
