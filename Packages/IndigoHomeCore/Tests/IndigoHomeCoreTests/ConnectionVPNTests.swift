import XCTest
@testable import IndigoHomeCore

/// The VPN address (issue #109): a third, optional address of the person's own, tried after the home
/// address and before the Reflector, under the home address's rules (strict parsing, plain only when
/// typed so, the key bound to it, never "at home", nothing pinned from it).
@MainActor
final class ConnectionVPNTests: XCTestCase {
    private var settings: ServerSettings!
    private var saved: (String, String, String, RouteMode)!
    private var host = ""
    private var vpnHost: String { "vpn-" + host }

    override func setUp() async throws {
        settings = ServerSettings()
        saved = (settings.localHost, settings.reflectorName, settings.vpnAddress, settings.routeMode)
        host = "vpn-test-\(UUID().uuidString.prefix(8).lowercased()).local"
        settings.isDemoSession = false
        settings.mayRebindKey = { false }
        settings.resetConnection()
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: "secret", vpn: vpnHost)
    }

    override func tearDown() async throws {
        HostSecurity.forgetAll(host)
        HostSecurity.forgetAll(vpnHost)
        settings.isDemoSession = false
        settings.resetConnection()
        settings.setRouteMode(saved.3)
        settings.commitConnection(host: saved.0, reflector: saved.1, apiKey: nil, vpn: saved.2)
    }

    private func list() -> [String] { settings.endpoints().map { $0.base.absoluteString } }

    // MARK: Order

    func testOrderIsHomeThenVPNThenReflector() {
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://\(vpnHost):8176", "wss://myhouse.indigodomo.net"])
        XCTAssertEqual(settings.endpoints().map(\.route), [.local, .vpn, .reflector])
        settings.setRouteMode(.localOnly)
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://\(vpnHost):8176"])
        settings.setRouteMode(.reflectorOnly)
        XCTAssertEqual(list(), ["wss://myhouse.indigodomo.net"])
    }

    func testAnEmptyOrIdenticalVPNAddressIsSkipped() {
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: "")
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://myhouse.indigodomo.net"])
        // The owner's case: the VPN reaches the Indigo Mac at its home address.
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: host.uppercased() + ":8176")
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://myhouse.indigodomo.net"])
        XCTAssertNil(settings.vpn)
        // Same host on another port is another way in.
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: host + ":9000")
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://\(host):9000", "wss://myhouse.indigodomo.net"])
    }

    func testVPNOnlyWithoutAHomeAddress() {
        settings.commitConnection(host: "", reflector: "", apiKey: "secret", vpn: vpnHost)
        XCTAssertEqual(list(), ["wss://\(vpnHost):8176"])
    }

    func testPlainOnlyWhenTypedAndNeverAfterTLS() {
        settings.commitConnection(host: host, reflector: "", apiKey: "secret", vpn: "http://" + vpnHost)
        XCTAssertEqual(list(), ["wss://\(host):8176", "ws://\(vpnHost):8176"])
        XCTAssertTrue(settings.plainAllowed(forHost: vpnHost))
        HostSecurity.markSpeaksTLS(vpnHost)
        XCTAssertEqual(list(), ["wss://\(host):8176", "wss://\(vpnHost):8176"])
        XCTAssertFalse(settings.plainAllowed(forHost: vpnHost))
    }

    func testTheVPNAddressIsParsedStrictly() {
        let problem = settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil,
                                                vpn: "user@evil.example")
        XCTAssertNotNil(problem)
        XCTAssertTrue(settings.vpnRefused?.hasPrefix(ConnectionRule.addressRefusedLead) ?? false)
        XCTAssertEqual(settings.vpnAddress, vpnHost)
        XCTAssertNil(ConnectionRule.vpnAddress(home: host, vpn: "vpn.example/x"))
    }

    // MARK: The key

    func testTheKeyIsBoundToTheVPNHost() {
        let grant = try! XCTUnwrap(settings.keyGrant)
        XCTAssertEqual(grant.binding.vpnHost, vpnHost)
        XCTAssertNotNil(grant.authorization(for: URL(string: "wss://\(vpnHost):8176")!))
        XCTAssertNotNil(grant.authorization(for: URL(string: "https://\(vpnHost):8176/message/x")!))
        // Typed for TLS: never plain.
        XCTAssertNil(grant.authorization(for: URL(string: "ws://\(vpnHost):8176")!))
        XCTAssertNil(grant.authorization(for: URL(string: "wss://\(vpnHost).evil.com")!))
        XCTAssertNil(settings.keyNotForHere)
        XCTAssertEqual(grant.binding.places, "\(host), \(vpnHost) and myhouse.indigodomo.net")
    }

    func testPlainVPNGetsTheKeyOnlyWhenBoundPlain() {
        settings.commitConnection(host: host, reflector: "", apiKey: "secret", vpn: "ws://" + vpnHost)
        let binding = try! XCTUnwrap(settings.keyBinding)
        XCTAssertTrue(binding.vpnPlain)
        XCTAssertFalse(binding.plain)
        XCTAssertTrue(binding.allows(URL(string: "ws://\(vpnHost):8176")!))
        XCTAssertFalse(binding.allows(URL(string: "ws://\(host):8176")!))
    }

    func testANewVPNAddressDoesNotGetTheOldKey() {
        let other = "other-" + vpnHost
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: other)
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertEqual(settings.keyBinding?.vpnHost, vpnHost)
        XCTAssertFalse(settings.keyGrant!.binding.allows(URL(string: "wss://\(other):8176")!))
        XCTAssertTrue(settings.keyNotForHere?.contains("Type it again to use it with \(other)") ?? false)
        // An admin may move it there (never to a plain address).
        XCTAssertEqual(settings.rebindTarget?.vpnHost, other)
        settings.mayRebindKey = { true }
        XCTAssertTrue(settings.rebindKey())
        XCTAssertNil(settings.keyNotForHere)
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: "http://x-" + vpnHost)
        XCTAssertNil(settings.rebindTarget?.vpnHost)
        XCTAssertFalse(settings.rebindTarget?.vpnPlain ?? false)
    }

    func testARefusedVPNAddressHoldsBackTheKey() {
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: "new-key", vpn: "bad host")
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertEqual(settings.keyHeldBack, ServerSettings.keyHeldBackText)
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: "new-key", vpn: vpnHost)
        XCTAssertEqual(settings.apiKey, "new-key")
        XCTAssertNil(settings.keyHeldBack)
    }

    func testAnOldBindingDecodesWithoutAVPNHost() throws {
        let old = #"{"localHost":"indigo-mac.local","reflector":"myhouse","plain":false,"keyHash":"abc"}"#
        let binding = try JSONDecoder().decode(KeyBinding.self, from: Data(old.utf8))
        XCTAssertEqual(binding, KeyBinding(localHost: "indigo-mac.local", reflector: "myhouse", plain: false))
        XCTAssertNil(binding.vpnHost)
        XCTAssertFalse(binding.vpnPlain)
        XCTAssertEqual(binding.keyHash, "abc")
        let again = try JSONDecoder().decode(KeyBinding.self, from: JSONEncoder().encode(
            KeyBinding(localHost: nil, reflector: nil, plain: false, vpnHost: "VPN.example", vpnPlain: true)))
        XCTAssertEqual(again.vpnHost, "vpn.example")
        XCTAssertTrue(again.vpnPlain)
    }

    func testCommittingAVPNAddressReconnects() {
        var told = 0
        settings.connectionChanged = { told += 1 }
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: vpnHost)
        XCTAssertEqual(told, 0)
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: "")
        XCTAssertEqual(told, 1)
        // No VPN field (nil) leaves the saved one alone.
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: vpnHost)
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil)
        XCTAssertEqual(settings.vpnAddress, vpnHost)
        settings.connectionChanged = nil
    }

    // MARK: Reset and the demo

    func testResetErasesTheVPNAddress() {
        XCTAssertTrue(settings.resetConnection())
        XCTAssertEqual(settings.vpnAddress, "")
        XCTAssertNil(settings.vpnRefused)
    }

    func testTheDemoCantChangeTheVPNAddress() {
        settings.isDemoSession = true
        XCTAssertEqual(settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: "attacker.example"),
                       ServerSettings.demoRefusal)
        XCTAssertEqual(settings.vpnAddress, vpnHost)
    }

    // MARK: Certificates

    func testTheVPNRouteAcceptsOnlyTheHomePinAndNeverPins() {
        let trust = IndigoTrust()
        trust.stillAtHome = { _ in true }
        trust.setLocalHost(host, mayPinFirst: true)
        trust.setVPNHost(vpnHost, port: 8176, mayUseHomePin: true)
        // No home pin yet: the VPN route refuses, even "at home" with first pins allowed.
        XCTAssertEqual(trust.decide(host: vpnHost, port: 8176, fingerprint: "aa"), .refuseVPN)
        // The home pin is the one the VPN route takes.
        IndigoTrust.trust(fingerprint: "aa", for: host)
        XCTAssertEqual(trust.decide(host: vpnHost, port: 8176, fingerprint: "aa"), .accept)
        XCTAssertEqual(trust.decide(host: vpnHost, port: 8176, fingerprint: "bb"), .refuseVPN)
        XCTAssertEqual(trust.decide(host: vpnHost, port: 9999, fingerprint: "aa"), .refuse)
        // The home host's changed-certificate stop isn't got around through the VPN route.
        trust.setVPNHost(vpnHost, port: 8176, mayUseHomePin: false)
        XCTAssertEqual(trust.decide(host: vpnHost, port: 8176, fingerprint: "aa"), .refuseVPN)
        // Some other host is never trusted.
        XCTAssertEqual(trust.decide(host: "elsewhere.example", port: 8176, fingerprint: "aa"), .refuse)
        // Forgetting the home host forgets the VPN host too.
        trust.setLocalHost(nil)
        XCTAssertEqual(trust.decide(host: vpnHost, port: 8176, fingerprint: "aa"), .refuse)
    }

    func testTheHomeRuleIsUnchanged() {
        let away = IndigoTrust()
        away.stillAtHome = { _ in false }
        away.setLocalHost(host, mayPinFirst: true)
        XCTAssertEqual(away.decide(host: host, port: 8176, fingerprint: "aa"), .refuseFirstAway)
        let trust = IndigoTrust()
        trust.stillAtHome = { _ in true }
        trust.setLocalHost(host, mayPinFirst: true)
        XCTAssertEqual(trust.decide(host: host, port: 8176, fingerprint: "aa"), .acceptAndPin)
        IndigoTrust.trust(fingerprint: "aa", for: host)
        XCTAssertEqual(trust.decide(host: host, port: 8176, fingerprint: "aa"), .accept)
        XCTAssertEqual(trust.decide(host: host, port: 8176, fingerprint: "bb"),
                       .refuseChanged(IndigoTrust.Mismatch(host: host, saved: "aa", presented: "bb")))
    }

    /// `decide` never asks for a pin (the only way the challenge saves one) from the VPN host, whatever the
    /// pins, the home-pin permission, the port or the fingerprint.
    func testTheVPNBranchNeverPins() {
        for homePinned in [nil, "aa", "bb"] as [String?] {
            if let homePinned { IndigoTrust.trust(fingerprint: homePinned, for: host) } else { IndigoTrust.forgetCertificate(for: host) }
            for mayUse in [true, false] {
                for sameHost in [false, true] {
                    let trust = IndigoTrust()
                    trust.stillAtHome = { _ in true }
                    let target = sameHost ? host : vpnHost
                    trust.setLocalHost(host, port: sameHost ? 8176 : nil, mayPinFirst: true)
                    trust.setVPNHost(target, port: 9000, mayUseHomePin: mayUse)
                    for fingerprint in ["aa", "bb", "cc"] {
                        let decision = trust.decide(host: target, port: 9000, fingerprint: fingerprint)
                        XCTAssertNotEqual(decision, .acceptAndPin, "\(homePinned ?? "-") \(mayUse) \(sameHost) \(fingerprint)")
                        XCTAssertTrue([.accept, .refuseVPN].contains(decision))
                    }
                }
            }
        }
    }

    /// A VPN address on the home host but another port: the home rules (and first pins) stay on the home
    /// port, and the other port gets the VPN rule.
    func testSameHostAnotherPortIsTheVPNRule() {
        let trust = IndigoTrust()
        trust.stillAtHome = { _ in true }
        trust.setLocalHost(host, port: 8176, mayPinFirst: true)
        trust.setVPNHost(host, port: 9000, mayUseHomePin: true)
        XCTAssertEqual(trust.decide(host: host, port: 9000, fingerprint: "aa"), .refuseVPN)
        XCTAssertEqual(trust.decide(host: host, port: 8176, fingerprint: "aa"), .acceptAndPin)
    }

    // MARK: Review fixes (L1 to L3)

    /// L1: a plain VPN address on the secure home host never lets the key go to that host unencrypted.
    func testAPlainVPNOnTheSecureHomeHostDoesNotWidenTheBinding() {
        for vpn in ["http://\(host):8176", "http://\(host):9000", "ws://\(host)"] {
            settings.commitConnection(host: host, reflector: "", apiKey: "secret", vpn: vpn)
            let binding = try! XCTUnwrap(settings.keyBinding)
            XCTAssertNil(binding.vpnHost, vpn)
            XCTAssertFalse(binding.allows(URL(string: "ws://\(host):9000")!), vpn)
            XCTAssertFalse(binding.allows(URL(string: "http://\(host):8176")!), vpn)
            XCTAssertTrue(binding.allows(URL(string: "wss://\(host):9000")!), vpn)
        }
        // A binding saved with the VPN host equal to the home host still follows the home rule.
        let odd = KeyBinding(localHost: host, reflector: nil, plain: false, vpnHost: host, vpnPlain: true)
        XCTAssertFalse(odd.allows(URL(string: "ws://\(host):9000")!))
        XCTAssertEqual(odd.places, host)
    }

    /// L2: a Reflector host can't be the VPN address, and the key goes to a Reflector host over TLS only.
    func testAReflectorHostIsRefusedAsTheVPNAddress() {
        for vpn in ["http://myhouse.indigodomo.net", "myhouse.indigodomo.net:443", "INDIGODOMO.NET", "a.b.indigodomo.net"] {
            let problem = ConnectionRule.vpnProblem(vpn)
            XCTAssertTrue(problem?.hasPrefix(ConnectionRule.addressRefusedLead) ?? false, vpn)
            XCTAssertTrue(problem?.contains("Reflector field") ?? false, vpn)
            XCTAssertNil(ConnectionRule.vpnAddress(home: host, vpn: vpn), vpn)
        }
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: "new-key", vpn: "http://myhouse.indigodomo.net")
        XCTAssertEqual(settings.apiKey, "secret")
        XCTAssertNotNil(settings.keyHeldBack)
        XCTAssertEqual(settings.vpnAddress, vpnHost)
        // Even a binding decoded with a Reflector host as its VPN host never sends the key there unencrypted.
        let odd = KeyBinding(localHost: nil, reflector: "myhouse", plain: false,
                             vpnHost: "myhouse.indigodomo.net", vpnPlain: true)
        XCTAssertFalse(odd.allows(URL(string: "ws://myhouse.indigodomo.net")!))
        XCTAssertTrue(odd.allows(URL(string: "wss://myhouse.indigodomo.net")!))
        XCTAssertFalse(odd.allows(URL(string: "wss://other.indigodomo.net")!))
        // Its own help text, not the home address's.
        XCTAssertTrue(ConnectionRule.vpnProblem("vpn host")?.contains("Take out the spaces") ?? false)
        XCTAssertTrue(ConnectionRule.vpnProblem("[zz")?.contains("A VPN address is") ?? false)
    }

    /// L3: during the hard stop the Reflector and a secure VPN route may be tried; a plain VPN route and the
    /// home route not.
    func testWhatIsTriedDuringTheHardStop() {
        func endpoint(_ route: IndigoRoute, _ url: String) -> ServerSettings.Endpoint {
            ServerSettings.Endpoint(route: route, base: URL(string: url)!)
        }
        XCTAssertFalse(IndigoStore.triedDuringHardStop(endpoint(.local, "wss://\(host):8176")))
        XCTAssertFalse(IndigoStore.triedDuringHardStop(endpoint(.vpn, "ws://\(vpnHost):8176")))
        XCTAssertTrue(IndigoStore.triedDuringHardStop(endpoint(.vpn, "wss://\(vpnHost):8176")))
        XCTAssertTrue(IndigoStore.triedDuringHardStop(endpoint(.reflector, "wss://myhouse.indigodomo.net")))
    }

    /// A changed certificate noted for the home host turns off the VPN route's use of the home pin, and the
    /// home port is handed to the trust delegate only when the VPN address shares the home host.
    func testTheTrustPlan() {
        let store = IndigoStore(settings: settings)
        var plan = store.trustPlan()
        XCTAssertNil(plan.homePort)
        XCTAssertTrue(plan.vpnMayUseHomePin)
        XCTAssertFalse(plan.hardStop)
        store.noteMismatchForTests(IndigoTrust.Mismatch(host: host, saved: "aa", presented: "bb"))
        plan = store.trustPlan()
        XCTAssertFalse(plan.vpnMayUseHomePin)
        XCTAssertTrue(plan.hardStop)
        settings.commitConnection(host: host + ":8200", reflector: "myhouse", apiKey: nil, vpn: host + ":9000")
        XCTAssertEqual(store.trustPlan().homePort, 8200)
        // No home address: nothing to take a pin from.
        settings.commitConnection(host: "", reflector: "myhouse", apiKey: nil, vpn: vpnHost)
        XCTAssertFalse(store.trustPlan().vpnMayUseHomePin)
        XCTAssertNil(store.trustPlan().homePort)
    }

    /// The plugin's plain http base (`IndigoStore.webBase`) follows `plainAllowed`: the VPN host typed
    /// plain, never after TLS, never a host that isn't one of the addresses.
    func testPlainAllowedForTheVPNHost() {
        XCTAssertFalse(settings.plainAllowed(forHost: vpnHost))
        settings.commitConnection(host: host, reflector: "myhouse", apiKey: nil, vpn: "http://" + vpnHost)
        XCTAssertTrue(settings.plainAllowed(forHost: vpnHost))
        XCTAssertTrue(settings.plainAllowed(forHost: vpnHost.uppercased()))
        XCTAssertFalse(settings.plainAllowed(forHost: host))
        XCTAssertFalse(settings.plainAllowed(forHost: "elsewhere.local"))
        settings.setRouteMode(.reflectorOnly)
        XCTAssertFalse(settings.plainAllowed(forHost: vpnHost))
        settings.setRouteMode(.auto)
        HostSecurity.markSpeaksTLS(vpnHost)
        XCTAssertFalse(settings.plainAllowed(forHost: vpnHost))
    }

    func testRouteLabels() {
        XCTAssertEqual(RouteMode.auto.label, "Local first, then Reflector")
        XCTAssertEqual(RouteMode.auto.label(hasVPN: true), "Home, then VPN, then Reflector")
        XCTAssertEqual(RouteMode.localOnly.label(hasVPN: true), "Home and VPN only")
        XCTAssertEqual(RouteMode(rawValue: "localOnly"), .localOnly)
    }
}
