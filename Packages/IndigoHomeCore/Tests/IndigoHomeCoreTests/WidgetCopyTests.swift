import XCTest
@testable import IndigoHomeCore

/// Where a duplicated or pasted widget lands (owner, 17 December 2026): beside the original, never over anything.
final class WidgetCopyTests: XCTestCase {
    private func screen(_ widgets: [ScreenWidget], columns: Int = 12) -> ScreenDocument {
        var screen = ScreenDocument(name: "Office")
        screen.columns = columns
        screen.widgets = widgets
        return screen
    }

    private func widget(_ id: String, _ x: Int, _ y: Int, _ w: Int = 2, _ h: Int = 2, type: String = "device") -> ScreenWidget {
        var one = ScreenWidget(type: type, target: .number(1001), x: x, y: y, w: w, h: h, label: "Lamp", settings: ["display": .string("text")])
        one.id = id
        return one
    }

    func testADuplicateGoesStraightToTheRightWhenThereIsRoom() throws {
        let board = screen([widget("a", 0, 0)])
        let copy = try XCTUnwrap(WidgetCopy("a", in: board))
        let spot = copy.spot(beside: board.widgets[0].rect, in: board)
        XCTAssertEqual(spot.x, 2)
        XCTAssertEqual(spot.y, 0)
        let placed = copy.placed(at: spot.x, spot.y)
        XCTAssertEqual(placed.count, 1)
        XCTAssertNotEqual(placed[0].id, "a")
        XCTAssertEqual(placed[0].type, "device")
        XCTAssertEqual(placed[0].target, .number(1001))
        XCTAssertEqual(placed[0].settings, ["display": .string("text")])
        XCTAssertEqual(placed[0].label, "Lamp")
        XCTAssertEqual(placed[0].rect, GridRect(x: 2, y: 0, w: 2, h: 2))
    }

    func testItNeverOverlapsAndFallsBackBelow() throws {
        // A full row: the copy goes below the original.
        let board = screen([widget("a", 0, 0, 6, 2), widget("b", 6, 0, 6, 2)])
        let copy = try XCTUnwrap(WidgetCopy("a", in: board))
        let spot = copy.spot(beside: board.widgets[0].rect, in: board)
        XCTAssertEqual(spot.x, 0)
        XCTAssertEqual(spot.y, 2)
        XCTAssertTrue(copy.fits(at: spot.x, spot.y, in: board))
        XCTAssertFalse(copy.fits(at: 1, 0, in: board))
        XCTAssertFalse(copy.fits(at: 7, 3, in: board), "off the right edge")
    }

    func testAGroupDuplicatesWithItsWidgets() throws {
        let group = widget("g", 0, 0, 4, 2, type: "group")
        let board = screen([group, widget("a", 0, 0, 2, 1), widget("b", 2, 1, 2, 1), widget("outside", 0, 3, 2, 1)])
        let copy = try XCTUnwrap(WidgetCopy("g", in: board))
        XCTAssertEqual(copy.widgets.map(\.id), ["g", "a", "b"])
        // The nearest free spot: just below (2 rows) is nearer than to the right (4 columns), and its widgets miss the
        // one outside it.
        let spot = copy.spot(beside: group.rect, in: board)
        XCTAssertEqual(spot.x, 0)
        XCTAssertEqual(spot.y, 2)
        let placed = copy.placed(at: spot.x, spot.y)
        XCTAssertEqual(placed.map(\.rect), [GridRect(x: 0, y: 2, w: 4, h: 2), GridRect(x: 0, y: 2, w: 2, h: 1), GridRect(x: 2, y: 3, w: 2, h: 1)])
        XCTAssertEqual(Set(placed.map(\.id)).count, 3)
        XCTAssertTrue(Set(placed.map(\.id)).isDisjoint(with: ["g", "a", "b"]))
    }

    func testALinkedGroupsCopyStaysLinked() throws {
        var group = widget("g", 0, 0, 4, 2, type: "group")
        group.settings[LinkedGroups.setting] = .string("link-1")
        var member = widget("g~m1", 0, 0, 2, 2)
        member.extra[LinkedGroups.marker] = .string("g")
        let board = screen([group, member])
        let copy = try XCTUnwrap(WidgetCopy("g", in: board))
        XCTAssertTrue(copy.isLinked)
        let placed = copy.placed(at: 4, 0)
        XCTAssertEqual(placed[0].settings[LinkedGroups.setting], .string("link-1"))
        XCTAssertEqual(placed[1].id, "\(placed[0].id)~m1")
        XCTAssertEqual(LinkedGroups.linkedIn(placed[1]), placed[0].id)
        // Stored, the copy keeps only its link, as every linked copy does.
        var withCopy = board
        withCopy.widgets += placed
        let groups = LinkedGroupDocument(groups: [])
        let stored = LinkedGroups.collapse(withCopy, original: board, groups: groups).screen
        XCTAssertFalse(stored.widgets.contains { LinkedGroups.linkedIn($0) != nil })
        XCTAssertEqual(stored.widgets.filter { LinkedGroups.linkedID($0) == "link-1" }.count, 2)
    }

    func testPasteGoesToTheFirstFreeSpot() throws {
        let board = screen([widget("a", 0, 0), widget("b", 2, 0)])
        let copy = try XCTUnwrap(WidgetCopy("a", in: board))
        let spot = copy.firstSpot(in: board)
        XCTAssertEqual(spot.x, 4)
        XCTAssertEqual(spot.y, 0)
        // Onto another dashboard, narrower: still on its grid.
        let narrow = screen([widget("x", 0, 0, 4, 1)], columns: 4)
        let there = copy.firstSpot(in: narrow)
        XCTAssertTrue(copy.fits(at: there.x, there.y, in: narrow))
        XCTAssertEqual(there.y, 1)
    }

    func testRefusedWhereItCantGo() throws {
        let board = screen([widget("a", 0, 0, 8, 1)])
        let copy = try XCTUnwrap(WidgetCopy("a", in: board))
        XCTAssertNil(copy.refusal(into: board))
        XCTAssertNotNil(copy.refusal(into: screen([], columns: 4)), "wider than the grid")
        var newer = screen([])
        newer.schema = ScreenDocument.currentSchema + 1
        XCTAssertEqual(copy.refusal(into: newer), ScreenDocument.newerMessage)
    }

    func testRetargetedKeepsTheRestAndResetsWhatNoLongerFits() throws {
        var sensor = widget("a", 0, 0)
        sensor.settings["shows"] = .string("humidity")
        let board = screen([sensor])
        let copy = try XCTUnwrap(WidgetCopy("a", in: board))
        let (made, reset) = copy.retargeted(.number(2002)) { key, _ in key != "shows" }
        XCTAssertEqual(made.main.target, .number(2002))
        XCTAssertEqual(made.main.settings, ["display": .string("text")])
        XCTAssertEqual(reset, ["shows"])
        XCTAssertEqual(made.main.label, "Lamp")
    }
}
