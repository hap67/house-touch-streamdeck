import XCTest
@testable import IndigoHomeCore

/// The connection rule (review H1; round 2, M4): which schemes are tried for the home address, by what was
/// typed, what the host has shown before and the route setting. Plain ws only when typed so; whether the
/// device is at home decides nothing about it.
final class ConnectionRuleTests: XCTestCase {
    private func schemes(typed: String? = nil, tls: Bool = false, mode: RouteMode = .auto) -> [String] {
        ConnectionRule.localSchemes(typed: typed, speaksTLS: tls, mode: mode)
    }

    func testNewHostTriesOnlySecure() {
        XCTAssertEqual(schemes(), ["wss"])
        XCTAssertEqual(schemes(mode: .localOnly), ["wss"])
    }

    func testHostThatSpokeTLSNeverGetsPlain() {
        XCTAssertEqual(schemes(tls: true), ["wss"])
        XCTAssertEqual(schemes(typed: "ws", tls: true), ["wss"])
        XCTAssertEqual(schemes(typed: "ws", tls: true, mode: .localOnly), ["wss"])
    }

    func testPlainOnlyWhenTyped() {
        XCTAssertEqual(schemes(typed: "ws"), ["ws"])
        XCTAssertEqual(schemes(typed: "ws", mode: .localOnly), ["ws"])
        // Never offered as a fallback for an address typed without a scheme.
        XCTAssertFalse(schemes().contains("ws"))
    }

    func testTypedSecureAndReflectorOnly() {
        XCTAssertEqual(schemes(typed: "wss"), ["wss"])
        XCTAssertEqual(schemes(mode: .reflectorOnly), [])
        XCTAssertEqual(schemes(typed: "ws", mode: .reflectorOnly), [])
    }

    func testParse() {
        XCTAssertEqual(ConnectionRule.parse("Indigo-Mac.local"),
                       .init(typedScheme: nil, host: "indigo-mac.local", port: 8176))
        XCTAssertEqual(ConnectionRule.parse("Indigo-Mac.local")?.host, "indigo-mac.local")
        XCTAssertEqual(ConnectionRule.parse(" http://192.168.1.5:8000/ "), .init(typedScheme: "ws", host: "192.168.1.5", port: 8000))
        XCTAssertEqual(ConnectionRule.parse("HTTPS://192.168.1.5")?.typedScheme, "wss")
        XCTAssertEqual(ConnectionRule.parse("192.168.1.5:8176")?.host, "192.168.1.5")
        XCTAssertEqual(ConnectionRule.parse("[FE80::1]:9000"), .init(typedScheme: nil, host: "fe80::1", port: 9000))
        XCTAssertEqual(ConnectionRule.parse("[::1]")?.hostAndPort, "[::1]:8176")
        XCTAssertNil(ConnectionRule.parse("  "))
        XCTAssertNil(ConnectionRule.parse("wss://"))
        XCTAssertNil(ConnectionRule.addressProblem("  "))
    }

    /// Round 4, security H1: anything that could make the URL's real host differ from the host the app's
    /// rules look at is refused: user info, paths, queries, fragments, backslashes, spaces, control
    /// characters, percent escapes, a port that isn't digits.
    func testParseRefusesAnythingButAHostAndPort() {
        for bad in ["indigo-mac.local:8176@evil.example.com", "host:1@evil/", "user@indigo-mac.local", "indigo-mac.local/x",
                    "evil.com/x", "indigo-mac.local?x=1", "indigo-mac.local#x", "indigo-mac.local\\evil.com", "bal dur.local",
                    "indigo-mac.local\u{0}evil", "indigo-mac\tlocal", "%65vil.com", "indigo-mac.local:80a", "indigo-mac.local:",
                    "indigo-mac.local:99999", "indigo-mac.local:0", "indigo-mac.local:+80", "host:1:2", "[fe80::1", "[evil.com]",
                    "[fe80::1]x", "ws://", "http://evil.com:8176@indigo-mac.local", "b\u{e4}ldur.local", ".local", "-x",
                    "a..b", "https://indigo-mac.local:8176/@evil.example.com"] {
            XCTAssertNil(ConnectionRule.parse(bad), bad)
            XCTAssertNotNil(ConnectionRule.addressProblem(bad), bad)
        }
    }

    /// Every URL built from a parsed address reaches exactly the parsed host.
    func testBuiltURLsReachTheParsedHost() {
        for good in ["indigo-mac.local", "Indigo-Mac.Local:8176", "http://192.168.1.5:8000/", "[fe80::1]:8176", "indigo_mac",
                     "wss://indigo-mac.local//"] {
            guard let address = ConnectionRule.parse(good) else { return XCTFail(good) }
            for scheme in ["wss", "ws", "https", "http"] {
                let url = address.url(scheme: scheme)
                XCTAssertEqual(url.flatMap(ConnectionRule.hostOf), address.host, good)
                XCTAssertEqual(url?.port, address.port, good)
            }
        }
    }

    /// Security L2: only letters, digits and hyphens in dotted labels.
    func testReflectorNames() {
        for good in ["myhouse", "My-House", "myhouse.indigodomo.net", "https://myhouse.indigodomo.net/", "a.b", ""] {
            XCTAssertNil(ConnectionRule.reflectorProblem(good), good)
        }
        for bad in ["evil.com/x", "a?b", "a#b", "me@evil", "myhouse:443", "my house", "a..b", "a/b/"] {
            XCTAssertNotNil(ConnectionRule.reflectorProblem(bad), bad)
        }
        XCTAssertEqual(ConnectionRule.reflectorLabel(" WSS://MyHouse.indigodomo.net/ "), "myhouse")
    }

    func testLocalAddresses() {
        for host in ["192.168.1.211", "192.168.1.10", "172.20.0.4", "169.254.3.3", "indigo-mac.local", "indigo-mac", "[fd00::1]", "fe80::1"] {
            XCTAssertTrue(LocalNetwork.isLocalAddress(host), host)
        }
        for host in ["8.8.8.8", "172.32.0.1", "example.com", "2001:db8::1"] {
            XCTAssertFalse(LocalNetwork.isLocalAddress(host), host)
        }
    }

    func testImageAddresses() {
        XCTAssertNil(FloorplanImageLoader.addressProblem("https://example.com/plan.png"))
        XCTAssertNil(FloorplanImageLoader.addressProblem("http://192.168.1.10/plans/workshop.png"))
        XCTAssertNil(FloorplanImageLoader.addressProblem("http://indigo-mac.local/plan.png"))
        XCTAssertNotNil(FloorplanImageLoader.addressProblem("http://example.com/plan.png"))
        XCTAssertNotNil(FloorplanImageLoader.addressProblem("ftp://192.168.1.10/plan.png"))
    }

    /// Who may change the connection, trust a new certificate, or switch profile permissions (M2, M3).
    func testConnectionAuthority() {
        XCTAssertTrue(ConnectionAuthority.mayChange(isAdmin: false, kiosk: false, permissionsOn: false))
        XCTAssertFalse(ConnectionAuthority.mayChange(isAdmin: false, kiosk: true, permissionsOn: false))
        XCTAssertFalse(ConnectionAuthority.mayChange(isAdmin: false, kiosk: false, permissionsOn: true))
        XCTAssertTrue(ConnectionAuthority.mayChange(isAdmin: true, kiosk: true, permissionsOn: true))
    }

    func testShortFingerprint() {
        let print = String(repeating: "ab", count: 32)
        XCTAssertEqual(IndigoTrust.short(print), "AB:AB:AB:AB \u{2026} AB:AB:AB:AB")
    }
}

