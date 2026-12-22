import XCTest
@testable import IndigoHomeCore

/// Round 6's connection fixes: certificates and changed-certificate questions kept per host whatever the
/// address does; "this device had an admin" carried across Reset; the key's binding never removed at
/// launch, the round-4 migration once, the leftover-key rule only when it can be sure; the reset
/// generation.
@MainActor
final class ConnectionRound6Tests: XCTestCase {
    private var settings: ServerSettings!
    private var saved: (String, String, RouteMode, Bool)!
    private var host = ""
    private var other: String { "other-" + host }

    override func setUp() async throws {
        settings = ServerSettings()
        saved = (settings.localHost, settings.reflectorName, settings.routeMode, settings.useProfilePermissions)
        host = "r6-test-\(UUID().uuidString.prefix(8).lowercased()).local"
        settings.isDemoSession = false
        settings.mayRebindKey = { false }
        settings.resetConnection()
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
        HostSecurity.forgetAll(host)
        HostSecurity.forgetAll(other)
        settings.isDemoSession = false
        settings.resetConnection()
        settings.setRouteMode(saved.2)
        settings.commitConnection(host: saved.0, reflector: saved.1, apiKey: nil)
        settings.setUseProfilePermissions(saved.3)
    }

    // MARK: Security M1

    /// The reviewer's case: offline, the address pointed elsewhere and back. The pin and the changed
    /// certificate's question are both still there; only Forget (or Trust, or Reset) clears them.
    func testAddressAwayAndBackKeepsThePinAndTheQuestion() {
        let session = AppSession(settings: settings, demo: false)
        IndigoTrust.trust(fingerprint: "ab", for: host)
        HostSecurity.markSpeaksTLS(host)
        let mismatch = IndigoTrust.Mismatch(host: host, saved: "ab", presented: "cd")
        session.indigo.noteMismatchForTests(mismatch)
        XCTAssertEqual(session.indigo.certificateMismatch, mismatch)

        settings.commitConnection(host: other, reflector: "", apiKey: nil)
        XCTAssertNil(session.indigo.certificateMismatch)          // not this address's question
        XCTAssertEqual(IndigoTrust.pinnedFingerprint(for: host), "ab")
        settings.commitConnection(host: host, reflector: "", apiKey: nil)
        XCTAssertEqual(session.indigo.certificateMismatch, mismatch)
        XCTAssertEqual(IndigoTrust.pinnedFingerprint(for: host), "ab")
        XCTAssertTrue(HostSecurity.speaksTLS(host))

        // Forget, where the strict rule allows it (permissions off here), clears both.
        session.indigo.mayTrustCertificate = { true }
        session.indigo.forgetSavedCertificate()
        XCTAssertNil(session.indigo.certificateMismatch)
        XCTAssertNil(IndigoTrust.pinnedFingerprint(for: host))
    }

    // MARK: Security L1

    private func noAdmin(_ version: Int) -> PeopleCopy {
        PeopleCopy(version: version, adminPinSet: false, profiles: [], devices: [])
    }

    /// Reset (open to anyone) empties the People copy, but "this device had an admin" stays: with
    /// permissions on, the protections stay shut. Another server's People without an admin PIN doesn't
    /// clear it; the house it was seen in does.
    func testResetKeepsThatThisDeviceHadAnAdmin() async {
        let session = AppSession(settings: settings, demo: false)
        settings.forgetHouseCopies = {}
        session.profiles.takeForTests(PeopleCopy(version: 3, adminPinSet: true, profiles: [], devices: []))
        XCTAssertTrue(session.profiles.hadAdmin)
        settings.setUseProfilePermissions(true)

        let ran = await DeviceReset.run(settings: settings, indigo: session.indigo, profiles: session.profiles)
        XCTAssertTrue(ran)
        XCTAssertFalse(session.profiles.adminPinSet)
        XCTAssertTrue(session.profiles.hadAdmin)
        XCTAssertTrue(settings.useProfilePermissions)
        XCTAssertFalse(session.profiles.mayChangeProtection)
        XCTAssertFalse(session.indigo.mayTrustCertificate())
        XCTAssertTrue(session.profiles.mayChangeConnection)        // the address and key can still be set

        // Pointed at another server whose People has no admin PIN: still shut.
        settings.commitConnection(host: other, reflector: "", apiKey: "their-key")
        session.profiles.takeForTests(noAdmin(1), live: true)
        XCTAssertTrue(session.profiles.hadAdmin)
        XCTAssertFalse(session.profiles.mayChangeProtection)
        // The house the admin was seen in, without one now: open again.
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
        session.profiles.takeForTests(noAdmin(5), live: true)
        XCTAssertFalse(session.profiles.hadAdmin)
        XCTAssertTrue(session.profiles.mayChangeProtection)
    }

    /// The kept copy read at launch (not live) never clears it.
    func testOnlyALiveCopyClearsIt() {
        let session = AppSession(settings: settings, demo: false)
        session.profiles.takeForTests(PeopleCopy(version: 3, adminPinSet: true, profiles: [], devices: []))
        session.profiles.takeForTests(noAdmin(4))
        XCTAssertTrue(session.profiles.hadAdmin)
        // A new ProfileStore (the next launch) still knows.
        XCTAssertTrue(AppSession(settings: settings, demo: false).profiles.hadAdmin)
    }

    // MARK: Security L2

    func testTheBindingIsNeverRemovedAtLaunchAndMigratesOnce() throws {
        let suite = "r6-binding-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let typed = KeyBinding(localHost: "indigo-mac.local", reflector: nil, plain: false, keyHash: KeyBinding.hash("k"))
        d.set(try JSONEncoder().encode(typed), forKey: "apiKeyBinding")
        // The keychain couldn't give the key this launch: the binding stays.
        XCTAssertNil(ServerSettings.loadBinding(d, apiKey: "", localHost: "evil.example.com", reflectorName: ""))
        XCTAssertNotNil(d.data(forKey: "apiKeyBinding"))
        // Next launch, the key is back: still bound where it was typed, not to the address saved now.
        XCTAssertEqual(ServerSettings.loadBinding(d, apiKey: "k", localHost: "evil.example.com", reflectorName: ""), typed)
        XCTAssertTrue(d.bool(forKey: "apiKeyBindingMigrated"))

        // Migrated already, and the binding gone somehow: the key belongs nowhere, never to the saved address.
        d.removeObject(forKey: "apiKeyBinding")
        let nowhere = try XCTUnwrap(ServerSettings.loadBinding(d, apiKey: "k", localHost: "evil.example.com", reflectorName: ""))
        XCTAssertNil(nowhere.localHost)
        XCTAssertFalse(nowhere.allows(URL(string: "wss://evil.example.com:8176")!))

        // Protected data not readable (launched before the first unlock): nothing written, nothing migrated.
        let suite2 = "r6-binding2-\(UUID().uuidString)"
        let d2 = try XCTUnwrap(UserDefaults(suiteName: suite2))
        defer { d2.removePersistentDomain(forName: suite2) }
        let locked = try XCTUnwrap(ServerSettings.loadBinding(d2, apiKey: "k", localHost: "indigo-mac.local", reflectorName: "",
                                                              mayWrite: false))
        XCTAssertNil(locked.localHost)
        XCTAssertNil(d2.data(forKey: "apiKeyBinding"))
        XCTAssertFalse(d2.bool(forKey: "apiKeyBindingMigrated"))
        // Readable next time: the one migration runs.
        XCTAssertEqual(ServerSettings.loadBinding(d2, apiKey: "k", localHost: "indigo-mac.local", reflectorName: "")?.localHost,
                       "indigo-mac.local")
    }

    func testALeftoverKeyIsDeletedOnlyWhenItCanBeSure() throws {
        let suite = "r6-leftover-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertTrue(ServerSettings.mayDeleteLeftoverKey(d, apiKey: "k", localHost: "", reflectorName: "", readable: true))
        // Before the first unlock, UserDefaults may read as empty: never deleted then.
        XCTAssertFalse(ServerSettings.mayDeleteLeftoverKey(d, apiKey: "k", localHost: "", reflectorName: "", readable: false))
        // The welcome was finished on this install: the key is this install's.
        d.set(true, forKey: "welcomeDone")
        XCTAssertFalse(ServerSettings.mayDeleteLeftoverKey(d, apiKey: "k", localHost: "", reflectorName: "", readable: true))
    }

    // MARK: Security L3

    func testResetMovesTheGeneration() {
        let before = settings.resetGeneration
        settings.commitConnection(host: other, reflector: "", apiKey: nil)
        XCTAssertEqual(settings.resetGeneration, before)
        settings.resetConnection()
        XCTAssertEqual(settings.resetGeneration, before + 1)
        settings.isDemoSession = true
        settings.resetConnection()
        XCTAssertEqual(settings.resetGeneration, before + 1)
    }
}
