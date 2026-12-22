import XCTest
@testable import IndigoHomeCore

/// Dashboards open in editors, with more than one window (iPad and Mac): each edit is its own page's and window's.
@MainActor
final class OpenEditsTests: XCTestCase {
    private struct NoFiles: ScreenStorage {
        func loadAll() -> [ScreenDocument] { [] }
        func save(_ screen: ScreenDocument) throws {}
        func delete(_ id: UUID) throws {}
        func saveOrder(_ ids: [UUID]) throws {}
    }

    private let store = ScreenStore(storage: NoFiles())
    private let (kitchen, porch) = (UUID(), UUID())
    private var done: [String] = []
    private var told = 0

    /// Opens an editor the way `ScreenView` does: its Done closes it again.
    private func edit(_ screen: UUID, _ window: String, replaced: @escaping (ScreenDocument) -> Void = { _ in }) -> UUID {
        let page = UUID()
        store.onEditingEnded = { self.told += 1 }
        store.beganEditing(screen, page: page, window: window, end: {
            self.done.append(window)
            self.store.endedEditing(page: page)
        }, replace: replaced)
        return page
    }

    /// The sidebar of one window ends that window's edit only.
    func testGoingElsewhereEndsOnlyThatWindowsEdit() {
        _ = edit(kitchen, "A")
        XCTAssertFalse(store.endEditing(in: "B"))
        XCTAssertEqual(done, [])
        XCTAssertEqual(store.editing, [kitchen])
        XCTAssertTrue(store.endEditing(in: "A"))
        XCTAssertEqual(done, ["A"])
        XCTAssertEqual(store.editing, [])
        XCTAssertFalse(store.endEditing(in: "A"), "nothing left to end")
    }

    /// After one of two edits, whichever began last, the other is still ended before its window goes elsewhere.
    func testTheOtherEditIsStillEndedFirst() {
        for (first, other) in [("A", "B"), ("B", "A")] {
            done = []
            _ = edit(kitchen, "A")
            _ = edit(porch, "B")
            XCTAssertTrue(store.endEditing(in: first))
            XCTAssertTrue(store.endEditing(in: other))
            XCTAssertEqual(done, [first, other])
            XCTAssertEqual(store.editing, [])
        }
    }

    /// A page that goes away without an edit of its own, on a dashboard another window is editing, changes nothing.
    func testAPageWithoutAnEditorLeavesTheMark() {
        _ = edit(kitchen, "A")
        store.endedEditing(page: UUID())
        XCTAssertEqual(store.editing, [kitchen])
        XCTAssertEqual(told, 0)
    }

    /// The same dashboard in two editors counts as edited until both are done, and sharing is told once.
    func testOneDashboardInTwoEditorsIsEditedUntilBothAreDone() {
        let first = edit(kitchen, "A"), second = edit(kitchen, "B")
        store.endedEditing(page: first)
        XCTAssertEqual(store.editing, [kitchen])
        XCTAssertEqual(told, 0)
        store.endedEditing(page: second)
        XCTAssertEqual(store.editing, [])
        XCTAssertEqual(told, 1)
        store.endedEditing(page: second)
        XCTAssertEqual(told, 1)
    }

    /// One end per dashboard, also while another stays open; none for an edit that begins.
    func testSharingIsToldOnceForEachDashboard() {
        let first = edit(kitchen, "A"), second = edit(porch, "B")
        XCTAssertEqual(told, 0)
        store.endedEditing(page: first)
        XCTAssertEqual(told, 1)
        store.endedEditing(page: second)
        XCTAssertEqual(told, 2)
    }

    /// The frame makes room until the last edit ends, and gives it back a moment later, never in the same step.
    func testTheFrameFollowsAMomentLater() async {
        let first = edit(kitchen, "A"), second = edit(porch, "B")
        store.endedEditing(page: first)
        await Task.yield()
        XCTAssertTrue(store.editorOpen)
        store.endedEditing(page: second)
        XCTAssertTrue(store.editorOpen)
        for _ in 0..<20 where store.editorOpen { await Task.yield() }
        XCTAssertFalse(store.editorOpen)
    }

    /// Use Theirs reaches every editor open on that dashboard and no other.
    func testUseTheirsReachesEveryEditorOnThatDashboard() {
        var got: [String] = []
        _ = edit(kitchen, "A") { got.append("A \($0.name)") }
        _ = edit(kitchen, "B") { got.append("B \($0.name)") }
        _ = edit(porch, "C") { got.append("C \($0.name)") }
        var theirs = ScreenDocument(name: "Theirs")
        theirs.id = kitchen
        store.replaceInEditors(theirs)
        XCTAssertEqual(got.sorted(), ["A Theirs", "B Theirs"])
    }
}
