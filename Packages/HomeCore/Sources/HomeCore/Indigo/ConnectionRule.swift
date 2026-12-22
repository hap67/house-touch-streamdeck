import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Which ways in the app tries for the Indigo Mac at home, and in what order (review H1, 18 November 2026;
/// round 2, M4).
///
/// The owner's order stays: the local secure address (`wss`, Indigo's own certificate pinned on first use,
/// and only at home), then the Reflector. Plain `ws` (and with it plain `http` for the plugin) carries the
/// API key, PINs and admin tokens unencrypted, so it is tried only when the person deliberately typed the
/// home address with `ws://` or `http://`, and never for a host that has spoken TLS here (or has a pinned
/// certificate). Nothing else turns it on: there is no "Connect anyway?" question, and whether the device
/// looks to be at home decides nothing about plain connections (owner's decision, round-2 review). A
/// changed certificate is a hard stop for the local route.
public enum ConnectionRule {
    /// The home address as typed, strictly parsed (round 4, security H1): the scheme a typed prefix asks
    /// for (`wss` or `ws`), the host (lowercased, IPv6 without its brackets) and the port (8176 when none
    /// was given).
    public struct LocalAddress: Equatable {
        public let typedScheme: String?
        /// The host alone, lowercased, without the port or brackets: what certificates, the TLS flag and
        /// the API key's binding are kept under.
        public let host: String
        public let port: Int

        public init(typedScheme: String?, host: String, port: Int = 8176) {
            self.typedScheme = typedScheme
            self.host = host.lowercased()
            self.port = port
        }

        /// `host:port`, with brackets around an IPv6 host.
        public var hostAndPort: String { (host.contains(":") ? "[\(host)]" : host) + ":\(port)" }

        /// The address with this scheme, built with `URLComponents` from the host and the port alone, and
        /// given only when the URL's own host is exactly this host (round 4, security H1: text after an `@`
        /// used to become the real host while the app's rules looked at the part before it).
        public func url(scheme: String) -> URL? {
            var parts = URLComponents()
            parts.scheme = scheme
            parts.host = host.contains(":") ? "[\(host)]" : host
            parts.port = port
            guard let url = parts.url, ConnectionRule.hostOf(url) == host else { return nil }
            return url
        }
    }

    /// A URL's real host, lowercased and without IPv6 brackets: what a request to it actually reaches.
    public static func hostOf(_ url: URL) -> String? {
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        return host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    /// The home address, or nil when it is empty or isn't a plain host and port (`addressProblem` says
    /// why). Only a scheme prefix and trailing slashes are taken off; `@ / ? # \ %`, spaces and control
    /// characters anywhere in what is left are refused, and the port must be digits (round 4, security H1).
    public static func parse(_ raw: String) -> LocalAddress? {
        if case .success(let address)? = check(raw) { return address }
        return nil
    }

    /// Why a typed home address can't be used, or nil when it can (or is empty).
    public static func addressProblem(_ raw: String) -> String? {
        if case .failure(let problem)? = check(raw) { return problem.text }
        return nil
    }

    struct AddressProblem: Error { let text: String }

    static let addressHelp = "A home address is the Indigo Mac\u{2019}s name or network address, with a colon and the port if it isn\u{2019}t 8176 (such as indigo-mac.local:8176): no @, /, ?, #, \\ or spaces."

    /// Every refusal starts with this, then names what is wrong where it can (round 5, interface L4: the
    /// refusal read like general help).
    public static let addressRefusedLead = "This address can\u{2019}t be used."

    private static func refusal(_ why: String) -> Result<LocalAddress, AddressProblem> {
        .failure(AddressProblem(text: addressRefusedLead + " " + why))
    }

    /// nil for an empty field.
    private static func check(_ raw: String, help: String = addressHelp) -> Result<LocalAddress, AddressProblem>? {
        let bad = refusal(help)
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var typed: String?
        var typedPrefix = ""
        for (prefix, scheme) in [("wss://", "wss"), ("https://", "wss"), ("ws://", "ws"), ("http://", "ws")]
        where typed == nil && text.lowercased().hasPrefix(prefix) {
            typedPrefix = String(text.prefix(prefix.count))
            text.removeFirst(prefix.count)
            typed = scheme
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else {
            return typed == nil ? nil : refusal("Type the Indigo Mac\u{2019}s name or address after \u{201C}\(typedPrefix)\u{201D}.")
        }
        // The usual mistakes, named.
        if let at = text.lastIndex(of: "@") {
            return refusal("Remove \u{201C}\(text[...at])\u{201D}: type only the Indigo Mac\u{2019}s name or address, such as indigo-mac.local:8176.")
        }
        if let cut = text.firstIndex(where: { "/?#".contains($0) }) {
            let what = text[..<cut].contains(":") ? "the port" : "the name"
            return refusal("Remove everything after \(what): \u{201C}\(text[cut...])\u{201D}.")
        }
        if text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return refusal("Take out the spaces.")
        }
        if let odd = text.first(where: { $0 == "\\" || $0 == "%" }) {
            return refusal("Take out \u{201C}\(odd)\u{201D}.")
        }
        if !text.unicodeScalars.allSatisfy(\.isASCII) {
            return refusal("Use only plain letters (a to z), digits, hyphens and dots.")
        }
        let refused = CharacterSet(charactersIn: "@/?#\\%").union(.whitespacesAndNewlines).union(.controlCharacters)
        guard text.unicodeScalars.allSatisfy({ $0.isASCII && !refused.contains($0) }) else { return bad }
        let host: String
        var portText: String?
        if text.hasPrefix("[") {
            // IPv6: [address] or [address]:port.
            guard let close = text.firstIndex(of: "]") else { return bad }
            host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return bad }
                portText = String(rest.dropFirst())
            }
            let allowed = Set("0123456789abcdefABCDEF:.")
            guard host.contains(":"), host.allSatisfy(allowed.contains) else { return bad }
        } else {
            let pieces = text.split(separator: ":", omittingEmptySubsequences: false)
            guard pieces.count <= 2 else { return bad }
            host = String(pieces[0])
            if pieces.count == 2 { portText = String(pieces[1]) }
            let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
            guard host.allSatisfy(allowed.contains), host.contains(where: { $0.isLetter || $0.isNumber }),
                  !host.hasPrefix("."), !host.hasPrefix("-"), !host.contains("..") else { return bad }
        }
        var port = 8176
        if let portText {
            guard (1...5).contains(portText.count), portText.allSatisfy({ ("0"..."9").contains($0) }),
                  let number = Int(portText), (1...65535).contains(number) else {
                return refusal("The port after the colon must be a number from 1 to 65535.")
            }
            port = number
        }
        let address = LocalAddress(typedScheme: typed, host: host, port: port)
        // The URL built from it must reach exactly this host.
        guard address.url(scheme: "wss") != nil else { return bad }
        return .success(address)
    }

    /// The schemes to try for the local route, in order.
    /// - Parameters:
    ///   - typed: the scheme a typed prefix asked for, or nil.
    ///   - speaksTLS: this host has connected over TLS here before, or has a pinned certificate.
    ///   - mode: the route setting.
    public static func localSchemes(typed: String?, speaksTLS: Bool, mode: RouteMode) -> [String] {
        guard mode != .reflectorOnly else { return [] }
        // A host that has spoken TLS never gets plain ws again, whatever was typed.
        if speaksTLS { return ["wss"] }
        // Plain only when it was typed on purpose.
        return typed == "ws" ? ["ws"] : ["wss"]
    }

    /// The VPN address (issue #109) as it is used: strictly parsed like the home address, and nil when it
    /// is empty, can't be used, or reaches the same host and port as the home address (the owner's own
    /// case: a VPN that reaches the Indigo Mac at its home address), so nothing is tried twice.
    public static func vpnAddress(home: String, vpn: String) -> LocalAddress? {
        guard case .success(let address)? = checkVPN(vpn) else { return nil }
        if let homeAddress = parse(home), homeAddress.hostAndPort == address.hostAndPort { return nil }
        return address
    }

    /// Why a typed VPN address can't be used, or nil when it can (or is empty): the home address's rules,
    /// its own help text, and never a Reflector host (`indigodomo.net` or under it), which belongs in the
    /// Reflector field and is only ever used over TLS (issue #109 review, L2).
    public static func vpnProblem(_ raw: String) -> String? {
        if case .failure(let problem)? = checkVPN(raw) { return problem.text }
        return nil
    }

    static let vpnHelp = "A VPN address is a name or network address that reaches your Indigo Mac away from home, with a colon and the port if it isn\u{2019}t 8176 (such as indigo.example.com:8176): no @, /, ?, #, \\ or spaces."

    private static func checkVPN(_ raw: String) -> Result<LocalAddress, AddressProblem>? {
        guard let result = check(raw, help: vpnHelp) else { return nil }
        if case .success(let address) = result, isReflectorHost(address.host) {
            return refusal("That is a Reflector address: put the Reflector name in the Reflector field, not here.")
        }
        return result
    }

    /// `indigodomo.net` or any name under it.
    public static func isReflectorHost(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host == "indigodomo.net" || host.hasSuffix(".indigodomo.net")
    }

    /// The Reflector name as it is used: lowercased, without a typed `wss://` or `https://`, a trailing
    /// slash or `.indigodomo.net`. Empty when none is typed.
    public static func reflectorLabel(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["wss://", "https://"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        while name.hasSuffix("/") { name.removeLast() }
        if name.hasSuffix(".indigodomo.net") { name.removeLast(".indigodomo.net".count) }
        return name
    }

    /// Why a typed Reflector name can't be used, or nil when it can (or is empty): only letters, digits and
    /// hyphens, in labels separated by dots, so nothing typed can point the address somewhere else
    /// (`evil.com/x`, `someone@host`, a port; round-2 review, security L2).
    public static func reflectorProblem(_ raw: String) -> String? {
        let name = reflectorLabel(raw)
        guard !name.isEmpty else { return nil }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        if labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.allSatisfy(allowed.contains) }) { return nil }
        return "A Reflector name has only letters, digits, hyphens and dots: the part before \u{201C}.indigodomo.net\u{201D}, with no /, ?, #, @ or :."
    }
}

/// Where the saved API key may be sent (round 4, replacing the round-3 rule that cleared the key when the
/// address changed). When a key is saved (typed in Settings › Connection, the connection sheet or the
/// welcome) it is bound to exactly the places it was given for: the strictly parsed home host (lowercased,
/// no port), the Reflector name, and whether the home address was typed plain (`ws://` / `http://`).
/// Every request that would carry the key checks the real host of the URL it is about to use against the
/// binding (`allows`), so nothing typed afterward (another address, a Reflector added, a plain scheme, a
/// stale field in a second window) can make the key go anywhere else: it simply isn't sent, and the app
/// says the key has to be typed again for the new place. Kept in UserDefaults beside the key, which stays
/// in the Keychain.
public struct KeyBinding: Codable, Equatable, Sendable {
    /// The home host the key was given for, or nil.
    public var localHost: String?
    /// The Reflector name (the part before `.indigodomo.net`) the key was given for, or nil.
    public var reflector: String?
    /// The VPN address's host (issue #109: the person's own second address, tried after the home address
    /// and before the Reflector) the key was given for, or nil. Bindings saved before it existed have none.
    public var vpnHost: String?
    /// The VPN address was typed with `ws://` or `http://` when the key was given: the key may then go to
    /// that host unencrypted too, exactly as `plain` does for the home host.
    public var vpnPlain: Bool
    /// The home address was typed with `ws://` or `http://` when the key was given: the key may then go
    /// to that host unencrypted too. Otherwise only over TLS.
    public var plain: Bool
    /// A short digest of the key this binding was made for (round 5, correctness L2): a binding saved in
    /// UserDefaults while the keychain refused the new key would otherwise pair the old key, read back from
    /// the keychain at the next launch, with the new places. A binding whose digest doesn't match the key
    /// at launch is dropped. Nil in bindings saved before round 5 (given one at the next launch). Not part
    /// of equality: two bindings are the same when they allow the same places.
    public var keyHash: String?

    public init(localHost: String?, reflector: String?, plain: Bool, keyHash: String? = nil,
                vpnHost: String? = nil, vpnPlain: Bool = false) {
        self.localHost = localHost?.lowercased()
        self.reflector = reflector?.lowercased()
        self.plain = plain
        self.keyHash = keyHash
        self.vpnHost = vpnHost?.lowercased()
        self.vpnPlain = vpnHost == nil ? false : vpnPlain
    }

    private enum CodingKeys: String, CodingKey { case localHost, reflector, plain, keyHash, vpnHost, vpnPlain }

    /// Bindings saved before the VPN address existed have neither VPN field: they decode with no VPN host.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(localHost: try c.decodeIfPresent(String.self, forKey: .localHost),
                  reflector: try c.decodeIfPresent(String.self, forKey: .reflector),
                  plain: try c.decodeIfPresent(Bool.self, forKey: .plain) ?? false,
                  keyHash: try c.decodeIfPresent(String.self, forKey: .keyHash),
                  vpnHost: try c.decodeIfPresent(String.self, forKey: .vpnHost),
                  vpnPlain: try c.decodeIfPresent(Bool.self, forKey: .vpnPlain) ?? false)
    }

    public static func == (a: KeyBinding, b: KeyBinding) -> Bool {
        a.localHost == b.localHost && a.reflector == b.reflector && a.plain == b.plain
            && a.vpnHost == b.vpnHost && a.vpnPlain == b.vpnPlain
    }

    /// The first 12 hex digits of the key's SHA-256: enough to tell two keys apart, too little to find
    /// the key from.
    public static func hash(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256.hash(data: Data(trimmed.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The binding for a home address, Reflector name and VPN address as typed: only what parses strictly
    /// counts. The VPN part comes from `ConnectionRule.vpnAddress` (never a Reflector host, never the home
    /// address again), and a VPN address on the home host adds nothing: that host is bound through the home
    /// address, with the home address's plain-or-not (issue #109 review, L1: a plain VPN address on the
    /// secure home host made the key go to that host unencrypted).
    public static func of(host raw: String, reflector name: String, vpn vpnRaw: String = "") -> KeyBinding {
        let address = ConnectionRule.parse(raw)
        var vpn = ConnectionRule.vpnAddress(home: raw, vpn: vpnRaw)
        if vpn?.host == address?.host { vpn = nil }
        let label = ConnectionRule.reflectorProblem(name) == nil ? ConnectionRule.reflectorLabel(name) : ""
        return KeyBinding(localHost: address?.host, reflector: label.isEmpty ? nil : label,
                          plain: address?.typedScheme == "ws",
                          vpnHost: vpn?.host, vpnPlain: vpn?.typedScheme == "ws")
    }

    public static func reflectorHost(_ label: String) -> String { label + ".indigodomo.net" }

    /// Whether the key may be sent to this URL. Checked in this order, each deciding alone for its host:
    /// a Reflector host (`indigodomo.net` or under it) only when it is the bound Reflector (or the home
    /// host typed as one), and over TLS only; the bound home host over TLS, or plain only when the home address was typed plain; the bound
    /// VPN host the same way with its own plain flag. A VPN host equal to the home host or under
    /// `indigodomo.net` (a binding saved or decoded so) never widens either rule (issue #109 review, L1, L2).
    public func allows(_ url: URL) -> Bool {
        guard let host = ConnectionRule.hostOf(url), let scheme = url.scheme?.lowercased() else { return false }
        let secure = scheme == "wss" || scheme == "https"
        let plainScheme = scheme == "ws" || scheme == "http"
        if ConnectionRule.isReflectorHost(host) {
            // A home address typed as the Reflector's host keeps working, but only over TLS here too.
            return secure && (host == reflector.map(Self.reflectorHost) || host == localHost)
        }
        if let localHost, host == localHost { return secure || (plainScheme && plain) }
        if let vpnHost, host == vpnHost { return secure || (plainScheme && vpnPlain) }
        return false
    }

    /// The places the key belongs to, in words: "indigo-mac.local and myhouse.indigodomo.net", or with a
    /// VPN address "indigo-mac.local, vpn.example.com and myhouse.indigodomo.net".
    public var places: String {
        var names = [localHost.map { plain ? "\($0) (unencrypted)" : $0 }]
        if let vpnHost, vpnHost != localHost, !ConnectionRule.isReflectorHost(vpnHost) {
            names.append(vpnPlain ? "\(vpnHost) (unencrypted)" : vpnHost)
        }
        names.append(reflector.map(Self.reflectorHost))
        let list = names.compactMap { $0 }
        guard let last = list.last else { return "no address" }
        return list.count == 1 ? last : list.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// The API key with its binding, handed to whatever builds a request: the key comes out only for a URL the
/// binding allows (`authorization(for:)`).
public struct APIKeyGrant: Sendable {
    public let binding: KeyBinding
    private let key: String

    public init(key: String, binding: KeyBinding) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.binding = binding
    }

    /// The `Authorization` header's value for a request to this URL, or nil when the key doesn't belong
    /// there (or there is no key).
    public func authorization(for url: URL) -> String? {
        guard !key.isEmpty, binding.allows(url) else { return nil }
        return "Bearer \(key)"
    }

    /// Sets the `Authorization` header when the key belongs to the request's URL; returns whether it did.
    @discardableResult
    public func authorize(_ request: inout URLRequest) -> Bool {
        guard let url = request.url, let value = authorization(for: url) else { return false }
        request.setValue(value, forHTTPHeaderField: "Authorization")
        return true
    }

    /// What a route the key wasn't sent to says.
    public func refusal(for url: URL) -> String {
        "The API key belongs to \(binding.places). Type it again to use it with \(ConnectionRule.hostOf(url) ?? "this address")."
    }
}

/// What this device remembers about a home host's security, per host (lowercased, without the port):
/// whether it has spoken TLS. The pinned certificate itself is `IndigoTrust`'s. Kept in UserDefaults on
/// this device.
public enum HostSecurity {
    private static func tlsKey(_ host: String) -> String { "speaksTLS." + host.lowercased() }

    /// True once the host has connected over TLS here, or has a pinned certificate (installs from before
    /// this flag existed have only the pin).
    public static func speaksTLS(_ host: String) -> Bool {
        UserDefaults.standard.bool(forKey: tlsKey(host)) || IndigoTrust.pinnedFingerprint(for: host) != nil
    }

    public static func markSpeaksTLS(_ host: String) {
        UserDefaults.standard.set(true, forKey: tlsKey(host))
    }

    /// Everything known about a host: its pin and the TLS flag (the home address changed), and the
    /// "Connect anyway" answer that builds before round 2 kept.
    public static func forgetAll(_ host: String) {
        let host = host.lowercased()
        guard !host.isEmpty else { return }
        IndigoTrust.forgetCertificate(for: host)
        UserDefaults.standard.removeObject(forKey: tlsKey(host))
        UserDefaults.standard.removeObject(forKey: "allowPlain." + host)
    }

    /// Every host's pin and TLS record ("Reset This Device's Connection", round 4, security M2).
    public static func forgetEveryHost() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("trustedCertificate.") || key.hasPrefix("speaksTLS.") || key.hasPrefix("allowPlain.") {
            defaults.removeObject(forKey: key)
        }
    }
}


/// Whether an address is on a home network: a private or link-local IP, `.local`, or a name without dots.
public enum LocalNetwork {
    public static func isLocalAddress(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".local") { return true }
        if let octets = ipv4(host) {
            switch (octets[0], octets[1]) {
            case (10, _), (127, _), (192, 168), (169, 254): return true
            case (172, let b) where (16...31).contains(b): return true
            default: return false
            }
        }
        if host.contains(":") {
            // IPv6: loopback, unique local (fc00::/7) and link-local (fe80::/10).
            return host == "::1" || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe8")
                || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb")
        }
        return !host.contains(".")
    }

    /// The four numbers of a dotted IPv4 address, or nil.
    public static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 4, numbers.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return numbers
    }

    /// Whether this device looks to be on the same network as the home host: for an IP address, one of
    /// this device's Wi-Fi or Ethernet addresses is in the same subnet; for a name, this device has a
    /// private Wi-Fi or Ethernet address. Mobile data alone never counts. A guess, not a proof: it only
    /// decides whether a first certificate may be saved (`IndigoTrust`), never anything about plain ws.
    public static func isNear(_ host: String) -> Bool {
        let interfaces = lanInterfaces()
        guard !interfaces.isEmpty else { return false }
        if let target = ipv4(host) {
            return interfaces.contains { address, mask in
                (0..<4).allSatisfy { (address[$0] & mask[$0]) == (target[$0] & mask[$0]) }
            }
        }
        return interfaces.contains { address, _ in isLocalAddress(address.map(String.init).joined(separator: ".")) }
    }

    /// This device's IPv4 addresses and netmasks on Wi-Fi or Ethernet (`en…`, `bridge…`), up and running.
    private static func lanInterfaces() -> [([Int], [Int])] {
        var result: [([Int], [Int])] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let start = first else { return [] }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = start
        while let item = pointer {
            defer { pointer = item.pointee.ifa_next }
            let flags = Int32(item.pointee.ifa_flags)
            let name = String(cString: item.pointee.ifa_name)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  name.hasPrefix("en") || name.hasPrefix("bridge"),
                  let addr = item.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = item.pointee.ifa_netmask else { continue }
            func octets(_ sockaddrPointer: UnsafeMutablePointer<sockaddr>) -> [Int] {
                sockaddrPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { inet in
                    withUnsafeBytes(of: inet.pointee.sin_addr.s_addr) { $0.map(Int.init) }
                }
            }
            result.append((octets(addr), octets(mask)))
        }
        return result
    }
}
