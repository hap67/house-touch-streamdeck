import XCTest
@testable import IndigoHomeCore

/// Duplicate (owner, 17 December 2026: "I made an office Dashboard today on Robin's profile, but it's not on mine").
final class DashboardCopyTests: XCTestCase {
    private func office() -> ScreenDocument {
        var screen = ScreenDocument(name: "Office", symbol: "desktopcomputer")
        screen.version = 7
        screen.theme = "paper"
        screen.profiles = [UUID()]
        screen.widgets = [ScreenWidget(type: "device", target: .number(12), w: 2, h: 1),
                          ScreenWidget(type: "group", x: 0, y: 2, w: 4, h: 2, settings: ["linked": .string("g1")])]
        screen.extra["comesLater"] = .string("kept")
        return screen
    }

    func testACopyIsADashboardOfItsOwn() {
        let original = office()
        let mine = UUID()
        let copy = original.duplicate(named: " Office Copy ", profiles: [mine])
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(copy.name, "Office Copy")
        XCTAssertEqual(copy.version, 0, "shared as a new dashboard")
        XCTAssertEqual(copy.profiles, [mine])
        XCTAssertEqual(copy.widgets, original.widgets, "linked groups stay links")
        XCTAssertEqual(copy.theme, "paper")
        XCTAssertEqual(copy.extra["comesLater"], .string("kept"))
        XCTAssertNil(original.duplicate(named: "x", profiles: nil).profiles, "everyone")
    }

    func testTheCopysName() {
        XCTAssertEqual(ScreenDocument.copyName("Office", taken: ["Office"]), "Office Copy")
        XCTAssertEqual(ScreenDocument.copyName("Office", taken: ["Office Copy", "Office Copy 2"]), "Office Copy 3")
        XCTAssertEqual(office().duplicate(named: "  ", profiles: nil).name, "Office Copy")
    }

    func testShowingItInASidebar() {
        let id = UUID(), other = UUID()
        let key = "screen:\(id.uuidString)"
        XCTAssertEqual(ProfileLayout().showing(dashboard: id, key: key), ProfileLayout(), "a list of all shows it already")
        var layout = ProfileLayout(dashboards: [other])
        layout.hiddenItems = [key]
        layout.transientItems = [key, "plan:x"]
        let shown = layout.showing(dashboard: id, key: key)
        XCTAssertEqual(shown.dashboards, [other, id])
        XCTAssertNil(shown.hiddenItems)
        XCTAssertEqual(shown.transientItems, ["plan:x"])
        XCTAssertEqual(shown.showing(dashboard: id, key: key), shown)
    }
}
