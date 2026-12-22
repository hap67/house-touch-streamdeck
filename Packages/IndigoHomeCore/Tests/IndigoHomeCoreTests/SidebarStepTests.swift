import XCTest
@testable import IndigoHomeCore

/// Move Up, Move Down and Move to Top in Edit Sidebar, and the dashboards' own order there (owner, 17 December 2026).
final class SidebarStepTests: XCTestCase {
    func testStepsAreTheMovesOfOneRow() {
        XCTAssertNil(SidebarStep.up.move(at: 0, count: 3))
        XCTAssertNil(SidebarStep.top.move(at: 0, count: 3))
        XCTAssertNil(SidebarStep.down.move(at: 2, count: 3))
        XCTAssertNil(SidebarStep.down.move(at: 5, count: 3))
        var list = ["a", "b", "c"]
        let up = SidebarStep.up.move(at: 2, count: 3)!
        list.move(fromOffsets: up.source, toOffset: up.destination)
        XCTAssertEqual(list, ["a", "c", "b"])
        let down = SidebarStep.down.move(at: 0, count: 3)!
        list.move(fromOffsets: down.source, toOffset: down.destination)
        XCTAssertEqual(list, ["c", "a", "b"])
        let top = SidebarStep.top.move(at: 2, count: 3)!
        list.move(fromOffsets: top.source, toOffset: top.destination)
        XCTAssertEqual(list, ["b", "c", "a"])
    }

    /// Rows of one group moved among a longer list: the others stay where they were.
    func testReorderedKeepsTheRestInPlace() {
        XCTAssertEqual(SidebarGroups.reordered([2, 4], from: [1], to: 0, all: [1, 2, 3, 4, 5]), [1, 4, 2, 3, 5])
    }

    @MainActor private func store() -> ProfileStore {
        UserDefaults.standard.removeObject(forKey: "deviceSidebarLayoutDemo")
        return ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())), settings: ServerSettings(), demo: true)
    }

    private func boards(_ names: String...) -> [ScreenDocument] { names.map { ScreenDocument(name: $0) } }

    @MainActor
    func testWithNoProfileTheOrderIsThisDevicesOwn() {
        let store = store()
        let all = boards("Evening", "Climate", "Sensors")
        let ids = all.map(\.id)
        store.moveDashboards(ids, from: [2], to: 0, all: ids)
        XCTAssertEqual(store.visible(all, on: .large).map(\.name), ["Sensors", "Evening", "Climate"])
        // A dashboard made later follows the ones put in order.
        let later = all + boards("Garage")
        XCTAssertEqual(store.visible(later, on: .large).map(\.name), ["Sensors", "Evening", "Climate", "Garage"])
    }

    @MainActor
    func testAProfilesPickIsPutInTheNewOrderOnEverySize() {
        let store = store()
        let all = boards("Evening", "Climate", "Sensors", "Garage")
        var robin = Profile(name: "Robin")
        robin.id = UUID()
        // Phones show only two of them; the rest show three.
        for size in SizeClass.allCases {
            robin.layouts[size.apiKey] = ProfileLayout(dashboards: size == .phone ? [all[0].id, all[2].id] : [all[0].id, all[1].id, all[2].id])
        }
        let device = InstalledDevice(id: store.deviceID, name: "Mac", model: "Mac", lockedTo: nil, setUp: true)
        store.takeForTests(PeopleCopy(version: 1, adminPinSet: false, profiles: [robin], devices: [device]))
        store.activate(robin.id)
        let shown = store.visible(all, on: .large).map(\.id)
        store.moveDashboards(shown, from: [2], to: 0, all: shown)
        XCTAssertEqual(store.visible(all, on: .large).map(\.name), ["Sensors", "Evening", "Climate"])
        XCTAssertEqual(store.visible(all, on: .phone).map(\.name), ["Sensors", "Evening"], "the phone keeps its own pick")
    }
}
