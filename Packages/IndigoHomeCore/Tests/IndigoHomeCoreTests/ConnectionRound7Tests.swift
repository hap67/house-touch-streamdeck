import XCTest
@testable import IndigoHomeCore

/// Round 7's connection fixes: "this device had an admin" cleared only by People from a host the admin was
/// seen at; the key's binding loaded at launch without being saved or removed by an observer.
@MainActor
final class ConnectionRound7Tests: XCTestCase {
    private var settings: ServerSettings!
    private var saved: (String, String, RouteMode, Bool)!
    private var host = ""
    private var fake: String { "fake-" + host }
    private let reflector = "r7-house"

    override func setUp() async throws {
        settings = ServerSettings()
        saved = (settings.localHost, settings.reflectorName, settings.routeMode, settings.useProfilePermissions)
        host = "r7-test-\(UUID().uuidString.prefix(8).lowercased()).local"
        settings.isDemoSession = false
        settings.mayRebindKey = { false }
        settings.resetConnection()
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
        ServerSettings.protectedDataAvailable = { !Keychain.isLocked(account: "apiKey") }
        settings.isDemoSession = false
        settings.resetConnection()
        settings.setRouteMode(saved.2)
        settings.commitConnection(host: saved.0, reflector: saved.1, apiKey: nil)
        settings.setUseProfilePermissions(saved.3)
    }

    private func copy(_ version: Int, admin: Bool) -> PeopleCopy {
        PeopleCopy(version: version, adminPinSet: admin, profiles: [], devices: [])
    }

    // MARK: Security L1

    /// The reviewer's case: a made-up home address beside the real Reflector name. The admin was seen
    /// through the Reflector; People from the made-up address without an admin PIN doesn't clear it, though
    /// that address is one of the places the key is bound to. The Reflector's own People does.
    func testOnlyTheHostTheAdminWasSeenAtClearsIt() {
        let session = AppSession(settings: settings, demo: false)
        settings.commitConnection(host: fake, reflector: reflector, apiKey: "secret")
        let reflectorHost = KeyBinding.reflectorHost(reflector)
        session.profiles.takeForTests(copy(3, admin: true), live: true, from: reflectorHost)
        XCTAssertTrue(session.profiles.hadAdmin)
        XCTAssertEqual(UserDefaults.standard.array(forKey: ProfileStore.hadAdminKey) as? [String], [reflectorHost])

        session.profiles.takeForTests(copy(4, admin: false), live: true, from: fake)
        XCTAssertTrue(session.profiles.hadAdmin)
        settings.setUseProfilePermissions(true)
        XCTAssertFalse(session.profiles.mayChangeProtection)

        session.profiles.takeForTests(copy(5, admin: false), live: true, from: reflectorHost)
        XCTAssertFalse(session.profiles.hadAdmin)
        XCTAssertTrue(session.profiles.mayChangeProtection)
    }

    // MARK: Correctness L1

    /// `ServerSettings()` itself, launched with a saved binding but no key from the keychain this time: the
    /// binding stays saved (the round-6 `didSet` removed it at the end of `init`).
    func testLaunchWithoutTheKeyKeepsTheBinding() throws {
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
        let data = try XCTUnwrap(UserDefaults.standard.data(forKey: "apiKeyBinding"))
        Keychain.set("", account: "apiKey")
        ServerSettings.protectedDataAvailable = { true }

        let launched = ServerSettings()
        XCTAssertNil(launched.keyBinding)
        XCTAssertEqual(UserDefaults.standard.data(forKey: "apiKeyBinding"), data)
        // (The key coming back next launch is `loadBinding`'s, tested in round 6: the keychain can't be
        // written from `swift test`.)
    }

    /// Protected data unreadable at launch (before the first unlock): `init` writes nothing about the binding.
    func testLaunchBeforeFirstUnlockWritesNothing() throws {
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
        UserDefaults.standard.removeObject(forKey: "apiKeyBinding")
        UserDefaults.standard.removeObject(forKey: "apiKeyBindingMigrated")
        ServerSettings.protectedDataAvailable = { false }

        let launched = ServerSettings()
        XCTAssertNil(launched.keyBinding?.localHost)              // belongs nowhere this launch
        XCTAssertNil(UserDefaults.standard.data(forKey: "apiKeyBinding"))
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "apiKeyBindingMigrated"))
    }
}
