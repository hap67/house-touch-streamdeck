import XCTest
@testable import IndigoHomeCore

/// Round 5's connection fixes: the split between who may change the connection (relaxed, safe by the key's
/// binding) and who may change the protections (strict, by the People copy kept here); a typed key not
/// taken with a refused address; the binding's key digest; the leftover key of a deleted install; "Use the
/// Saved Key Here" named and never plain; redirects refused; the reset clearing the old house.
@MainActor
final class ConnectionRound5Tests: XCTestCase {
    private var settings: ServerSettings!
    private var saved: (String, String, RouteMode, Bool)!
    private var host = ""

    override func setUp() async throws {
        settings = ServerSettings()
        saved = (settings.localHost, settings.reflectorName, settings.routeMode, settings.useProfilePermissions)
        host = "r5-test-\(UUID().uuidString.prefix(8).lowercased()).local"
        settings.isDemoSession = false
        settings.mayRebindKey = { false }
        settings.resetConnection()
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: ProfileStore.hadAdminKey)
        HostSecurity.forgetAll(host)
        settings.isDemoSession = false
        settings.resetConnection()
        settings.setRouteMode(saved.2)
        settings.commitConnection(host: saved.0, reflector: saved.1, apiKey: nil)
        settings.setUseProfilePermissions(saved.3)
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    /// The plugin's status variable as Indigo sends it: a plugin that keeps People.
    private func pluginVariable() throws -> JSONValue {
        let status = #"{\"plugin\": \"0.12.0\", \"versions\": {\"people\": 3}}"#
        return try json(#"{"id": 900001, "name": "indigo_home_changes", "value": ""# + status + #""}"#)
    }

    private func peopleWithAdminPIN() -> PeopleCopy {
        PeopleCopy(version: 3, adminPinSet: true, profiles: [], devices: [])
    }

    // MARK: Security M1 / correctness M1

    /// Offline, with permissions on and a People copy showing an admin PIN: the address and key may be
    /// fixed (the key only goes where it was typed for), but the permissions switch, certificates and the
    /// demo house stay shut.
    func testAnOfflineDeviceWithPermissionsOnCantOpenTheProtections() {
        let session = AppSession(settings: settings, demo: false)
        session.profiles.takeForTests(peopleWithAdminPIN())
        settings.setUseProfilePermissions(true)
        XCTAssertFalse(session.indigo.isConnected)
        XCTAssertTrue(session.profiles.mayChangeConnection)
        XCTAssertFalse(session.profiles.mayChangeProtection)
        // The store's own check, for Trust and Forget, follows the strict rule.
        XCTAssertFalse(session.indigo.mayTrustCertificate())
        IndigoTrust.trust(fingerprint: "ab", for: host)
        session.indigo.forgetSavedCertificate()
        XCTAssertEqual(IndigoTrust.pinnedFingerprint(for: host), "ab")
        // With permissions off, or no admin PIN in the copy, they open again.
        settings.setUseProfilePermissions(false)
        XCTAssertTrue(session.profiles.mayChangeProtection)
        settings.setUseProfilePermissions(true)
        // The house the admin was seen in now sends People without an admin PIN (round 6: the kept
        // "had an admin" goes only then).
        session.profiles.takeForTests(PeopleCopy(version: 4, adminPinSet: false, profiles: [], devices: []), live: true)
        XCTAssertTrue(session.profiles.mayChangeProtection)
        XCTAssertTrue(session.indigo.mayTrustCertificate())
    }

    /// Connected with the plugin's People and an admin PIN, permissions on: only an admin may change the
    /// connection. Then the key is refused (or the connection drops): the plugin's status is still in
    /// memory, but nobody can unlock now, so the address and key fields open; the protections don't.
    func testAConnectedThenRefusedDeviceCanEditTheAddressAndKey() throws {
        let session = AppSession(settings: settings, demo: false)
        session.indigo.setForTests(.connected(.local), variables: [try pluginVariable()])
        XCTAssertTrue(session.profiles.pluginHasPeople)
        session.profiles.takeForTests(peopleWithAdminPIN())
        settings.setUseProfilePermissions(true)
        XCTAssertFalse(session.profiles.mayChangeConnection)
        XCTAssertFalse(session.profiles.mayChangeProtection)

        session.indigo.setForTests(.offline("Indigo refused the API key."))
        XCTAssertTrue(session.profiles.pluginHasPeople)        // the stale status is still there
        XCTAssertFalse(session.profiles.adminPossibleNow)
        XCTAssertTrue(session.profiles.mayChangeConnection)
        XCTAssertFalse(session.profiles.mayChangeProtection)
        // And while reconnecting.
        session.indigo.setForTests(.connecting)
        XCTAssertTrue(session.profiles.mayChangeConnection)
    }

    // MARK: Security M2 / correctness L1

    func testATypedKeyIsNotTakenWithARefusedAddress() {
        let problem = settings.commitConnection(host: host + "/typo", reflector: "", apiKey: "new-key")
        XCTAssertNotNil(problem)
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertEqual(settings.keyBinding?.localHost, host)
        XCTAssertEqual(settings.keyHeldBack, ServerSettings.keyHeldBackText)
        XCTAssertTrue(problem?.contains(ServerSettings.keyHeldBackText) ?? false)
        // Fixed, the same key goes with it and is bound to the fixed address.
        XCTAssertNil(settings.commitConnection(host: "fixed-" + host, reflector: "", apiKey: "new-key"))
        XCTAssertEqual(settings.apiKey, "new-key")
        XCTAssertEqual(settings.keyBinding?.localHost, "fixed-" + host)
        XCTAssertNil(settings.keyHeldBack)
        HostSecurity.forgetAll("fixed-" + host)
        // An empty key field with a refused address says nothing about the key.
        settings.commitConnection(host: "bad host", reflector: "", apiKey: nil)
        XCTAssertNil(settings.keyHeldBack)
    }

    // MARK: Correctness L2

    func testABindingMadeForAnotherKeyIsDroppedAtLaunch() throws {
        let suite = "r5-binding-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        // The new key's binding was saved, but the keychain kept the old key.
        let newBinding = KeyBinding(localHost: "new.local", reflector: nil, plain: false, keyHash: KeyBinding.hash("new"))
        d.set(try JSONEncoder().encode(newBinding), forKey: "apiKeyBinding")
        let loaded = try XCTUnwrap(ServerSettings.loadBinding(d, apiKey: "old", localHost: "new.local", reflectorName: ""))
        XCTAssertNil(loaded.localHost)
        XCTAssertNil(loaded.reflector)
        XCTAssertFalse(loaded.allows(URL(string: "wss://new.local:8176")!))
        // Saved so: the next launch doesn't bind the old key to the saved address as an old install would.
        let again = try XCTUnwrap(ServerSettings.loadBinding(d, apiKey: "old", localHost: "new.local", reflectorName: ""))
        XCTAssertNil(again.localHost)
        // The matching key keeps its binding.
        d.set(try JSONEncoder().encode(newBinding), forKey: "apiKeyBinding")
        XCTAssertEqual(ServerSettings.loadBinding(d, apiKey: "new", localHost: "x", reflectorName: ""), newBinding)
        // A binding from round 4 (no digest) is kept and given the key's digest.
        d.set(try JSONEncoder().encode(KeyBinding(localHost: "old.local", reflector: nil, plain: false)), forKey: "apiKeyBinding")
        let upgraded = try XCTUnwrap(ServerSettings.loadBinding(d, apiKey: "old", localHost: "", reflectorName: ""))
        XCTAssertEqual(upgraded.localHost, "old.local")
        XCTAssertEqual(upgraded.keyHash, KeyBinding.hash("old"))
        // Bindings made by a commit carry the digest.
        XCTAssertEqual(settings.keyBinding?.keyHash, KeyBinding.hash("secret"))
    }

    // MARK: Security L5

    func testAKeyLeftByADeletedInstallIsRecognized() throws {
        let suite = "r5-leftover-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertTrue(ServerSettings.isLeftoverKey(d, apiKey: "k", localHost: "", reflectorName: " "))
        XCTAssertFalse(ServerSettings.isLeftoverKey(d, apiKey: "", localHost: "", reflectorName: ""))
        XCTAssertFalse(ServerSettings.isLeftoverKey(d, apiKey: "k", localHost: "indigo-mac.local", reflectorName: ""))
        XCTAssertFalse(ServerSettings.isLeftoverKey(d, apiKey: "k", localHost: "", reflectorName: "myhouse"))
        d.set(Data("{}".utf8), forKey: "apiKeyBinding")
        XCTAssertFalse(ServerSettings.isLeftoverKey(d, apiKey: "k", localHost: "", reflectorName: ""))
        d.removeObject(forKey: "apiKeyBinding")
        d.set("indigo-mac.local", forKey: "keyAddress")
        XCTAssertFalse(ServerSettings.isLeftoverKey(d, apiKey: "k", localHost: "", reflectorName: ""))
    }

    // MARK: Security L2

    func testUseTheSavedKeyHereNamesWhereAndNeverGoesPlain() {
        settings.mayRebindKey = { true }
        XCTAssertNil(settings.rebindTarget)                         // already belongs here
        settings.commitConnection(host: "ws://" + host, reflector: "", apiKey: nil)
        XCTAssertNil(settings.rebindTarget)                         // never to a plain address
        XCTAssertFalse(settings.rebindKey())
        XCTAssertEqual(settings.keyBinding?.plain, false)
        settings.commitConnection(host: "other-" + host, reflector: "myhouse", apiKey: nil)
        XCTAssertEqual(settings.rebindTarget?.places, "other-\(host) and myhouse.indigodomo.net")
        XCTAssertTrue(settings.rebindKey())
        XCTAssertEqual(settings.keyBinding?.localHost, "other-" + host)
        XCTAssertEqual(settings.keyBinding?.keyHash, KeyBinding.hash("secret"))
        HostSecurity.forgetAll("other-" + host)
    }

    // MARK: Security L1

    func testRedirectsAreNeverFollowed() async throws {
        let url = URL(string: "https://\(host):8176/message/x/admin_unlock/")!
        let task = URLSession.shared.dataTask(with: url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                                     headerFields: ["Location": "http://evil.example.com/"]))
        let next = await IndigoTrust.shared.urlSession(IndigoTrust.makeSession(), task: task,
                                                       willPerformHTTPRedirection: response,
                                                       newRequest: URLRequest(url: URL(string: "http://evil.example.com/")!))
        XCTAssertNil(next)
    }

    // MARK: Interface L4

    func testARefusedAddressSaysWhatIsWrong() {
        let lead = ConnectionRule.addressRefusedLead
        let path = ConnectionRule.addressProblem("indigo-mac.local:8176/v2/api")
        XCTAssertEqual(path, "\(lead) Remove everything after the port: \u{201C}/v2/api\u{201D}.")
        XCTAssertTrue(ConnectionRule.addressProblem("indigo-mac.local?x=1")?.contains("after the name") ?? false)
        XCTAssertTrue(ConnectionRule.addressProblem("me@indigo-mac.local")?.contains("\u{201C}me@\u{201D}") ?? false)
        XCTAssertEqual(ConnectionRule.addressProblem("indigo-mac local"), "\(lead) Take out the spaces.")
        XCTAssertEqual(ConnectionRule.addressProblem("indigo-mac.local:99999"),
                       "\(lead) The port after the colon must be a number from 1 to 65535.")
        XCTAssertTrue(ConnectionRule.addressProblem("http://")?.hasPrefix(lead) ?? false)
        XCTAssertTrue(ConnectionRule.addressProblem("bal..dur")?.hasPrefix(lead) ?? false)
        XCTAssertNil(ConnectionRule.addressProblem("indigo-mac.local:8176"))
    }

    // MARK: Correctness L4

    func testASetupClashWithTheSameContentIsNoClash() {
        let device = UUID(), profile = UUID()
        var mine = DeviceConfig(device: device, profile: profile)
        mine.version = 2
        var theirs = mine
        theirs.version = 3
        XCTAssertTrue(ProfileStore.sameSetup(theirs, mine))
        theirs.layouts["phone"] = ProfileLayout()
        XCTAssertFalse(ProfileStore.sameSetup(theirs, mine))
    }

    // MARK: Security L3 / L4, correctness L3 / L7

    func testResetForgetsTheOldHouse() async throws {
        let session = AppSession(settings: settings, demo: false)
        session.indigo.setForTests(.connected(.local), variables: [try pluginVariable()])
        session.profiles.takeForTests(peopleWithAdminPIN())
        IndigoTrust.trust(fingerprint: "ab", for: host)
        // The house's copies on disk are the session's own step (`DeviceReset.forgetHouseCopies`); replaced
        // here so the test doesn't delete files in this Mac's own folders.
        var forgotCopies = false
        settings.forgetHouseCopies = { forgotCopies = true }
        let ran = await DeviceReset.run(settings: settings, indigo: session.indigo, profiles: session.profiles)
        XCTAssertTrue(ran)
        XCTAssertNil(settings.keyGrant)
        XCTAssertEqual(settings.localHost, "")
        XCTAssertNil(IndigoTrust.pinnedFingerprint(for: host))
        XCTAssertTrue(session.indigo.variables.isEmpty)
        XCTAssertTrue(session.indigo.devices.isEmpty)
        XCTAssertFalse(session.indigo.keyRefused)
        XCTAssertNil(session.indigo.certificateMismatch)
        XCTAssertNil(session.indigo.variablesRefreshedAt)
        XCTAssertFalse(session.indigo.isConnected)
        XCTAssertFalse(session.profiles.adminPinSet)
        XCTAssertFalse(session.profiles.hasOwnerRules)
        XCTAssertFalse(session.profiles.enforcePermissions)
        XCTAssertTrue(forgotCopies)
        // Never inside the demo house.
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
        let demo = AppSession(settings: settings, demo: true)
        let ranInDemo = await DeviceReset.run(settings: settings, indigo: demo.indigo, profiles: demo.profiles)
        XCTAssertFalse(ranInDemo)
        XCTAssertNotNil(settings.keyGrant)
    }
}
