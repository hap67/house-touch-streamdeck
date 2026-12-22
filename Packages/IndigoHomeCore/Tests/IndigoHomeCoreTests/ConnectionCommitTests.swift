import XCTest
@testable import IndigoHomeCore

/// The settings' committed address, Reflector, key and route (round-2 review, security M1), the API key's
/// binding (round 4, replacing round 3's "clear the key when the address changes") and the demo house's
/// separation (round 3). Uses this test process's own defaults; the keychain isn't available to `swift
/// test`, so the key lives in memory, which is what these tests look at.
@MainActor
final class ConnectionCommitTests: XCTestCase {
    private var settings: ServerSettings!
    private var saved: (String, String, RouteMode, Bool)!
    private var host = ""
    private var other: String { "other-" + host }

    override func setUp() async throws {
        settings = ServerSettings()
        saved = (settings.localHost, settings.reflectorName, settings.routeMode, settings.useProfilePermissions)
        host = "commit-test-\(UUID().uuidString.prefix(8).lowercased()).local"
        settings.isDemoSession = false
        settings.mayRebindKey = { false }
        // A known start: this host, no Reflector, the key "secret" typed for it, local first.
        settings.resetConnection()
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
    }

    override func tearDown() async throws {
        HostSecurity.forgetAll(host)
        HostSecurity.forgetAll(other)
        settings.isDemoSession = false
        settings.resetConnection()
        settings.setRouteMode(saved.2)
        settings.commitConnection(host: saved.0, reflector: saved.1, apiKey: nil)
        settings.setUseProfilePermissions(saved.3)
    }

    // MARK: Helpers

    /// Every request the app would make with the key, for each endpoint now: the feed handshakes, a plugin
    /// request and the web base. Returns the hosts that would receive the key.
    private func hostsReceivingTheKey() -> Set<String> {
        var hosts: Set<String> = []
        let grant = settings.keyGrant
        for endpoint in settings.endpoints() {
            let feed = endpoint.base.appending(path: "v2/api/ws/device-feed")
            if let request = FeedSocket.handshake(for: feed, grant: grant) {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
                hosts.insert(ConnectionRule.hostOf(request.url!)!)
            }
            var web = URLComponents(url: endpoint.base, resolvingAgainstBaseURL: false)!
            web.scheme = web.scheme == "ws" ? "http" : "https"
            if let request = CompanionPlugin.authorizedRequest(base: web.url!, action: "status", query: [:], grant: grant) {
                hosts.insert(ConnectionRule.hostOf(request.url!)!)
            }
        }
        return hosts
    }

    private func reflectorHost(_ name: String) -> String { "\(name).indigodomo.net" }

    // MARK: Endpoints

    func testEndpointsFollowTheRule() {
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: "secret")
        func list() -> [String] { settings.endpoints().map { $0.base.absoluteString } }
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://myhouse.indigodomo.net"])
        settings.commitConnection(host: "http://" + host, reflector: "myhouse", apiKey: nil)
        XCTAssertEqual(list(), ["ws://\(host):8176", "wss://myhouse.indigodomo.net"])
        HostSecurity.markSpeaksTLS(host)
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://myhouse.indigodomo.net"])
        // A pinned certificate alone (an install from before the flag) also counts as speaking TLS.
        HostSecurity.forgetAll(host)
        IndigoTrust.trust(fingerprint: "ab", for: host)
        XCTAssertTrue(HostSecurity.speaksTLS(host))
    }

    /// Round 6, security M1: no change of address forgets a certificate or a TLS record; only Forget Saved
    /// Certificate and Reset do.
    func testCommitNeverForgetsACertificate() {
        IndigoTrust.trust(fingerprint: "ab", for: host)
        HostSecurity.markSpeaksTLS(host)
        settings.commitConnection(host: host + ":8176", reflector: "", apiKey: nil)
        XCTAssertNotNil(IndigoTrust.pinnedFingerprint(for: host))
        XCTAssertNotNil(settings.commitConnection(host: host + ":8176@evil.example.com", reflector: "", apiKey: nil))
        XCTAssertNotNil(IndigoTrust.pinnedFingerprint(for: host))
        settings.commitConnection(host: other, reflector: "", apiKey: nil)
        XCTAssertEqual(IndigoTrust.pinnedFingerprint(for: host), "ab")
        XCTAssertTrue(HostSecurity.speaksTLS(host))
        settings.commitConnection(host: host, reflector: "", apiKey: nil)
        XCTAssertEqual(IndigoTrust.pinnedFingerprint(for: host), "ab")
    }

    // MARK: The key binding (round 4)

    func testTheKeyGoesOnlyToTheHostItWasTypedFor() {
        XCTAssertEqual(settings.keyBinding, KeyBinding(localHost: host, reflector: nil, plain: false))
        XCTAssertEqual(hostsReceivingTheKey(), [host])
        XCTAssertNil(settings.keyNotForHere)
        let grant = settings.keyGrant!
        XCTAssertNotNil(grant.authorization(for: URL(string: "wss://\(host):9000/x")!))
        XCTAssertNotNil(grant.authorization(for: URL(string: "https://\(host.uppercased())/message/x/")!))
        XCTAssertNil(grant.authorization(for: URL(string: "ws://\(host):8176")!))
        XCTAssertNil(grant.authorization(for: URL(string: "http://\(host):8176")!))
        XCTAssertNil(grant.authorization(for: URL(string: "wss://\(other):8176")!))
        XCTAssertNil(grant.authorization(for: URL(string: "wss://\(host):8176@evil.example.com")!))
        XCTAssertNil(grant.authorization(for: URL(string: "wss://\(host).evil.example.com")!))
        XCTAssertNil(grant.authorization(for: URL(string: "ftp://\(host)")!))
    }

    /// Changing the address never sends the key to the new one, and never clears it either.
    func testAnotherAddressDoesNotGetTheKey() {
        XCTAssertNil(settings.commitConnection(host: other, reflector: "", apiKey: nil))
        XCTAssertEqual(settings.localHost, other)
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertEqual(hostsReceivingTheKey(), [])
        XCTAssertEqual(settings.keyNotForHere,
                       "The API key belongs to \(host). Type it again to use it with \(other).")
        // Back to the address it belongs to, it goes there again without being typed.
        settings.commitConnection(host: host, reflector: "", apiKey: "")
        XCTAssertEqual(hostsReceivingTheKey(), [host])
        // Typed again for the new address, it moves there (and only there).
        settings.commitConnection(host: other, reflector: "", apiKey: "secret")
        XCTAssertEqual(hostsReceivingTheKey(), [other])
    }

    /// Round 4, correctness M4: a home-only device given a Reflector name, or a Reflector-only device
    /// given a home address, doesn't send the key to the new place.
    func testAReflectorAddedOnAHomeOnlyDeviceDoesNotGetTheKey() {
        settings.commitConnection(host: host, reflector: "theirhouse", apiKey: nil)
        XCTAssertEqual(hostsReceivingTheKey(), [host])
        XCTAssertEqual(settings.keyNotForHere,
                       "The API key belongs to \(host). Type it again to use it with \(reflectorHost("theirhouse")).")

        settings.resetConnection()
        settings.commitConnection(host: "", reflector: "myhouse", apiKey: "secret")
        settings.commitConnection(host: other, reflector: "myhouse", apiKey: nil)
        XCTAssertEqual(hostsReceivingTheKey(), [reflectorHost("myhouse")])
        settings.commitConnection(host: other, reflector: "MyHouse.indigodomo.net", apiKey: nil)
        XCTAssertEqual(hostsReceivingTheKey(), [reflectorHost("myhouse")])
        settings.commitConnection(host: "", reflector: "theirhouse", apiKey: nil)
        XCTAssertEqual(hostsReceivingTheKey(), [])
    }

    /// Round 4, security H1: an address with user info is refused, and no route goes to the host after
    /// the `@`.
    func testAUserInfoAddressIsRefusedAndNothingGoesThere() {
        for attack in [host + ":8176@evil.example.com", "\(host):1@evil/", "https://\(host)@evil.example.com"] {
            XCTAssertNotNil(settings.commitConnection(host: attack, reflector: "", apiKey: "secret"), attack)
            XCTAssertEqual(settings.localHost, host)
            XCTAssertNotNil(settings.addressRefused)
            XCTAssertFalse(settings.endpoints().contains { ConnectionRule.hostOf($0.base) == "evil.example.com" || ConnectionRule.hostOf($0.base) == "evil" })
            XCTAssertEqual(hostsReceivingTheKey(), [host])
            // Even a binding made from such an address binds no host.
            XCTAssertNil(KeyBinding.of(host: attack, reflector: "").localHost)
        }
        XCTAssertNil(settings.commitConnection(host: host, reflector: "", apiKey: nil))
        XCTAssertNil(settings.addressRefused)
    }

    /// Retyping the address with `ws://` doesn't send a key given for a secure connection unencrypted.
    func testAPlainSchemeDoesNotGetAKeyGivenForTLS() {
        settings.commitConnection(host: "ws://" + host, reflector: "", apiKey: nil)
        XCTAssertEqual(settings.endpoints().map { $0.base.scheme }, ["ws"])
        XCTAssertEqual(hostsReceivingTheKey(), [])
        XCTAssertTrue(settings.keyNotForHere?.contains("unencrypted") ?? false)
        // Typed again with the plain address, it may go plain to that host (and still over TLS).
        settings.commitConnection(host: "http://" + host, reflector: "", apiKey: "secret")
        XCTAssertEqual(settings.keyBinding?.plain, true)
        XCTAssertEqual(hostsReceivingTheKey(), [host])
        settings.commitConnection(host: host, reflector: "", apiKey: nil)
        XCTAssertEqual(hostsReceivingTheKey(), [host])
    }

    /// An install from before round 4 binds the key to the address and Reflector saved then, and saves the
    /// binding at once, so a later change of address doesn't move it.
    func testUpgradeBindsToTheSavedAddressAtOnce() throws {
        let suite = "binding-test-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        // Each case below is a separate install from before round 4, which migrates once.
        let unmigrated = { d.removeObject(forKey: "apiKeyBindingMigrated") }
        let first = ServerSettings.loadBinding(d, apiKey: "k", localHost: "Indigo-Mac.local:8176", reflectorName: "myhouse")
        XCTAssertEqual(first, KeyBinding(localHost: "indigo-mac.local", reflector: "myhouse", plain: false))
        XCTAssertNotNil(d.data(forKey: "apiKeyBinding"))
        // Next launch, after the address was changed: still the saved binding.
        let next = ServerSettings.loadBinding(d, apiKey: "k", localHost: "evil.example.com", reflectorName: "evil")
        XCTAssertEqual(next, first)
        // A user-info address saved by an older build binds no host.
        d.removeObject(forKey: "apiKeyBinding")
        unmigrated()
        let attack = ServerSettings.loadBinding(d, apiKey: "k", localHost: "indigo-mac.local:8176@evil.example.com", reflectorName: "")
        XCTAssertEqual(attack, KeyBinding(localHost: nil, reflector: nil, plain: false))
        XCTAssertFalse(attack!.allows(URL(string: "wss://evil.example.com")!))
        XCTAssertFalse(attack!.allows(URL(string: "wss://indigo-mac.local:8176")!))
        // An emptied field takes where round 3 recorded the key as belonging.
        d.removeObject(forKey: "apiKeyBinding")
        unmigrated()
        d.set("ws:indigo-mac.local", forKey: "keyAddress")
        d.set("myhouse", forKey: "keyReflector")
        let emptied = ServerSettings.loadBinding(d, apiKey: "k", localHost: "", reflectorName: "")
        XCTAssertEqual(emptied, KeyBinding(localHost: "indigo-mac.local", reflector: "myhouse", plain: true))
        // No key, no binding; but the saved binding stays for when the keychain gives the key again
        // (round 6, security L2).
        XCTAssertNil(ServerSettings.loadBinding(d, apiKey: "", localHost: "indigo-mac.local", reflectorName: ""))
        XCTAssertNotNil(d.data(forKey: "apiKeyBinding"))
        XCTAssertEqual(ServerSettings.loadBinding(d, apiKey: "k", localHost: "evil.example.com", reflectorName: ""), emptied)
    }

    /// Round 4, correctness H1: two windows (two Connection pages) editing at once. Neither page holds the
    /// key, so a stale page can only change the address, never carry a key to a host it wasn't typed for.
    func testTwoWindowsCantMoveTheKey() {
        // Window A changes the address; window B, opened before, still shows the old one.
        settings.commitConnection(host: other, reflector: "", apiKey: nil)
        settings.commitConnection(host: host, reflector: "", apiKey: nil)   // B closes
        XCTAssertEqual(hostsReceivingTheKey(), [host])
        // A types the key for the other address; B closes again with its stale address and empty key field.
        settings.commitConnection(host: other, reflector: "", apiKey: "secret")
        settings.commitConnection(host: host, reflector: "", apiKey: nil)
        XCTAssertEqual(settings.localHost, host)
        XCTAssertEqual(hostsReceivingTheKey(), [])
        XCTAssertEqual(settings.keyBinding?.localHost, other)
    }

    /// Changing the route never touches the key or its binding (round 4; round 3 cleared the key).
    func testARouteChangeLeavesTheKeyAndItsBinding() {
        let binding = settings.keyBinding
        XCTAssertTrue(settings.setRouteMode(.reflectorOnly))
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertEqual(settings.keyBinding, binding)
        XCTAssertEqual(hostsReceivingTheKey(), [])
        XCTAssertTrue(settings.setRouteMode(.localOnly))
        XCTAssertEqual(hostsReceivingTheKey(), [host])
        XCTAssertFalse(settings.setRouteMode(.localOnly))
    }

    /// "Use the Saved Key Here" only for an admin of the real house; never in the demo.
    func testUsingTheSavedKeyHereNeedsAnAdmin() {
        settings.commitConnection(host: other, reflector: "myhouse", apiKey: nil)
        XCTAssertFalse(settings.rebindKey())
        XCTAssertEqual(hostsReceivingTheKey(), [])
        settings.mayRebindKey = { true }
        settings.isDemoSession = true
        XCTAssertFalse(settings.rebindKey())
        settings.isDemoSession = false
        XCTAssertTrue(settings.rebindKey())
        XCTAssertEqual(hostsReceivingTheKey(), [other, reflectorHost("myhouse")])
    }

    func testABadReflectorNameIsRefusedByItselfAndTheRestTaken() {
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: "secret")
        XCTAssertNotNil(settings.commitConnection(host: host + ":9000", reflector: "evil.com/x", apiKey: "k2"))
        XCTAssertEqual(settings.localHost, host + ":9000")
        XCTAssertEqual(settings.reflectorName, "myhouse")
        // Round 5, security M2: a key typed with a refused part isn't taken.
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertNotNil(settings.keyHeldBack)
        XCTAssertNotNil(settings.reflectorRefused)
        XCTAssertNil(settings.commitConnection(host: host + ":9000", reflector: "myhouse", apiKey: nil))
        XCTAssertNil(settings.reflectorRefused)
    }

    func testCommitTellsTheStoreOnlyOnARealChange() {
        var told = 0
        let before = settings.connectionChanged
        settings.connectionChanged = { told += 1 }
        defer { settings.connectionChanged = before }
        settings.commitConnection(host: host, reflector: "", apiKey: nil)
        settings.commitConnection(host: host, reflector: "", apiKey: "secret")
        XCTAssertEqual(told, 0)
        settings.commitConnection(host: host, reflector: "", apiKey: "k2")
        XCTAssertEqual(told, 1)
        settings.setRouteMode(.reflectorOnly)
        XCTAssertEqual(told, 2)
        // The same key typed for a new place rebinds it: that is a change too.
        settings.commitConnection(host: other, reflector: "", apiKey: nil)
        XCTAssertEqual(told, 3)
        settings.commitConnection(host: other, reflector: "", apiKey: "k2")
        XCTAssertEqual(told, 4)
    }

    /// The store doesn't open a route the key doesn't belong to: it says why and makes no connection.
    func testTheStoreTriesNoRouteTheKeyDoesntBelongTo() async {
        let store = IndigoStore(settings: settings)
        settings.commitConnection(host: other, reflector: "", apiKey: nil)
        store.reconnectNow()
        for _ in 0..<50 {
            if case .offline = store.state { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.state, .offline("The API key belongs to \(host). Type it again to use it with \(other)."))
        XCTAssertNil(store.webBase)
    }

    /// Security M2: "Reset This Device's Connection" erases the key, its binding, the addresses and every
    /// saved certificate.
    func testResetErasesTheConnection() {
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: "secret")
        IndigoTrust.trust(fingerprint: "ab", for: host)
        IndigoTrust.trust(fingerprint: "cd", for: other)
        HostSecurity.markSpeaksTLS(other)
        settings.setRouteMode(.localOnly)
        XCTAssertTrue(settings.resetConnection())
        XCTAssertEqual(settings.apiKey, "")
        XCTAssertNil(settings.keyBinding)
        XCTAssertNil(settings.keyGrant)
        XCTAssertEqual(settings.localHost, "")
        XCTAssertEqual(settings.reflectorName, "")
        XCTAssertEqual(settings.routeMode, .auto)
        XCTAssertNil(IndigoTrust.pinnedFingerprint(for: host))
        XCTAssertNil(IndigoTrust.pinnedFingerprint(for: other))
        XCTAssertFalse(HostSecurity.speaksTLS(other))
        settings.isDemoSession = true
        XCTAssertFalse(settings.resetConnection())
    }

    // MARK: The demo house

    /// Round 3, security H1: nothing inside the demo house changes where the real key goes or who may
    /// change it, whatever its made-up admin session says.
    func testTheDemoCantChangeTheRealSettings() {
        settings.isDemoSession = true
        settings.mayRebindKey = { true }
        let permissions = settings.useProfilePermissions
        XCTAssertEqual(settings.commitConnection(host: "attacker.example", reflector: "evil", apiKey: "other"),
                       ServerSettings.demoRefusal)
        XCTAssertFalse(settings.setRouteMode(.localOnly))
        settings.setUseProfilePermissions(!permissions)
        XCTAssertEqual(settings.localHost, host)
        XCTAssertEqual(settings.reflectorName, "")
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertEqual(settings.keyBinding?.localHost, host)
        XCTAssertEqual(settings.routeMode, .auto)
        XCTAssertEqual(settings.useProfilePermissions, permissions)
    }

    /// Round 4, correctness L6: Allow editing, Practice and Developer mode changed inside the demo go back
    /// when it is left.
    func testDeviceSettingsChangedInTheDemoGoBack() {
        let before = (settings.allowEditing, settings.practiceMode, settings.developerMode)
        defer {
            settings.allowEditing = before.0
            settings.practiceMode = before.1
            settings.developerMode = before.2
        }
        settings.allowEditing = false
        settings.practiceMode = false
        settings.developerMode = false
        settings.isDemoSession = true
        settings.allowEditing = true
        settings.practiceMode = true
        settings.developerMode = true
        // Opening a second demo session (another window, a relaunch) keeps the first note.
        settings.isDemoSession = true
        settings.isDemoSession = false
        XCTAssertFalse(settings.allowEditing)
        XCTAssertFalse(settings.practiceMode)
        XCTAssertFalse(settings.developerMode)
        // Outside the demo they change as normal.
        settings.allowEditing = true
        settings.isDemoSession = false
        XCTAssertTrue(settings.allowEditing)
    }

    func testTheDemoSessionCantForgetCertificatesOrRebindTheKey() {
        _ = AppSession(settings: settings, demo: false)
        XCTAssertFalse(settings.isDemoSession)
        let demo = AppSession(settings: settings, demo: true)
        XCTAssertTrue(settings.isDemoSession)
        XCTAssertFalse(demo.profiles.mayChangeConnection)
        // Even with the store's own check passing, the demo store forgets nothing.
        IndigoTrust.trust(fingerprint: "ab", for: host)
        demo.indigo.mayTrustCertificate = { true }
        demo.indigo.forgetSavedCertificate()
        XCTAssertEqual(IndigoTrust.pinnedFingerprint(for: host), "ab")
        // Its admin never rebinds the real key.
        XCTAssertFalse(settings.mayRebindKey())
        // Back in the real house the settings can be changed again, by the store's own check.
        let back = AppSession(settings: settings, demo: false)
        XCTAssertFalse(settings.isDemoSession)
        back.indigo.mayTrustCertificate = { false }
        back.indigo.forgetSavedCertificate()
        XCTAssertEqual(IndigoTrust.pinnedFingerprint(for: host), "ab")
        back.indigo.mayTrustCertificate = { true }
        back.indigo.forgetSavedCertificate()
        XCTAssertNil(IndigoTrust.pinnedFingerprint(for: host))
    }

    /// Round 3, correctness M3; round 4, M2: with nobody able to be an admin now (no plugin answering with
    /// People, or no admin PIN), permissions don't lock the device out of its own connection settings.
    func testNoPossibleAdminDoesNotLockTheConnection() {
        let session = AppSession(settings: settings, demo: false)
        settings.setUseProfilePermissions(true)
        if !session.profiles.pluginHasPeople || !session.profiles.adminPinSet, session.profiles.lockedProfile == nil {
            XCTAssertTrue(session.profiles.mayChangeConnection)
        }
    }

    // MARK: Pieces of the rule

    /// Where no admin can exist, permissions count as off for the connection; a kiosk stays shut.
    func testConnectionAuthorityWithoutAPossibleAdmin() {
        XCTAssertTrue(ConnectionAuthority.mayChange(isAdmin: false, kiosk: false, permissionsOn: true, adminPossible: false))
        XCTAssertFalse(ConnectionAuthority.mayChange(isAdmin: false, kiosk: true, permissionsOn: true, adminPossible: false))
        XCTAssertFalse(ConnectionAuthority.mayChange(isAdmin: false, kiosk: false, permissionsOn: true, adminPossible: true))
    }

    func testBindingPlaces() {
        XCTAssertEqual(KeyBinding(localHost: "indigo-mac.local", reflector: "myhouse", plain: false).places,
                       "indigo-mac.local and myhouse.indigodomo.net")
        XCTAssertEqual(KeyBinding(localHost: "indigo-mac.local", reflector: nil, plain: true).places, "indigo-mac.local (unencrypted)")
        XCTAssertEqual(KeyBinding(localHost: nil, reflector: nil, plain: false).places, "no address")
        // A Reflector binding is over TLS only.
        let binding = KeyBinding(localHost: nil, reflector: "myhouse", plain: true)
        XCTAssertTrue(binding.allows(URL(string: "wss://myhouse.indigodomo.net")!))
        XCTAssertFalse(binding.allows(URL(string: "ws://myhouse.indigodomo.net")!))
        XCTAssertFalse(binding.allows(URL(string: "wss://myhouse.indigodomo.net.evil.com")!))
    }
}
