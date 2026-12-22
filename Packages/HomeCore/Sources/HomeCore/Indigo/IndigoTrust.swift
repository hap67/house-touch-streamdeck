import CryptoKit
import Foundation
import Security

/// Lets the app connect to Indigo's local server, which uses its own self-signed certificate.
///
/// Only the configured local host may use a certificate the system doesn't trust. The first
/// time it connects at home, that certificate's fingerprint is saved; after that, any other
/// certificate on that host is refused, and the refusal is kept (`takeMismatch`) so the app can say
/// "The Indigo Mac's security certificate changed" and offer to trust the new one. The Reflector always
/// uses normal certificate checks.
public final class IndigoTrust: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    public static let shared = IndigoTrust()

    /// A certificate that didn't match the one saved for the host.
    public struct Mismatch: Equatable, Sendable {
        public let host: String
        public let saved: String
        public let presented: String

        public init(host: String, saved: String, presented: String) {
            self.host = host
            self.saved = saved
            self.presented = presented
        }
    }

    private let lock = NSLock()
    private var localHost: String?
    private var mismatch: Mismatch?
    /// Whether a host with no saved certificate may have its first one saved now: only while this device
    /// looks to be on the home network (`LocalNetwork.isNear`; round-2 review, security L1). Away from
    /// home a first certificate is refused rather than trusted.
    private var mayPinFirst = false
    private var refusedFirst: String?
    /// Asked again at the moment a first certificate would be saved, not only when the connection started
    /// (round 3, security L2: the device may have left the home network in between). Replaceable in tests.
    var stillAtHome: @Sendable (String) -> Bool = { LocalNetwork.isNear($0) }

    /// The VPN address's host and port (issue #109), and whether its certificate may be the one pinned for
    /// the home host (false while the home host's certificate is in the "changed" hard stop).
    private var vpnHost: String?
    private var vpnPort: Int?
    private var homePort: Int?
    private var vpnMayUseHomePin = false
    private var refusedVPN: String?

    /// The host name or IP of the local Indigo server (without port), and whether its first certificate
    /// may be saved now (the device is at home). `port`, when given, limits the home rules (and first pins)
    /// to that port, so a VPN address on the same host but another port is checked by the VPN rule. Nil
    /// also forgets the VPN host.
    public func setLocalHost(_ host: String?, port: Int? = nil, mayPinFirst: Bool = false) {
        lock.withLock {
            localHost = host?.lowercased()
            homePort = host == nil ? nil : port
            self.mayPinFirst = mayPinFirst
            if host == nil {
                vpnHost = nil
                vpnPort = nil
                vpnMayUseHomePin = false
            }
        }
    }

    /// The VPN address's host and port (issue #109), or nil. A certificate the system doesn't trust is
    /// accepted there only when it is exactly the one pinned for the home host, and only while
    /// `mayUseHomePin` (the home host's certificate isn't in the "changed" hard stop). Nothing is ever
    /// pinned from it.
    public func setVPNHost(_ host: String?, port: Int?, mayUseHomePin: Bool) {
        lock.withLock {
            vpnHost = host?.lowercased()
            vpnPort = host == nil ? nil : port
            vpnMayUseHomePin = host != nil && mayUseHomePin
        }
    }

    /// True, once, when a certificate was refused for the VPN host `host` (neither publicly trusted for
    /// its name nor the Indigo Mac's certificate saved at home).
    public func takeRefusedVPN(for host: String) -> Bool {
        lock.withLock {
            defer { refusedVPN = nil }
            return refusedVPN == host.lowercased()
        }
    }

    /// What to do with a certificate the system doesn't trust.
    public enum Decision: Equatable, Sendable {
        /// Use it (it matches the saved pin, or, on the VPN route, the home host's pin).
        case accept
        /// Use it and save it as the home host's pin (first use, at home).
        case acceptAndPin
        /// The home host showed another certificate than the saved one.
        case refuseChanged(Mismatch)
        /// No pin yet and the device isn't at home.
        case refuseFirstAway
        /// The VPN host showed a certificate that isn't the home host's pinned one.
        case refuseVPN
        /// Not a host this app connects to with its own certificate.
        case refuse
    }

    /// The rule for a certificate the system doesn't trust, from `host`, `port` and the certificate's
    /// fingerprint. Pure apart from reading the saved pins, so it can be tested without a network.
    func decide(host rawHost: String, port: Int, fingerprint: String) -> Decision {
        let host = rawHost.lowercased()
        let (home, homePort, mayPin, check, vpn, vpnPort, vpnMayUseHomePin) = lock.withLock {
            (localHost, self.homePort, mayPinFirst, stillAtHome, vpnHost, self.vpnPort, self.vpnMayUseHomePin)
        }
        if let home, host == home, homePort == nil || homePort == port {
            if let saved = Self.pinnedFingerprint(for: host) {
                return saved == fingerprint
                    ? .accept : .refuseChanged(Mismatch(host: host, saved: saved, presented: fingerprint))
            }
            return mayPin && check(host) ? .acceptAndPin : .refuseFirstAway
        }
        if let vpn, host == vpn, vpnPort == nil || vpnPort == port {
            // Never pinned from here: only exactly the home host's saved certificate, and not while that
            // one is in the "changed" hard stop.
            guard vpnMayUseHomePin, let home, let saved = Self.pinnedFingerprint(for: home),
                  saved == fingerprint else { return .refuseVPN }
            return .accept
        }
        return .refuse
    }

    /// True, once, when a first certificate was refused for `host` because the device wasn't at home.
    public func takeRefusedFirst(for host: String) -> Bool {
        lock.withLock {
            defer { refusedFirst = nil }
            return refusedFirst == host.lowercased()
        }
    }

    /// The last certificate refused for `host` since it was last asked, and forgets it.
    public func takeMismatch(for host: String) -> Mismatch? {
        lock.withLock {
            defer { mismatch = nil }
            return mismatch?.host == host.lowercased() ? mismatch : nil
        }
    }

    /// Forgets the saved certificate for a host, e.g. after Indigo makes a new one.
    public static func forgetCertificate(for host: String) {
        UserDefaults.standard.removeObject(forKey: pinKey(host.lowercased()))
    }

    /// The fingerprint saved for a host (SHA-256 of the certificate, hex), or nil.
    public static func pinnedFingerprint(for host: String) -> String? {
        UserDefaults.standard.string(forKey: pinKey(host.lowercased()))
    }

    /// Trusts exactly this certificate for the host from now on (after "Trust the New Certificate").
    public static func trust(fingerprint: String, for host: String) {
        UserDefaults.standard.set(fingerprint, forKey: pinKey(host.lowercased()))
    }

    /// A fingerprint shortened for people to compare: the first and last eight hex digits, in pairs.
    public static func short(_ fingerprint: String) -> String {
        func pairs(_ text: Substring) -> String {
            stride(from: 0, to: text.count, by: 2).map { offset -> String in
                let start = text.index(text.startIndex, offsetBy: offset)
                return String(text[start..<text.index(start, offsetBy: min(2, text.count - offset))])
            }.joined(separator: ":").uppercased()
        }
        guard fingerprint.count > 16 else { return pairs(Substring(fingerprint)) }
        return pairs(fingerprint.prefix(8)) + " \u{2026} " + pairs(fingerprint.suffix(8))
    }

    /// A URL session for Indigo and the plugin: this delegate for the certificate, and no cache, so
    /// nothing Indigo or the plugin sends is written to the disk cache (review L4).
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: shared, delegateQueue: nil)
    }

    /// Redirects are never followed for Indigo or the plugin (round 5, security L1): URLSession strips the
    /// `Authorization` header on a redirect to another host, but re-sends a POST body (PINs, proofs, admin
    /// tokens) to wherever it is sent, perhaps plain http. Neither Indigo nor the plugin redirects, so the
    /// redirect's own answer is what the request gets.
    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        nil
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        // A properly signed certificate (such as the Reflector's) passes as normal.
        if SecTrustEvaluateWithError(trust, nil) {
            return (.performDefaultHandling, nil)
        }

        let host = challenge.protectionSpace.host.lowercased()
        let known = lock.withLock { host == localHost || host == vpnHost }
        guard known,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return (.cancelAuthenticationChallenge, nil)
        }

        let fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        switch decide(host: host, port: challenge.protectionSpace.port, fingerprint: fingerprint) {
        case .accept:
            break
        case .acceptAndPin:
            Self.trust(fingerprint: fingerprint, for: host)
        case .refuseChanged(let refused):
            lock.withLock { mismatch = refused }
            return (.cancelAuthenticationChallenge, nil)
        case .refuseFirstAway:
            lock.withLock { refusedFirst = host }
            return (.cancelAuthenticationChallenge, nil)
        case .refuseVPN:
            lock.withLock { refusedVPN = host }
            return (.cancelAuthenticationChallenge, nil)
        case .refuse:
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    private static func pinKey(_ host: String) -> String { "trustedCertificate.\(host)" }
}
