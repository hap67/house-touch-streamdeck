import XCTest
@testable import IndigoHomeCore

final class LinkedGroupsTests: XCTestCase {
    /// Home: a group at 0,0 (4×3) with a lamp on it, and a clock of the dashboard's own beside it.
    private func home() -> ScreenDocument {
        var screen = ScreenDocument(name: "Home")
        screen.columns = 8
        var group = ScreenWidget(type: "group", x: 0, y: 0, w: 4, h: 3, label: "Lights")
        group.id = "G"
        var lamp = ScreenWidget(type: "device", target: .number(5), x: 1, y: 1, w: 2, h: 1)
        lamp.id = "lamp"
        var clock = ScreenWidget(type: "clock", x: 5, y: 0, w: 2, h: 2)
        clock.id = "clock"
        screen.widgets = [group, lamp, clock]
        return screen
    }

    private func reusable() -> (screen: ScreenDocument, groups: LinkedGroupDocument, id: String) {
        let made = LinkedGroups.makeReusable(home(), group: "G", groups: LinkedGroupDocument())!
        return (made.screen, LinkedGroupDocument(groups: [made.linked]), made.linked.id)
    }

    func testMakingAGroupReusableTakesTheWidgetsOnIt() {
        let (screen, groups, id) = reusable()
        let linked = groups.group(id)!
        XCTAssertEqual(linked.name, "Lights")
        XCTAssertEqual(linked.widgets.map(\.id), ["lamp"])
        XCTAssertEqual(linked.widgets[0].x, 1, "relative to the group")
        // The dashboard as shown still has the lamp, shown from the linked group.
        XCTAssertEqual(screen.widgets.count, 3)
        // As stored, the dashboard keeps only the group and the clock.
        let stored = LinkedGroups.collapse(screen, original: screen, groups: groups)
        XCTAssertTrue(stored.changed.isEmpty)
        XCTAssertEqual(Set(stored.screen.widgets.map(\.id)), ["G", "clock"])
        XCTAssertEqual(LinkedGroups.linkedID(stored.screen.widgets.first { $0.id == "G" }!), id)
    }

    func testAnEditOnOneDashboardShowsOnAnother() {
        let (screen, groups, id) = reusable()
        let stored = LinkedGroups.collapse(screen, original: screen, groups: groups).screen
        // A second dashboard with the same linked group at 2,4.
        var bedroom = ScreenDocument(name: "Bedroom")
        bedroom.columns = 8
        var copy = ScreenWidget(type: "group", x: 2, y: 4, w: 1, h: 1, settings: [LinkedGroups.setting: .string(id)])
        copy.id = "B"
        bedroom.widgets = [copy]
        // On Home, add a fan to the group and make the group taller.
        var edited = LinkedGroups.expand(stored, groups: groups)
        let original = edited
        edited.widgets[edited.widgets.firstIndex { $0.id == "G" }!].h = 4
        edited.widgets.append(ScreenWidget(type: "device", target: .number(9), x: 1, y: 2, w: 2, h: 1))
        let result = LinkedGroups.collapse(edited, original: original, groups: groups)
        XCTAssertEqual(result.changed.count, 1)
        let after = LinkedGroupDocument(groups: result.changed)
        let shown = LinkedGroups.expand(bedroom, groups: after)
        let panel = shown.widgets.first { $0.id == "B" }!
        XCTAssertEqual([panel.x, panel.y, panel.w, panel.h], [2, 4, 4, 4], "keeps its place, takes the new size")
        XCTAssertEqual(shown.widgets.filter { LinkedGroups.linkedIn($0) == "B" }.map(\.targetID).sorted { ($0 ?? 0) < ($1 ?? 0) }, [5, 9])
        XCTAssertEqual(shown.widgets.first { $0.targetID == 9 }?.y, 6, "placed relative to this copy")
    }

    func testAWidgetAlreadyLyingUnderAGrownCopyIsNotTakenIn() {
        let (_, groups, id) = reusable()
        var bedroom = ScreenDocument(name: "Bedroom")
        bedroom.columns = 8
        var copy = ScreenWidget(type: "group", x: 0, y: 0, w: 4, h: 3, settings: [LinkedGroups.setting: .string(id)])
        copy.id = "B"
        var tv = ScreenWidget(type: "remoteButton", x: 3, y: 2, w: 1, h: 1)
        tv.id = "tv"
        bedroom.widgets = [copy, tv]
        let shown = LinkedGroups.expand(bedroom, groups: groups)
        XCTAssertTrue(LinkedGroups.needsTidying(shown), "the bedroom's own button sits on the linked group")
        let saved = LinkedGroups.collapse(shown, original: shown, groups: groups)
        XCTAssertTrue(saved.changed.isEmpty, "saving the bedroom must not put its button on every dashboard")
        XCTAssertTrue(saved.screen.widgets.contains { $0.id == "tv" })
    }

    func testDraggingAWidgetOffTheGroupMakesItTheDashboardsOwn() {
        let (screen, groups, _) = reusable()
        var edited = screen
        let index = edited.widgets.firstIndex { LinkedGroups.linkedIn($0) == "G" }!
        edited.widgets[index].x = 5
        edited.widgets[index].y = 3
        let result = LinkedGroups.collapse(edited, original: screen, groups: groups)
        XCTAssertEqual(result.changed.first?.widgets.count, 0)
        let own = result.screen.widgets.first { $0.targetID == 5 }
        XCTAssertNotNil(own)
        XCTAssertNil(own.flatMap(LinkedGroups.linkedIn))
    }

    func testUnlinkingKeepsEverythingAsTheDashboardsOwn() {
        let (screen, groups, _) = reusable()
        let unlinked = LinkedGroups.unlink(screen, group: "G")
        let result = LinkedGroups.collapse(unlinked, original: unlinked, groups: groups)
        XCTAssertTrue(result.changed.isEmpty)
        XCTAssertEqual(result.screen.widgets.count, 3, "group, lamp and clock all stay")
        XCTAssertNil(LinkedGroups.linkedID(result.screen.widgets.first { $0.id == "G" }!))
    }

    func testTheDocumentKeepsUnknownFields() throws {
        let json = #"{"groups":[{"id":"a","panel":{"type":"group","w":2,"h":2},"widgets":[],"later":1}],"future":true}"#
        let doc = try XCTUnwrap(LinkedGroupDocument(data: Data(json.utf8)))
        let again = try XCTUnwrap(LinkedGroupDocument(data: doc.encoded()))
        XCTAssertEqual(again, doc)
        XCTAssertEqual(again.extra["future"], .bool(true))
        XCTAssertEqual(again.groups.first?.extra["later"], .number(1))
    }
}
