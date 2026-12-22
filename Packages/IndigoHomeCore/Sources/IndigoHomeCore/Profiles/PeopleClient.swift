import Foundation
import LocalAuthentication
import Security

/// Why a People request was refused, from the plugin's status (`Docs/Developer/People-API.md`).
public enum PeopleError: LocalizedError {
    /// 401: an admin session is needed, or it ran out.
    case adminSessionNeeded(String)
    /// 401 with `pinNeeded`: the Profile's PIN has to be typed again (its proof ran out) before its Device
    /// Config can be saved.
    case pinNeeded(String)
    /// 403: not allowed (a PIN missing on the Indigo Mac, no admin PIN yet, or for `config_save` items not
    /// approved for the Profile).
    case refused(String)
    /// 403 with `triesLeft`: the PIN typed (or kept for Face ID) is wrong.
    case wrongPIN(String)
    /// 429: too many wrong PINs in a row; wait (a minute at first, longer each time after).
    case paused(String)
    /// 403 with `locked`: 20 wrong PINs in a day locked this PIN until it is cleared in Indigo.
    case locked(String)
    case other(String)

    public var errorDescription: String? {
        switch self {
        case .adminSessionNeeded(let message), .pinNeeded(let message), .refused(let message), .wrongPIN(let message),
             .paused(let message), .locked(let message), .other(let message):
            return message
        }
    }
}

/// The People web actions. Errors the plugin explains come back as `PeopleError`; others (no plugin,
/// Indigo refusing the key) as the plugin client's usual errors.
extension CompanionPlugin {
    public enum PeopleSave {
        case saved(version: Int)
        case conflict(PeopleCopy)
    }

    public enum ConfigSave {
        case saved(version: Int)
        case conflict(DeviceConfig)
    }

    public func people() async throws -> PeopleCopy {
        let (data, status) = try await request("people")
        try peopleCheck(data, status)
        return try JSONDecoder().decode(PeopleCopy.self, from: data)
    }

    /// Registers this install on first contact and updates when it was last seen; returns its Device.
    public func deviceHello(device: UUID, name: String, model: String) async throws -> InstalledDevice {
        let (data, status) = try await request("device_hello", body: [
            "device": device.uuidString, "name": name, "model": model,
        ])
        try peopleCheck(data, status)
        return try JSONDecoder().decode(InstalledDevice.self, from: data)
    }

    /// Sets the admin PIN: without a token only while none is set (first setup).
    public func adminSetPIN(_ pin: String, token: String?) async throws {
        var body: [String: Any] = ["pin": pin]
        if let token { body["token"] = token }
        let (data, status) = try await request("admin_set_pin", body: body)
        try peopleCheck(data, status)
    }

    /// An admin session: its token, when it ends, and the Profile it acts as (proven with `proof`, or a
    /// Profile without a PIN; nil when not proven, or from a plugin without Owners).
    public struct AdminSession {
        public let token: String
        /// When it ends without use (moved on by each admin request and by `adminRenew`).
        public let expires: Date
        /// When it ends whatever happens (2 hours after the unlock); nil from an older plugin.
        public let ends: Date?
        /// The plugin's idle limit in seconds; nil from an older plugin.
        public let idleSeconds: TimeInterval?
        public let profile: UUID?

        public init(token: String, expires: Date, ends: Date? = nil, idleSeconds: TimeInterval? = nil, profile: UUID?) {
            self.token = token
            self.expires = expires
            self.ends = ends
            self.idleSeconds = idleSeconds
            self.profile = profile
        }
    }

    /// `profile`: the Profile in use here, with its proof when it has a PIN, so the session can be the
    /// Owner's.
    public func adminUnlock(pin: String, device: UUID, profile: UUID?, proof: String?) async throws -> AdminSession {
        var body: [String: Any] = ["pin": pin, "device": device.uuidString]
        if let profile { body["profile"] = profile.uuidString }
        if let proof { body["proof"] = proof }
        let (data, status) = try await request("admin_unlock", body: body)
        try peopleCheck(data, status)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["token"] as? String else {
            throw PeopleError.other("The plugin\u{2019}s answer had no admin session in it.")
        }
        return AdminSession(token: token, expires: Self.date(object["expires"]) ?? Date().addingTimeInterval(600),
                            ends: Self.date(object["ends"]),
                            idleSeconds: (object["idleSeconds"] as? NSNumber)?.doubleValue,
                            profile: (object["profile"] as? String).flatMap(UUID.init(uuidString:)))
    }

    /// The app's "still here" while it is in active use: extends the admin session (never past its 2 hours).
    /// Throws `PeopleError.adminSessionNeeded` once it has ended.
    public func adminRenew(token: String) async throws -> (expires: Date, ends: Date?) {
        let (data, status) = try await request("admin_renew", body: ["token": token])
        try peopleCheck(data, status)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let expires = Self.date(object["expires"]) else {
            throw PeopleError.other("The plugin\u{2019}s answer had no time in it.")
        }
        return (expires, Self.date(object["ends"]))
    }

    /// Starts People over (the Owner only): every Profile, PIN and Device Config goes; devices stay known.
    public func peopleReset(token: String) async throws {
        let (data, status) = try await request("people_reset", body: ["token": token])
        try peopleCheck(data, status)
    }

    public func adminLock(token: String) async throws {
        let (data, status) = try await request("admin_lock", body: ["token": token])
        try peopleCheck(data, status)
    }

    /// `pins`: a new PIN for a Profile, or nil to remove it. Sent once, only here.
    /// `owner`: hand Owner to this admin Profile (the Owner's session only); nil leaves it as it is.
    /// `enforcePermissions`: the household's choice that the Indigo Mac checks Profile permissions (sent only
    /// when it is being changed; nil leaves it as it is).
    public func peopleSave(token: String, profiles: [Profile], devices: [InstalledDevice], pins: [UUID: String?],
                    owner: UUID? = nil, enforcePermissions: Bool? = nil, baseVersion: Int) async throws -> PeopleSave {
        var pinBody: [String: Any] = [:]
        for (id, pin) in pins { pinBody[id.uuidString] = pin.map { $0 as Any } ?? NSNull() }
        var body: [String: Any] = [
            "token": token, "baseVersion": baseVersion,
            "profiles": try Self.json(profiles), "devices": try Self.json(devices),
        ]
        if !pinBody.isEmpty { body["pins"] = pinBody }
        if let owner { body["owner"] = owner.uuidString }
        if let enforcePermissions { body["enforcePermissions"] = enforcePermissions }
        let (data, status) = try await request("people_save", body: body)
        try peopleCheck(data, status, allowed: [200, 409])
        if status == 409 { return .conflict(try Self.current(PeopleCopy.self, in: data, key: "current")) }
        struct Reply: Decodable { let version: Int }
        return .saved(version: try JSONDecoder().decode(Reply.self, from: data).version)
    }

    /// What a right Profile PIN brings: a proof for saving that Profile's Device Config here (none for a
    /// Profile without a PIN, or from an older plugin), and whether the admin session sent along now acts
    /// as the Owner (nil when no session was sent or the plugin has no Owners).
    public struct ProfileUnlock {
        public let proof: String?
        public let expires: Date?
        public let owner: Bool?

        public init(proof: String?, expires: Date?, owner: Bool?) {
            self.proof = proof
            self.expires = expires
            self.owner = owner
        }
    }

    /// `token`: the admin session, if one is running, so it acts as this Profile from now on.
    public func profileUnlock(profile: UUID, pin: String, device: UUID, token: String? = nil) async throws -> ProfileUnlock {
        var body: [String: Any] = ["profile": profile.uuidString, "pin": pin, "device": device.uuidString]
        if let token { body["token"] = token }
        let (data, status) = try await request("profile_unlock", body: body)
        try peopleCheck(data, status)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ProfileUnlock(proof: object["proof"] as? String, expires: Self.date(object["expires"]),
                             owner: object["owner"] as? Bool)
    }

    /// The person's Device Config here, or an empty one (version 0) when none yet.
    public func config(device: UUID, profile: UUID) async throws -> DeviceConfig {
        let (data, status) = try await request("config", query: ["device": device.uuidString, "profile": profile.uuidString])
        try peopleCheck(data, status)
        var config = try JSONDecoder().decode(DeviceConfig.self, from: data)
        config.device = device
        config.profile = profile
        return config
    }

    /// `proof`: the Profile's proof from its PIN; `token`: an admin session, which does as well. "proof" is
    /// always sent (null when there is none), which tells the plugin this build knows about proofs.
    public func configSave(device: UUID, profile: UUID, config: DeviceConfig, baseVersion: Int,
                    proof: String?, token: String?) async throws -> ConfigSave {
        var body: [String: Any] = [
            "device": device.uuidString, "profile": profile.uuidString,
            "config": try Self.json(config), "baseVersion": baseVersion,
            "proof": proof.map { $0 as Any } ?? NSNull(),
        ]
        if let token { body["token"] = token }
        let (data, status) = try await request("config_save", body: body)
        try peopleCheck(data, status, allowed: [200, 409])
        if status == 409 {
            var theirs = try Self.current(DeviceConfig.self, in: data, key: "config")
            theirs.device = device
            theirs.profile = profile
            return .conflict(theirs)
        }
        struct Reply: Decodable { let version: Int }
        return .saved(version: try JSONDecoder().decode(Reply.self, from: data).version)
    }

    /// A Profile's own setup for the sizes given, the same on every device (plugin 0.17.0). Returns the new
    /// People version.
    public func profileLayoutSave(device: UUID, profile: UUID, layouts: [String: ProfileLayout],
                                  proof: String?, token: String?) async throws -> Int {
        var body: [String: Any] = [
            "device": device.uuidString, "profile": profile.uuidString,
            "layouts": try Self.json(layouts),
            "proof": proof.map { $0 as Any } ?? NSNull(),
        ]
        if let token { body["token"] = token }
        let (data, status) = try await request("profile_layout_save", body: body)
        try peopleCheck(data, status)
        struct Reply: Decodable { let version: Int }
        return try JSONDecoder().decode(Reply.self, from: data).version
    }

    public func configDelete(token: String, device: UUID, profile: UUID) async throws {
        let (data, status) = try await request("config_delete", body: [
            "token": token, "device": device.uuidString, "profile": profile.uuidString,
        ])
        try peopleCheck(data, status)
    }

    // MARK: Helpers

    /// The plugin's own errors carry `{"error": "..."}`; Indigo's (a refused API key) don't.
    private func peopleCheck(_ data: Data, _ status: Int, allowed: Set<Int> = [200]) throws {
        guard !allowed.contains(status) else { return }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           var message = object["error"] as? String {
            switch status {
            case 401:
                if object["pinNeeded"] as? Bool == true { throw PeopleError.pinNeeded(message) }
                throw PeopleError.adminSessionNeeded(message)
            case 403:
                throw Self.forbidden(object, message: message)
            case 429:
                if let wait = (object["retryAfter"] as? NSNumber)?.intValue {
                    message = "Too many wrong PINs. Try again in \(Self.waitWords(wait))."
                }
                throw PeopleError.paused(message)
            default: throw PeopleError.other(message)
            }
        }
        try check(data, status, allowed: allowed)
    }

    /// A 403 from People: locked, a wrong PIN (it says how many tries are left before the pause), or another
    /// refusal, which says nothing about the PIN (so a PIN kept for Face ID isn't forgotten over it).
    nonisolated static func forbidden(_ object: [String: Any], message: String) -> PeopleError {
        if object["locked"] as? Bool == true { return .locked(message) }
        if let left = object["triesLeft"] as? Int {
            return .wrongPIN(message + (left == 1 ? " 1 try left." : " \(left) tries left."))
        }
        return .refused(message)
    }

    /// "45 seconds", "5 minutes", "2 hours": the plugin's pauses grow with each round of wrong PINs.
    public nonisolated static func waitWords(_ seconds: Int) -> String {
        if seconds < 120 { return seconds == 1 ? "1 second" : "\(seconds) seconds" }
        let minutes = (seconds + 59) / 60
        if minutes < 120 || minutes % 60 != 0 { return "\(minutes) minutes" }
        return "\(minutes / 60) hours"
    }

    private static func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    /// A 409's current copy: the whole reply, or under `key` if the plugin nests it there.
    private static func current<T: Decodable>(_ type: T.Type, in data: Data, key: String) throws -> T {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let nested = object[key] as? [String: Any] {
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: nested))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// An expiry as ISO 8601 text or seconds since 1970.
    private static func date(_ value: Any?) -> Date? {
        if let seconds = value as? Double { return Date(timeIntervalSince1970: seconds) }
        if let seconds = value as? Int { return Date(timeIntervalSince1970: TimeInterval(seconds)) }
        guard let text = value as? String else { return nil }
        if let seconds = Double(text) { return Date(timeIntervalSince1970: seconds) }
        return InstalledDevice.date(from: text)
    }
}

// MARK: - Face ID and Touch ID

/// Face ID or Touch ID in place of typing a PIN, when the person said yes to it on this device (asked after
/// typing the PIN; never offered on a kiosk). The PIN is kept in a Keychain item that only the current
/// enrolled biometrics can open (no device passcode: the PIN pad is the fallback), on this device only,
/// never synced or backed up; the plugin still checks it every time, so a device can't skip it.
public enum BiometricPIN {
    /// "Face ID", "Touch ID", "Optic ID", or nil when this device has none set up.
    public static var name: String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return nil
        }
    }

    public static var symbol: String {
        switch LAContext().biometryType {
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "faceid"
        }
    }

    /// Whether biometrics may unlock this PIN here (a plain flag beside the protected item).
    public static func has(_ account: String) -> Bool { Keychain.get(account: flag(account)) == "1" }

    /// Keeps the PIN for biometrics. Quietly does nothing on a device without a passcode.
    public static func store(_ pin: String, account: String) {
        guard name != nil else { return }
        forget(account)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           [.biometryCurrentSet], nil) else { return }
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "IndigoHome.pins",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccount as String: account,
            kSecAttrAccessControl as String: access,
            kSecValueData as String: Data(pin.utf8),
        ]
        if SecItemAdd(add as CFDictionary, nil) == errSecSuccess { Keychain.set("1", account: flag(account), accessible: Keychain.thisDeviceOnly) }
    }

    /// What asking for Face ID or Touch ID came to.
    public enum Outcome: Equatable {
        /// The PIN kept for it.
        case pin(String)
        /// The person chose "Use PIN Instead" (or closed the system's prompt): type it, nothing is wrong.
        case typeInstead
        /// Biometrics didn't recognize them, or the PIN couldn't be read.
        case failed
    }

    /// The system prompt's button for typing the PIN instead (owner, 18 November 2026: Touch ID was forced,
    /// with no way to type the PIN short of cancelling the whole unlock).
    public static let typeInsteadTitle = "Use PIN Instead"

    /// Asks for Face ID or Touch ID and gives back the PIN. The prompt's own buttons say "Use PIN Instead":
    /// both lead back to the number pad, which is the way in without biometrics (the device passcode is not
    /// offered: the PIN is the alternative).
    public static func read(_ account: String, reason: String) async -> Outcome {
        let context = LAContext()
        context.localizedFallbackTitle = typeInsteadTitle
        #if os(macOS)
        // The Mac's Touch ID panel shows both buttons, so two "Use PIN Instead" sat one above the other
        // (owner's screenshot, 26 November 2026). Cancel still leads to the number pad.
        context.localizedCancelTitle = "Cancel"
        #else
        context.localizedCancelTitle = typeInsteadTitle
        #endif
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) else {
                return .failed
            }
        } catch let error as LAError {
            switch error.code {
            case .userFallback, .userCancel, .systemCancel, .appCancel: return .typeInstead
            default: return .failed
            }
        } catch {
            return .failed
        }
        let (status, pin) = await Task.detached { () -> (OSStatus, String?) in
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "IndigoHome.pins",
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecUseAuthenticationContext as String: context,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, (result as? Data).flatMap { String(data: $0, encoding: .utf8) })
        }.value
        if let pin, status == errSecSuccess { return .pin(pin) }
        // The flag says a PIN is kept, but there is none (a device restored from a backup, or the item
        // lost): forget the flag, so Face ID isn't offered for it again (round-2 review, startup L1).
        if status == errSecItemNotFound { Keychain.set("", account: flag(account)) }
        return .failed
    }

    /// Builds before round 2 saved the "kept for Face ID" flags so that they could travel in a backup;
    /// rewritten once as this device only (round-2 review, startup L1).
    public static func migrateFlagsOnce() {
        let key = "pinBiometricsFlagsThisDeviceOnly"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        for account in Keychain.accounts(prefix: "pinBiometrics.") where Keychain.get(account: account) == "1" {
            Keychain.set("1", account: account, accessible: Keychain.thisDeviceOnly)
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    public static func forget(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "IndigoHome.pins",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        Keychain.set("", account: flag(account))
    }

    /// This Device › Forget Face ID for PINs: every PIN kept for biometrics here, and every "Not Now".
    public static func forgetAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "IndigoHome.pins",
            kSecUseDataProtectionKeychain as String: true,
        ]
        SecItemDelete(query as CFDictionary)
        for account in Keychain.accounts(prefix: "pinBiometrics.") { Keychain.set("", account: account) }
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(declinedPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Whether any PIN is kept for biometrics on this device.
    public static var anyKept: Bool { !Keychain.accounts(prefix: "pinBiometrics.").isEmpty }

    /// Whether to ask "Use Face ID for this PIN on this device?" after the PIN was typed: the device has
    /// biometrics, this PIN isn't kept yet, nobody said Not Now for it, and the device isn't a kiosk.
    public static func shouldOffer(_ account: String, kiosk: Bool) -> Bool {
        !kiosk && name != nil && !has(account) && !UserDefaults.standard.bool(forKey: declinedPrefix + account)
    }

    /// "Not Now": not asked again for this PIN on this device (until Forget Face ID for PINs).
    public static func decline(_ account: String) { UserDefaults.standard.set(true, forKey: declinedPrefix + account) }

    private static let declinedPrefix = "pinBiometricsDeclined."

    private static func flag(_ account: String) -> String { "pinBiometrics." + account }
}
