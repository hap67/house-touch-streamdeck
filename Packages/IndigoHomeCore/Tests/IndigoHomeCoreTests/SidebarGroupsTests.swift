import XCTest
@testable import IndigoHomeCore

final class SidebarGroupsTests: XCTestCase {
    let a = Place.screen(UUID()), b = Place.plan(UUID()), c = Place.screen(UUID()), d = Place.smart("s")

    func testByFolderPutsTheFolderFirstThenOtherThenEverything() {
        let items: [Place] = [.screens, a, b, .room(2), c, .room(1), d]
        let folderOf: (Place) -> Int? = { place in
            switch place {
            case .room(let id): id
            case self.a: 2
            case self.b: 1
            default: nil
            }
        }
        let groups = SidebarGroups.byFolder(items, folderOf: folderOf, folders: [(1, "Office"), (2, "Great Room"), (3, "Empty")])
        XCTAssertEqual(groups.map(\.title), ["Office", "Great Room", "Other", "Everything"])
        XCTAssertEqual(groups[0].items, [.room(1), b])
        XCTAssertEqual(groups[1].items, [.room(2), a])
        XCTAssertEqual(groups[2].items, [c, d])
        XCTAssertEqual(groups[3].items, [.screens])
    }

    func testByTagShowsAThingUnderEachOfItsTags() {
        let carried: (Place) -> Set<String> = { place in
            switch place {
            case self.a: ["t1", "t2"]
            case self.b: ["t2"]
            default: []
            }
        }
        let groups = SidebarGroups.byTag([a, b, c, .plans], tags: [("t1", "Office"), ("t2", "Kitchen"), ("t3", "Unused")], carried: carried)
        XCTAssertEqual(groups.map(\.title), ["Office", "Kitchen", "Other", "Everything"])
        XCTAssertEqual(groups[1].items, [a, b])
        XCTAssertEqual(groups[2].items, [c])
    }

    func testFreeformKeepsTheSavedOrderAndAddsNewItemsAtTheEnd() {
        let order = [c.stored, "gone", a.stored]
        XCTAssertEqual(SidebarGroups.freeform([a, b, c], order: order), [c, a, b])
    }

    func testMovingWithSomeItemsLeftOut() {
        let all: [Place] = [a, b, c, d]
        // b is hidden: shown rows are a, c, d. Drag d to the top.
        XCTAssertEqual(SidebarGroups.moved([a, c, d], from: [2], to: 0, all: all), [d, a, b, c].map(\.stored))
        // Drag a to the end.
        XCTAssertEqual(SidebarGroups.moved([a, c, d], from: [0], to: 3, all: all), [b, c, d, a].map(\.stored))
        // Dropping a row where it already is changes nothing.
        XCTAssertEqual(SidebarGroups.moved([a, c, d], from: [1], to: 1, all: all), all.map(\.stored))
    }

    func testVisibilityStepsThroughAllThree() {
        XCTAssertEqual(SidebarVisibility.visible.next, .transient)
        XCTAssertEqual(SidebarVisibility.transient.next, .hidden)
        XCTAssertEqual(SidebarVisibility.hidden.next, .visible)
    }

    func testTheNewLayoutFieldsSurviveARoundTrip() throws {
        var layout = ProfileLayout()
        layout.transientItems = [a.stored]
        layout.grouping = SidebarGrouping.freeform.rawValue
        layout.groupTagType = "Room"
        layout.freeOrder = [b.stored, a.stored]
        let back = try JSONDecoder().decode(ProfileLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(back, layout)
        XCTAssertTrue(back.extra.isEmpty)
    }

    /// Visible, Transient and Hidden, and the grouping, are the Profile's on every size; another Profile
    /// keeps its own.
    @MainActor
    func testVisibilityAndGroupingBelongToTheProfile() {
        let store = ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                                 settings: ServerSettings(), demo: true)
        var robin = Profile(name: "Robin")
        robin.id = UUID()
        var jordan = Profile(name: "Jordan")
        jordan.id = UUID()
        let device = InstalledDevice(id: store.deviceID, name: "iPad", model: "iPad", lockedTo: nil, setUp: true)
        store.takeForTests(PeopleCopy(version: 1, adminPinSet: false, profiles: [robin, jordan], devices: [device]))
        store.activate(robin.id)
        let key = a.stored
        store.setVisibility([key], .transient, on: .small)
        store.setGrouping(.folders)
        for size in SizeClass.allCases {
            XCTAssertEqual(store.visibility(key, on: size), .transient)
            XCTAssertEqual(store.grouping(size), .folders)
        }
        XCTAssertTrue(store.hasTransient(.large))
        store.setVisibility([key], .hidden, on: .large)
        XCTAssertEqual(store.visibility(key, on: .small), .hidden)
        XCTAssertFalse(store.hasTransient(.small), "Hidden replaces Transient")
        store.activate(jordan.id)
        XCTAssertEqual(store.visibility(key, on: .small), .visible)
        XCTAssertEqual(store.grouping(.small), .category)
        store.activate(robin.id)
        store.setVisibility([key], .visible, on: .small)
        XCTAssertEqual(store.visibility(key, on: .medium), .visible)
    }
}
