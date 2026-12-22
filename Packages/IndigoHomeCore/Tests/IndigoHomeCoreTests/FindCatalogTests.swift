import XCTest
@testable import IndigoHomeCore

/// The find-and-edit list: what it holds, where each thing belongs, how it groups, and search that
/// forgives typos (owner, 24 November 2026: a list first, search only narrows it).
@MainActor
final class FindCatalogTests: XCTestCase {
    private func device(_ id: Int, _ name: String, folder: Int = 0, type: String = "", plugin: String = "") -> IndigoDevice {
        IndigoDevice(raw: .object([
            "id": .number(Double(id)), "name": .string(name), "class": .string("indigo.RelayDevice"),
            "folderId": .number(Double(folder)), "deviceTypeId": .string(type), "pluginId": .string(plugin),
        ]))
    }

    private struct House {
        var items: [FindItem]
        var system: AVSystem
        var watch: Activity
        var remote: ScreenDocument
        var plan: Area
    }

    private func house() -> House {
        let tv = device(1, "Office TV", folder: 10, type: "tv", plugin: CompanionPlugin.pluginID)
        let lamp = device(2, "Desk Lamp", folder: 10)
        let porch = device(3, "Porch Light")
        var system = AVSystem(name: "Office TV")
        system.display = 1
        system.place = SystemPlace(kind: "folder", id: "10")
        var watch = Activity()
        watch.name = "Watch TV"
        watch.system = system.id
        var step = ActivityStep(kind: "command")
        step.device = 2
        watch.steps = [step]
        var remote = ScreenDocument(name: "Office Remote")
        remote.remote = true
        remote.system = system.id
        let dashboard = ScreenDocument(name: "Kitchen")
        let plan = Area(name: "Main Floor")
        let systems = [system]
        let items = FindCatalog.build(
            devices: [tv, lamp, porch], folders: [10: "Office"],
            deviceKind: { $0.id == 2 ? ["Lamp", "Lights"] : ["Light"] },
            screens: [remote, dashboard], areas: [plan], systems: systems, activities: [watch],
            systemFor: { a in systems.first { $0.id == a.system } },
            systemOf: { s in systems.first { $0.id == s.system } })
        return House(items: items, system: system, watch: watch, remote: remote, plan: plan)
    }

    private func item(_ items: [FindItem], _ name: String, _ kind: FindKind) -> FindItem? {
        items.first { $0.name == name && $0.kind == kind }
    }

    func testEverythingIsListedWithWhereItBelongs() throws {
        let h = house()
        XCTAssertEqual(h.items.count, 3 + 1 + 1 + 2 + 1)
        let tv = try XCTUnwrap(item(h.items, "Office TV", .device))
        XCTAssertEqual(tv.context, "Office \u{00B7} Light \u{00B7} in Office TV")
        XCTAssertEqual(tv.partOf, [FindCatalog.systemID(h.system.id)])
        let lamp = try XCTUnwrap(item(h.items, "Desk Lamp", .device))
        XCTAssertEqual(lamp.context, "Office \u{00B7} Lamp \u{00B7} used by Watch TV")
        XCTAssertEqual(lamp.partOf, [FindCatalog.activityID(h.watch.id)])
        let system = try XCTUnwrap(item(h.items, "Office TV", .system))
        XCTAssertEqual(system.room, "Office")
        XCTAssertEqual(system.context, "Office \u{00B7} 1 device \u{00B7} 1 activity")
        XCTAssertTrue(system.parts.contains(FindCatalog.screenID(h.remote.id)))
        XCTAssertEqual(item(h.items, "Watch TV", .activity)?.context, "Office TV \u{00B7} 1 step")
        XCTAssertEqual(item(h.items, "Office Remote", .remote)?.system, "Office TV")
        XCTAssertNotNil(item(h.items, "Kitchen", .dashboard))
        XCTAssertEqual(item(h.items, "Main Floor", .plan)?.target, .place(.plan(h.plan.id)))
    }

    func testGroupsByKindKeepTheKindOrderDevicesLast() {
        let groups = FindCatalog.groups(house().items, by: .kind)
        XCTAssertEqual(groups.map(\.title), ["A/V Systems", "Activities", "Remotes", "Dashboards", "Plans", "Devices"])
        XCTAssertEqual(groups[5].items.map(\.name), ["Desk Lamp", "Office TV", "Porch Light"])
    }

    func testGroupsByFolderAndSystemPutTheRestLast() {
        let items = house().items
        let rooms = FindCatalog.groups(items, by: .room)
        XCTAssertEqual(rooms.map(\.title), ["Office", "In No Folder"])
        XCTAssertEqual(rooms.last?.items.map(\.name), ["Kitchen", "Main Floor", "Porch Light"])
        let systems = FindCatalog.groups(items, by: .system)
        XCTAssertEqual(systems.map(\.title), ["Office TV", "In No A/V System"])
    }

    func testNamesSortWithNumbersInOrder() {
        let items = FindCatalog.build(devices: [device(1, "Shade 10"), device(2, "Shade 2")], folders: [:],
                                      deviceKind: { _ in [] }, screens: [], areas: [], systems: [], activities: [],
                                      systemFor: { _ in nil }, systemOf: { _ in nil })
        XCTAssertEqual(FindCatalog.groups(items, by: .kind).last?.items.map(\.name), ["Shade 2", "Shade 10"])
    }

    func testSearchMatchesNamesFoldersKindsAndForgivesTypos() {
        let items = house().items
        func names(_ query: String) -> Set<String> { Set(FindSearch.filter(items, query).map { "\($0.kind.rawValue):\($0.name)" }) }
        XCTAssertEqual(FindSearch.filter(items, "").count, items.count)
        XCTAssertEqual(names("lamp"), ["device:Desk Lamp"])
        XCTAssertEqual(names("lamps"), ["device:Desk Lamp"])
        XCTAssertEqual(names("lmap"), ["device:Desk Lamp"])          // two letters swapped
        XCTAssertTrue(names("lights").contains("device:Desk Lamp"))   // by its group word
        XCTAssertEqual(names("remotes"), ["remote:Office Remote"])
        XCTAssertTrue(names("office").contains("activity:Watch TV"))   // by its folder
        XCTAssertTrue(names("tv").contains("device:Office TV"))
        XCTAssertEqual(names("ofice tv dev"), ["device:Office TV"])
        XCTAssertEqual(names("kitchen dashbaord"), ["dashboard:Kitchen"])
        XCTAssertTrue(names("zzz").isEmpty)
        XCTAssertTrue(names("ab").isEmpty)                             // short words must be exact starts
    }

    func testDistance() {
        XCTAssertEqual(FindSearch.distance("lamp", "lamp"), 0)
        XCTAssertEqual(FindSearch.distance("lmap", "lamp"), 1)
        XCTAssertEqual(FindSearch.distance("kitten", "sitting"), 3)
    }

    func testRecentsKeepTheNewestFirstWithoutRepeats() {
        let defaults = UserDefaults(suiteName: "FindCatalogTests")!
        FindRecents.clear(defaults)
        for id in ["a", "b", "a"] { FindRecents.record(id, defaults) }
        XCTAssertEqual(FindRecents.load(defaults), ["a", "b"])
        for n in 0..<20 { FindRecents.record("x\(n)", defaults) }
        XCTAssertEqual(FindRecents.load(defaults).count, FindRecents.limit)
        XCTAssertEqual(FindRecents.load(defaults).first, "x19")
        FindRecents.clear(defaults)
    }

    func testTheDemoHouseKeepsItsOwnRecents() {
        let defaults = UserDefaults(suiteName: "FindCatalogTestsDemo")!
        defer { FindRecents.demo = false }
        FindRecents.demo = false
        FindRecents.clear(defaults)
        FindRecents.record("device:1317858731", defaults)
        FindRecents.demo = true
        FindRecents.clear(defaults)
        XCTAssertEqual(FindRecents.load(defaults), [], "the real house's list doesn't show in the demo")
        FindRecents.record("device:12", defaults)
        FindRecents.demo = false
        XCTAssertEqual(FindRecents.load(defaults), ["device:1317858731"], "nor the demo's in the real house")
        FindRecents.clear(defaults)
        FindRecents.demo = true
        FindRecents.clear(defaults)
    }

    func testIndigoListsJoinTheCatalog() {
        let lists = FindCatalog.IndigoLists(
            actionGroups: [IndigoActionGroup(raw: .object(["id": .number(10), "name": .string("Christmas Trees On"), "folderId": .number(5)]))],
            actionFolders: [5: "Holiday"],
            schedules: [IndigoSchedule(raw: .object(["id": .number(20), "name": .string("Evening Off"), "enabled": .bool(false)]))],
            triggers: [IndigoTrigger(raw: .object(["id": .number(30), "name": .string("Door Opened"), "enabled": .bool(true)]))],
            variables: [IndigoVariable(raw: .object(["id": .number(40), "name": .string("guestMode"), "value": .string("off")]))],
            groupDevices: [10: [1, 999]])
        let items = FindCatalog.build(devices: [device(1, "Tree Outlet")], folders: [:], deviceKind: { _ in [] },
                                      screens: [], areas: [], systems: [], activities: [],
                                      systemFor: { _ in nil }, systemOf: { _ in nil }, indigoLists: lists)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let group = byID["actionGroup:10"]
        XCTAssertEqual(group?.kind, .actionGroup)
        XCTAssertEqual(group?.room, "Holiday")
        XCTAssertEqual(group?.parts, ["device:1"])            // a device Indigo doesn't have is left out
        XCTAssertEqual(group?.context, "Holiday \u{00B7} 1 device")
        XCTAssertEqual(byID["device:1"]?.partOf, ["actionGroup:10"])
        XCTAssertEqual(byID["schedule:20"]?.context, "Off")
        XCTAssertEqual(byID["variable:40"]?.target, .variable(40))
        XCTAssertEqual(byID["variable:40"]?.context, "= off")
        XCTAssertEqual(FindCatalog.groups(items, by: .kind).map(\.title),
                       ["Action Groups", "Schedules", "Triggers", "Variables", "Devices"])
        XCTAssertEqual(FindSearch.filter(items, "trigger").map(\.name), ["Door Opened"])
    }
}
