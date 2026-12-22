import XCTest
@testable import IndigoHomeCore

/// "Editing one profile seems to change a different one" (owner, 18 November 2026): My Setup must follow
/// the Profile in use however it changes (the switcher, a lock set or removed here, People arriving from
/// another device, a kiosk launching), so an edit never lands on another Profile's setup.
@MainActor
final class ProfileFollowTests: XCTestCase {
    private var savedChoices: [String: Any?] = [:]
    private let keys = ["peopleActiveProfile", "peopleActiveProfileDemo"]
    private var folder: URL!

    private let jordan: Profile = {
        var profile = Profile(name: "Jordan")
        profile.id = UUID(uuidString: "D0000000-0000-4000-8000-000000000001")!
        return profile
    }()

    private let kitchen: Profile = {
        var profile = Profile(name: "Kitchen")
        profile.id = UUID(uuidString: "D0000000-0000-4000-8000-000000000002")!
        return profile
    }()

    override func setUp() async throws {
        for key in keys { savedChoices[key] = UserDefaults.standard.object(forKey: key) }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("people-follow-\(UUID().uuidString)")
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

    private func demoStore() -> ProfileStore {
        ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                     settings: ServerSettings(), demo: true)
    }

    private func thisDevice(_ store: ProfileStore, lockedTo: UUID?) -> InstalledDevice {
        InstalledDevice(id: store.deviceID, name: "Test iPad", model: "iPad", lockedTo: lockedTo, setUp: true)
    }

    private func people(_ store: ProfileStore, lockedTo: UUID?, version: Int = 1,
                        profiles: [Profile]? = nil) -> PeopleCopy {
        PeopleCopy(version: version, adminPinSet: false, profiles: profiles ?? [jordan, kitchen],
                   devices: [thisDevice(store, lockedTo: lockedTo)])
    }

    /// Lets the saves started by the store (the 600 ms wait, a left Profile's save) finish.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(900))
    }

    /// (a) Jordan hides Alerts; the device is then locked to Kitchen; an edit while Kitchen is in use changes
    /// Kitchen's setup and leaves Jordan's alone. (b) Removing the lock brings Jordan's own setup back.
    func testLockingAndUnlockingFollowsTheProfileInUse() async {
        let store = demoStore()
        store.takeForTests(people(store, lockedTo: nil))
        store.activate(jordan.id)
        XCTAssertEqual(store.activeID, jordan.id)

        store.setHidden(["alerts"], hidden: true, on: .medium)
        XCTAssertTrue(store.hides("alerts", on: .medium))
        await settle()

        store.saveDevice(thisDevice(store, lockedTo: kitchen.id))
        XCTAssertEqual(store.activeID, kitchen.id)
        XCTAssertFalse(store.hides("alerts", on: .medium), "Jordan's setup must not show for Kitchen")

        store.setHidden(["plans"], hidden: true, on: .medium)
        XCTAssertTrue(store.hides("plans", on: .medium))
        await settle()
        XCTAssertNil(store.configProblem)

        store.saveDevice(thisDevice(store, lockedTo: nil))
        XCTAssertEqual(store.activeID, jordan.id)
        XCTAssertTrue(store.hides("alerts", on: .medium), "Jordan's own setup is back")
        XCTAssertFalse(store.hides("plans", on: .medium), "Kitchen's edit didn't land on Jordan")
    }

    /// A change still waiting when the lock arrives is saved for the Profile it was made for.
    func testAWaitingChangeIsSavedForTheProfileItWasMadeFor() async {
        let store = demoStore()
        store.takeForTests(people(store, lockedTo: nil))
        store.activate(jordan.id)
        store.setHidden(["alerts"], hidden: true, on: .medium)
        store.saveDevice(thisDevice(store, lockedTo: kitchen.id))   // before the 600 ms wait is over
        await settle()
        XCTAssertNil(store.config)
        store.saveDevice(thisDevice(store, lockedTo: nil))
        XCTAssertTrue(store.hides("alerts", on: .medium))
    }

    /// (c) People arriving from another device that lock this one reload the setup, and so do People that
    /// remove the lock.
    func testPeopleArrivingThatChangeTheLockReloadTheSetup() async {
        let store = demoStore()
        store.takeForTests(people(store, lockedTo: nil))
        store.activate(jordan.id)
        store.setHidden(["alerts"], hidden: true, on: .medium)
        await settle()

        // The plugin's copy carries the change saved for Jordan (a Profile's setup lives in People now).
        store.takeForTests(people(store, lockedTo: kitchen.id, version: 2, profiles: store.profiles))
        XCTAssertEqual(store.activeID, kitchen.id)
        XCTAssertFalse(store.hides("alerts", on: .medium))
        store.setHidden(["browse"], hidden: true, on: .medium)
        XCTAssertTrue(store.hides("browse", on: .medium))
        await settle()

        store.takeForTests(people(store, lockedTo: nil, version: 3, profiles: store.profiles))
        XCTAssertEqual(store.activeID, jordan.id)
        XCTAssertTrue(store.hides("alerts", on: .medium))
        XCTAssertFalse(store.hides("browse", on: .medium))
    }

    /// On a locked device the switcher offers nothing, even in an admin session, and a pick doesn't change
    /// the Profile in use.
    func testALockedDeviceOffersNoOtherProfile() {
        let store = demoStore()
        store.takeForTests(people(store, lockedTo: kitchen.id))
        XCTAssertFalse(store.canSwitch)
        XCTAssertTrue(store.offered.isEmpty)
        store.activate(jordan.id)
        XCTAssertEqual(store.activeID, kitchen.id)
    }

    /// (d) A kiosk launching before the plugin answers shows its locked Profile's saved setup, not the
    /// one chosen on it before it was locked.
    func testAKioskLaunchLoadsTheLockedProfilesSetup() throws {
        let probe = demoStore()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func hiding(_ profile: Profile, _ item: String) -> Profile {
            var copy = profile
            copy.layouts[SizeClass.medium.apiKey] = { var layout = ProfileLayout(); layout.hiddenItems = [item]; return layout }()
            return copy
        }
        let copy = people(probe, lockedTo: kitchen.id, profiles: [hiding(jordan, "alerts"), hiding(kitchen, "plans")])
        try JSONEncoder().encode(copy).write(to: folder.appendingPathComponent("people.json"))
        UserDefaults.standard.set(jordan.id.uuidString, forKey: "peopleActiveProfile")

        let store = ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                                 settings: ServerSettings(), demo: false)
        XCTAssertEqual(store.activeID, kitchen.id)
        XCTAssertTrue(store.hides("plans", on: .medium))
        XCTAssertFalse(store.hides("alerts", on: .medium))
    }
}

/// A Profile's setup is the same on every device (owner, 26 November 2026): an edit made in a Profile
/// changes that Profile, on every size of screen, and switching shows the other Profile's.
@MainActor
final class ProfileSetupEverywhereTests: XCTestCase {
    func testEditSidebarChangesTheProfileOnEverySize() {
        let store = ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                                 settings: ServerSettings(), demo: true)
        var robin = Profile(name: "Robin")
        robin.id = UUID()
        var jordan = Profile(name: "Jordan")
        jordan.id = UUID()
        let device = InstalledDevice(id: store.deviceID, name: "iPad", model: "iPad", lockedTo: nil, setUp: true)
        store.takeForTests(PeopleCopy(version: 1, adminPinSet: false, profiles: [robin, jordan], devices: [device]))
        store.activate(robin.id)
        store.setHidden(["remote-1"], hidden: true, on: .small)
        for size in SizeClass.allCases {
            XCTAssertTrue(store.hides("remote-1", on: size), "hidden for Robin on \(size)")
        }
        XCTAssertEqual(store.profiles.first { $0.id == robin.id }?.layout(.large).hiddenItems, ["remote-1"])
        store.activate(jordan.id)
        XCTAssertFalse(store.hides("remote-1", on: .small), "Jordan's setup is his own")
        store.activate(robin.id)
        XCTAssertTrue(store.hides("remote-1", on: .large))
    }

    /// A device can have its own setup under a Profile, chosen on purpose; edits then stay on this device,
    /// and going back shows the Profile's again.
    func testADeviceCanHaveItsOwnSetupUnderAProfile() {
        let store = ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                                 settings: ServerSettings(), demo: true)
        var robin = Profile(name: "Robin")
        robin.id = UUID()
        let device = InstalledDevice(id: store.deviceID, name: "iPad", model: "iPad", lockedTo: nil, setUp: true)
        store.takeForTests(PeopleCopy(version: 1, adminPinSet: false, profiles: [robin], devices: [device]))
        store.activate(robin.id)
        store.setHidden(["a"], hidden: true, on: .medium)
        store.setOwnSetup(true)
        XCTAssertTrue(store.usesOwnSetup)
        XCTAssertTrue(store.hides("a", on: .medium), "starts as a copy of the Profile's")
        store.setHidden(["b"], hidden: true, on: .medium)
        XCTAssertTrue(store.hides("b", on: .medium))
        XCTAssertNil(store.profiles.first?.layout(.medium).hiddenItems?.firstIndex(of: "b"), "the Profile is left alone")
        store.setOwnSetup(false)
        XCTAssertFalse(store.hides("b", on: .medium))
        XCTAssertTrue(store.hides("a", on: .medium))
    }
}
