import XCTest
@testable import IndigoHomeCore

/// Features in testing: off until an unlocked admin switches them on, on this device only.
@MainActor
final class TestingFeaturesTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "testing-features-tests"
    private var settings: ServerSettings!
    private var saved: (String, String, Bool)!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        LayoutStore.cacheFolderForTests = FileManager.default.temporaryDirectory.appending(path: "features-\(UUID())")
        settings = ServerSettings()
        saved = (settings.localHost, settings.reflectorName, settings.useProfilePermissions)
        settings.isDemoSession = false
        settings.resetConnection()
        settings.commitConnection(host: "features-test.local", reflector: "", apiKey: "secret")
        settings.setUseProfilePermissions(false)
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
        TestingFeatures.shared.reset()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        TestingFeatures.shared.reset()
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
        settings.isDemoSession = false
        settings.resetConnection()
        settings.commitConnection(host: saved.0, reflector: saved.1, apiKey: nil)
        settings.setUseProfilePermissions(saved.2)
        LayoutStore.cacheFolderForTests = nil
    }

    private func store(_ arguments: [String] = [], demo: Bool = false, allowed: Bool = true) -> TestingFeatures {
        let store = TestingFeatures(defaults: defaults, arguments: arguments)
        store.start(demo: demo, mayChange: { allowed }, willSwitchOff: { _ in })
        return store
    }

    private func people(_ version: Int, admin: Bool) -> PeopleCopy {
        PeopleCopy(version: version, adminPinSet: admin, profiles: [], devices: [])
    }

    // MARK: The store

    func testEveryFeatureIsOffAtFirstAndHasItsWords() {
        for feature in TestingFeature.allCases {
            XCTAssertFalse(store().isOn(feature))
            XCTAssertFalse(feature.name.isEmpty)
            XCTAssertFalse(feature.detail.isEmpty)
        }
    }

    /// The stored names: changing one would switch the feature off for everyone trying it.
    func testStoredNames() {
        XCTAssertEqual(TestingFeature.allCases.map(\.rawValue), ["macPlanEditor", "tagControl", "keeper", "notifications", "weatherSources", "drawnPlans"])
    }

    func testAChangeIsKeptForTheNextLaunch() {
        XCTAssertTrue(store().set(.macPlanEditor, true))
        XCTAssertTrue(store().isOn(.macPlanEditor))
        XCTAssertTrue(store().set(.macPlanEditor, false))
        XCTAssertFalse(store().isOn(.macPlanEditor))
    }

    func testRefusedWithoutPermissionAndBeforeAnySession() {
        XCTAssertFalse(store(allowed: false).set(.macPlanEditor, true))
        XCTAssertFalse(TestingFeatures(defaults: defaults, arguments: []).set(.macPlanEditor, true))
        XCTAssertFalse(store().isOn(.macPlanEditor))
    }

    func testUnknownAndDamagedStoredValuesDoNothing() {
        defaults.set(["holodeck"], forKey: TestingFeatures.key)
        let features = store()
        XCTAssertFalse(features.isOn(.macPlanEditor))
        features.set(.macPlanEditor, true)
        features.set(.macPlanEditor, false)
        // Another build's feature is still switched on for it.
        XCTAssertEqual(defaults.stringArray(forKey: TestingFeatures.key), ["holodeck"])
        for damaged in ["macPlanEditor", 7, ["macPlanEditor": true], [1, 2]] as [Any] {
            defaults.set(damaged, forKey: TestingFeatures.key)
            XCTAssertFalse(store().isOn(.macPlanEditor))
            XCTAssertTrue(store().set(.macPlanEditor, true))
            XCTAssertTrue(store().isOn(.macPlanEditor))
        }
    }

    func testDemoHouseUsesTheSwitchButCantChangeIt() {
        store().set(.macPlanEditor, true)
        let demo = store(demo: true)
        XCTAssertTrue(demo.isOn(.macPlanEditor))
        XCTAssertFalse(demo.set(.macPlanEditor, false))
        XCTAssertTrue(demo.isOn(.macPlanEditor))
    }

    func testLaunchArgumentWorksInTheDemoHouseOnlyAndIsntSaved() {
        let arguments = ["app", "-IndigoHomeFeature", "nonsense, macPlanEditor"]
        XCTAssertTrue(store(arguments, demo: true).isOn(.macPlanEditor))
        XCTAssertFalse(store(arguments).isOn(.macPlanEditor))
        XCTAssertFalse(store(["app", "-IndigoHomeFeature"], demo: true).isOn(.macPlanEditor))
        XCTAssertNil(defaults.object(forKey: TestingFeatures.key))
    }

    // MARK: Who may, with the app's own stores

    /// With an admin PIN only an unlocked admin may, even with profile permissions off (where the
    /// permissions switch itself is open to anyone). Switched on, it outlives the admin session.
    func testWithAnAdminPINOnlyAnUnlockedAdmin() {
        let session = AppSession(settings: settings, demo: false)
        session.profiles.takeForTests(people(3, admin: true))
        XCTAssertTrue(session.profiles.mayChangeProtection)
        XCTAssertFalse(session.profiles.mayChangeTestingFeatures)
        XCTAssertFalse(TestingFeatures.shared.set(.macPlanEditor, true))

        session.profiles.startSessionForTests()
        XCTAssertTrue(session.profiles.mayChangeTestingFeatures)
        XCTAssertTrue(TestingFeatures.shared.set(.macPlanEditor, true))
        session.profiles.endAdminSession()
        XCTAssertFalse(session.profiles.mayChangeTestingFeatures)
        XCTAssertFalse(TestingFeatures.shared.set(.macPlanEditor, false))
        XCTAssertTrue(TestingFeatures.shared.isOn(.macPlanEditor))
    }

    func testWithNoAdminPINAnyDeviceThatIsntAKiosk() {
        let session = AppSession(settings: settings, demo: false)
        session.profiles.takeForTests(people(3, admin: false))
        XCTAssertTrue(session.profiles.mayChangeTestingFeatures)
        settings.setUseProfilePermissions(true)
        XCTAssertTrue(session.profiles.mayChangeTestingFeatures)
        XCTAssertTrue(TestingFeatures.shared.set(.macPlanEditor, true))
    }

    /// A new Mac that has never connected can't tell whether the house has an admin PIN; nor can one that is
    /// connected but hasn't had Indigo's variables. A house without the plugin has none.
    func testShutUntilTheHouseIsKnown() throws {
        let session = AppSession(settings: settings, demo: false)
        XCTAssertFalse(session.profiles.mayChangeTestingFeatures)
        XCTAssertFalse(TestingFeatures.shared.set(.macPlanEditor, true))
        session.indigo.setForTests(.connected(.local), variables: [])
        XCTAssertFalse(session.profiles.mayChangeTestingFeatures)
        let daylight = try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"id": 900003, "name": "isDaylight", "value": "true"}"#.utf8))
        session.indigo.setForTests(.offline("test"), variables: [daylight])
        XCTAssertFalse(session.profiles.mayChangeTestingFeatures)
        session.indigo.setForTests(.connected(.local), variables: [daylight])
        XCTAssertTrue(session.profiles.mayChangeTestingFeatures)
    }

    /// Connected, the plugin there, its People not read yet: there may well be an admin PIN.
    func testShutUntilPeopleHaveArrived() throws {
        let session = AppSession(settings: settings, demo: false)
        XCTAssertFalse(session.profiles.heard)
        let status = #"{\"plugin\": \"0.20.4\", \"versions\": {\"people\": 3}}"#
        let variable = try JSONDecoder().decode(JSONValue.self, from: Data(
            (#"{"id": 900001, "name": "indigo_home_changes", "value": ""# + status + #""}"#).utf8))
        session.indigo.setForTests(.connected(.local), variables: [variable])
        XCTAssertTrue(session.profiles.pluginHasPeople)
        XCTAssertFalse(session.profiles.mayChangeTestingFeatures)
        session.profiles.takeForTests(people(3, admin: false))
        XCTAssertTrue(session.profiles.mayChangeTestingFeatures)
    }

    func testTheDemoHousesAdminCant() {
        let demo = AppSession(settings: settings, demo: true)
        demo.profiles.startSessionForTests()
        XCTAssertTrue(demo.profiles.isAdmin)
        XCTAssertFalse(demo.profiles.mayChangeTestingFeatures)
        XCTAssertFalse(TestingFeatures.shared.set(.macPlanEditor, true))
    }

    /// Reset switches everything off, and "this device had an admin" keeps the list shut afterwards.
    func testResetSwitchesThemOff() async {
        let session = AppSession(settings: settings, demo: false)
        session.profiles.takeForTests(people(3, admin: true))
        session.profiles.startSessionForTests()
        TestingFeatures.shared.set(.macPlanEditor, true)
        // An edit still running: the plans are forgotten first, with the editor still on, so switching it
        // off has nothing left to save to the old house.
        var sent = 0
        session.layout.variableSendForTests = { _, _, _ in sent += 1; return true }
        session.layout.beginEditing(.shared)
        session.layout.addArea(name: "Old House", imageName: nil, imageURL: nil)
        var onWhenForgotten: Bool?
        settings.forgetHouseCopies = {
            onWhenForgotten = TestingFeatures.shared.isOn(.macPlanEditor)
            session.layout.forgetHouse()
        }
        let ran = await DeviceReset.run(settings: settings, indigo: session.indigo, profiles: session.profiles)
        XCTAssertTrue(ran)
        XCTAssertEqual(onWhenForgotten, true)
        XCTAssertEqual(sent, 0)
        XCTAssertFalse(session.layout.isEditing)
        XCTAssertTrue(session.layout.layout.areas.isEmpty)
        XCTAssertFalse(TestingFeatures.shared.isOn(.macPlanEditor))
        XCTAssertFalse(session.profiles.mayChangeTestingFeatures)
    }

    /// Switching the plan editor off while a plan is being edited ends the edit the way Done does.
    func testSwitchingOffEndsAnEditAndSavesIt() throws {
        let session = AppSession(settings: settings, demo: false)
        session.profiles.startSessionForTests()
        TestingFeatures.shared.set(.macPlanEditor, true)
        session.layout.beginEditing(.shared)
        let area = session.layout.addArea(name: "Main Floor", imageName: nil, imageURL: nil)
        session.layout.addPlacement(kind: .device, objectId: 5, to: area)
        let plan = try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"id": 900002, "name": "floorplan_layout", "value": ""}"#.utf8))
        session.indigo.setForTests(.connected(.local), variables: [plan])
        var sent: [String] = []
        session.layout.variableSendForTests = { _, json, _ in sent.append(json); return true }
        TestingFeatures.shared.set(.macPlanEditor, false)
        XCTAssertFalse(session.layout.isEditing)
        XCTAssertEqual(session.layout.area(area)?.placements.count, 1)
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.contains("\"objectId\":5") ?? false)
    }
}
