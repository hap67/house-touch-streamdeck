import XCTest
@testable import IndigoHomeCore

/// Find and Edit and the launch restore list every dashboard the profile in use may see: the dashboard's
/// own "Who sees it" applies, the person's own pick and order list doesn't (scrub G1).
@MainActor
final class AllowedDashboardsTests: XCTestCase {
    private var savedChoices: [String: Any?] = [:]
    private let keys = ["peopleActiveProfile", "peopleActiveProfileDemo"]
    private var folder: URL!

    override func setUp() async throws {
        for key in keys { savedChoices[key] = UserDefaults.standard.object(forKey: key) }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("people-allowed-\(UUID().uuidString)")
        ProfileStore.folderForTests = folder
    }

    override func tearDown() async throws {
        for key in keys {
            if let value = savedChoices[key] ?? nil { UserDefaults.standard.set(value, forKey: key) } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        ProfileStore.folderForTests = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func testKeepsOnlyTheDashboardsTheProfileMaySeeIgnoringItsOwnList() {
        var jordan = Profile(name: "Jordan")
        jordan.id = UUID(uuidString: "D0000000-0000-4000-8000-000000000011")!
        var kitchen = Profile(name: "Kitchen")
        kitchen.id = UUID(uuidString: "D0000000-0000-4000-8000-000000000012")!

        let common = ScreenDocument(name: "Common")
        var kitchenOnly = ScreenDocument(name: "Kitchen only")
        kitchenOnly.profiles = [kitchen.id]
        var jordanOnly = ScreenDocument(name: "Jordan only")
        jordanOnly.profiles = [jordan.id]
        let all = [common, kitchenOnly, jordanOnly]

        // Jordan's own list picks only the common dashboard.
        var picked = ProfileLayout()
        picked.dashboards = [common.id]
        jordan.layouts[SizeClass.medium.apiKey] = picked

        let store = ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                                 settings: ServerSettings(), demo: true)
        XCTAssertEqual(store.allowedDashboards(all).map(\.id), all.map(\.id), "No profile: everything")

        store.takeForTests(PeopleCopy(version: 1, adminPinSet: false, profiles: [jordan, kitchen], devices: []))
        store.activate(jordan.id)
        XCTAssertEqual(store.activeID, jordan.id)
        XCTAssertEqual(store.allowedDashboards(all).map(\.id), [common.id, jordanOnly.id])
        XCTAssertEqual(store.visible(all, on: .medium).map(\.id), [common.id], "visible still applies the pick list")
    }
}
