import XCTest
@testable import IndigoHomeCore

/// From build 90, a dashboard, linked group or smart dashboard layout in a newer format (`schema` above
/// `ScreenDocument.currentSchema`, as the finer grid of #131 will write) is read-only: shown as well as can be,
/// and never saved back, so an older build can't put its whole-cell units over half-cell ones.
final class NewerFormatTests: XCTestCase {
    private var files: LocalScreenFiles!

    override func setUp() {
        files = LocalScreenFiles(folderName: "NewerFormatTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: files.folder)
    }

    private let id = UUID()

    /// A schema-2 file as #131 might write it, with a field nobody knows yet.
    private var newerFile: Data {
        Data("""
        {"columns":24,"grid":{"unit":"half"},"id":"\(id.uuidString)","name":"Den","schema":2,"symbol":"sofa","version":7,
         "widgets":[{"id":"w1","type":"device","target":1001,"x":4,"y":2,"w":4,"h":4,"label":"Lamp","settings":{}}]}
        """.utf8)
    }

    func testANewerFileIsReadAndGoesBackAsItCame() throws {
        let screen = try XCTUnwrap(ScreenDocument(data: newerFile))
        XCTAssertTrue(screen.isNewer)
        XCTAssertEqual(screen.name, "Den")
        XCTAssertEqual(screen.widgets.map(\.id), ["w1"], "shown as well as this build can")
        let original = try JSONDecoder().decode(JSONValue.self, from: newerFile)
        XCTAssertEqual(screen.json, original)

        // A change made to it in memory never reaches what is written.
        var changed = screen
        changed.name = "Changed"
        changed.widgets[0].x = 0
        changed.version = 99
        XCTAssertEqual(changed.json, original)
        XCTAssertFalse(ScreenDocument(name: "Today").isNewer)
    }

    @MainActor
    func testTheStoreRefusesToSaveItAndLeavesTheFileAlone() throws {
        try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
        let url = files.folder.appendingPathComponent("\(id.uuidString).json")
        try newerFile.write(to: url)
        let store = ScreenStore(storage: files)
        let shown = try XCTUnwrap(store.screen(id))
        XCTAssertTrue(shown.isNewer)

        // An edit of the newer one, and a whole-cell copy put over it with the same id, are both refused.
        var edited = shown
        edited.name = "Edited"
        store.save(edited)
        XCTAssertEqual(store.problem, ScreenDocument.newerMessage)
        var older = ScreenDocument(name: "Den")
        older.id = id
        store.save(older)
        XCTAssertEqual(try Data(contentsOf: url), newerFile, "the file's bytes are untouched")
        XCTAssertEqual(store.screen(id)?.name, "Den")
        XCTAssertEqual(store.screen(id)?.version, 7)

        // An ordinary dashboard still saves.
        store.save(ScreenDocument(name: "Kitchen"))
        XCTAssertEqual(store.screens.count, 2)
    }

    func testANewerLinkedGroupIsNeitherLaidInNorReplaced() throws {
        let data = Data("""
        {"groups":[{"id":"g1","schema":2,"panel":{"id":"p","type":"group","x":0,"y":0,"w":8,"h":4},
                    "widgets":[{"id":"m","type":"device","x":0,"y":0,"w":4,"h":4}]}]}
        """.utf8)
        let groups = try XCTUnwrap(LinkedGroupDocument(data: data))
        XCTAssertTrue(try XCTUnwrap(groups.group("g1")).isNewer)
        XCTAssertEqual(try XCTUnwrap(groups.group("g1")).json.object?["schema"], .number(2), "kept as it came")

        var placed = ScreenWidget(type: "group", x: 2, y: 1, w: 4, h: 2)
        placed.settings[LinkedGroups.setting] = .string("g1")
        var screen = ScreenDocument(name: "Bedroom")
        screen.widgets = [placed]
        XCTAssertTrue(LinkedGroups.placesNewer(screen, groups: groups))
        XCTAssertEqual(LinkedGroups.expand(screen, groups: groups).widgets, [placed], "left a plain Group")
    }

    @MainActor
    func testTheLinkedGroupStoreKeepsANewerGroup() throws {
        let store = LinkedGroupStore.shared
        store.start(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())), demo: true)
        var newer = LinkedGroup(panel: ScreenWidget(type: "group", x: 0, y: 0, w: 8, h: 4), widgets: [])
        newer.extra["schema"] = .number(2)
        store.save([newer])
        XCTAssertNil(store.group(newer.id), "a newer group isn't written from here")

        let ordinary = LinkedGroup(panel: ScreenWidget(type: "group", x: 0, y: 0, w: 4, h: 2), widgets: [])
        store.save([ordinary])
        XCTAssertNotNil(store.group(ordinary.id))
    }

    @MainActor
    func testANewerSmartLayoutIsKept() {
        var newerLayout = ScreenDocument(name: "layout")
        newerLayout.schema = 2
        let kept = newerLayout.json
        var arrangement = SmartArrangement(sort: .freeform, layout: kept)
        XCTAssertTrue(arrangement.layoutIsNewer)
        XCTAssertFalse(SmartArrangement(sort: .freeform, layout: ScreenDocument(name: "layout").json).layoutIsNewer)

        let store = ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                                 settings: ServerSettings(), demo: true)
        store.setSmartArrangement(arrangement, for: "smart-1")
        arrangement.sort = .name
        arrangement.layout = ScreenDocument(name: "layout").json
        store.setSmartArrangement(arrangement, for: "smart-1")
        let now = store.smartArrangement("smart-1", on: .large)
        XCTAssertEqual(now.sort, .name, "the order is still the person's to change")
        XCTAssertEqual(now.layout, kept, "the newer layout is never replaced")
    }
}
