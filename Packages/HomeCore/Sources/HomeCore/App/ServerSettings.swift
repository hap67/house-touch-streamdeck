import Foundation
import Observation
import Security

/// Which ways in are tried. The raw values are what is saved, so they stay as they were before the VPN
/// address (issue #109): `localOnly` now means "the person's own addresses" (home, then VPN).
public enum RouteMode: String, CaseIterable, Identifiable {
    case auto, localOnly, reflectorOnly
    public var id: String { rawValue }
    public var label: String { label(hasVPN: false) }
    /// The words for the route picker; with a VPN address set they name it.
    public func label(hasVPN: Bool) -> String {
        switch self {
        case .auto: return hasVPN ? "Home, then VPN, then Reflector" : "Local first, then Reflector"
        case .localOnly: return hasVPN ? "Home and VPN only" : "Local only"
        case .reflectorOnly: return "Reflector only"
        }
    }
}

/// How big battery levels are drawn on the plans (a per-device choice, like showing them at all).
public enum BatterySize: String, CaseIterable, Identifiable {
    case small, medium, large, extraLarge
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        }
    }
    /// The text's size in points.
    public var points: CGFloat {
        switch self {
        case .small: return 10
        case .medium: return 14
        case .large: return 18
        case .extraLarge: return 24
        }
    }
}

/// What a tap would act on, for the "Ask before acting" settings. Doors, garage doors and locks are
/// not here: they always ask.
public enum AskKind {
    /// Shades and blinds: slow to move, and every move costs battery, so they ask unless told not to.
    case shade
    /// Lights, switches, fans and plugs: instant and free, so they don't.
    case light
    /// Action groups.
    case scene
}

/// Per-device settings. The API key lives in the Keychain; everything else in UserDefaults.
@MainActor
@Observable
public final class ServerSettings {
    private enum Keys {
        static let localHost = "localHost"
        static let reflectorName = "reflectorName"
        static let vpnAddress = "vpnAddress"
        static let routeMode = "routeMode"
        static let allowEditing = "allowEditing"
        static let showLabels = "showLabels"
        static let showBattery = "showBattery"
        static let batterySize = "batterySize"
        static let useDeviceLocation = "useDeviceLocation"
        static let askShades = "askShades"
        static let hideZWaveAlerts = "hideZWaveAlerts"
        static let askLights = "askLights"
        static let askScenes = "askScenes"
        static let devicePlace = "devicePlace"
        static let devicePlaceName = "devicePlaceName"
        static let owner = "owner"
        static let practiceMode = "practiceMode"
        static let developerMode = "developerMode"
        static let depth = "depth"
        static let appearance = "appearance"
        static let showDeviceRemotes = "showDeviceRemotesInSidebar"
        static let useProfilePermissions = "useProfilePermissions"
        static let keyWorkedHost = "keyWorkedHost"           // round 2's; removed on launch
        static let keyWorkedReflector = "keyWorkedReflector"
        static let keyAddress = "keyAddress"                 // round 3's; read once for the binding, then removed
        static let keyReflector = "keyReflector"
        static let keyBinding = "apiKeyBinding"
        /// Set once the round-4 migration (binding a key saved before round 4 to the saved address) has
        /// run, or a binding has been saved: from then on a key without a binding is bound to nowhere,
        /// never to whatever address happens to be saved (round 6, security L2).
        static let keyBindingMigrated = "apiKeyBindingMigrated"
        static let welcomeDone = "welcomeDone"               // the welcome's own flag (`WelcomeState`)
        static let beforeDemo = "settingsBeforeDemo"
    }

    /// The home address, the Reflector name and the API key as committed. The Connection page, its sheet
    /// and the welcome edit copies of their own and hand them over with `commitConnection` when the person
    /// is done (submit, the page closing, Connect): before round 2 every keystroke landed here, so typing
    /// an address forgot the certificate and cleared the key one letter at a time (security M1).
    public private(set) var localHost: String {
        didSet { UserDefaults.standard.set(localHost, forKey: Keys.localHost) }
    }
    public private(set) var reflectorName: String {
        didSet { UserDefaults.standard.set(reflectorName, forKey: Keys.reflectorName) }
    }
    /// The VPN address as committed (issue #109): the person's own second address for Indigo (over a VPN,
    /// or their own domain), tried after the home address and before the Reflector. Optional; parsed as
    /// strictly as the home address. Committed with the rest by `commitConnection`.
    public private(set) var vpnAddress: String {
        didSet { UserDefaults.standard.set(vpnAddress, forKey: Keys.vpnAddress) }
    }

    /// Told whenever a committed connection setting (address, Reflector, key, its binding, route) changes,
    /// so the store reconnects from wherever the change was made (Settings, the connection sheet, the
    /// welcome).
    @ObservationIgnored public var connectionChanged: (@MainActor () -> Void)?
    /// Whether "Use the Saved Key Here" may bind the saved key to the address and Reflector now committed:
    /// the app sets it to "an admin session of the real house is active" (round 4).
    @ObservationIgnored public var mayRebindKey: @MainActor () -> Bool = { false }
    /// Forgets the copies of the real house kept on this device (plans, images, names, tags, its shared
    /// dashboards), for `DeviceReset`; set by the real house's `AppSession`.
    @ObservationIgnored public var forgetHouseCopies: (@MainActor () -> Void)?
    /// Why the API key couldn't be saved in the keychain, or nil.
    public private(set) var keychainProblem: String?
    /// The Reflector name typed last time couldn't be used, in words; the rest of that commit was taken
    /// (round 3, startup L2). Nil after a commit with a usable name.
    public private(set) var reflectorRefused: String?
    /// The home address typed last time isn't a plain host and port (round 4, security H1), in words; the
    /// saved address stayed and the rest of that commit was taken. Nil after a commit with a usable one.
    public private(set) var addressRefused: String?
    /// The same for the VPN address: the saved one stayed and the rest of that commit was taken.
    public private(set) var vpnRefused: String?

    /// The demo house is showing: these are still the real house's settings, so nothing that decides where
    /// the API key goes or who may change it can be changed from inside the demo (its admin PIN is 1234 and
    /// it is never a kiosk; round 3, security H1). Set by `AppSession`.
    public internal(set) var isDemoSession = false {
        didSet { demoSessionChanged() }
    }

    /// Allow editing, Practice mode and Developer mode are this device's, not the demo's: they are noted
    /// when the demo house opens and put back when it is left, so nobody can go into the demo (on a kiosk,
    /// an admin can) and come back with them changed (round 4, correctness L6). The note is kept in
    /// UserDefaults, so it survives the app being closed while in the demo.
    private func demoSessionChanged() {
        let d = UserDefaults.standard
        if isDemoSession {
            guard d.dictionary(forKey: Keys.beforeDemo) == nil else { return }
            d.set([Keys.allowEditing: allowEditing, Keys.practiceMode: practiceMode, Keys.developerMode: developerMode],
                  forKey: Keys.beforeDemo)
        } else if let before = d.dictionary(forKey: Keys.beforeDemo) {
            if let value = before[Keys.allowEditing] as? Bool { allowEditing = value }
            if let value = before[Keys.practiceMode] as? Bool { practiceMode = value }
            if let value = before[Keys.developerMode] as? Bool { developerMode = value }
            d.removeObject(forKey: Keys.beforeDemo)
        }
    }
    /// What a connection change made from inside the demo house is refused with.
    public static let demoRefusal = "Leave the demo house to change how this device connects to your Indigo."

    /// Where the saved API key may be sent (round 4): the home host, Reflector name and scheme class it
    /// was typed for. Set whenever a key is typed, and by "Use the Saved Key Here"; nothing else changes
    /// it, so changing the address, the Reflector or the route never moves the key. Every request that
    /// carries the key checks it (`keyGrant`). Nil with no key.
    ///
    /// Saved only by `storeBinding` (commit, rebind, reset), never by an observer: the one at launch
    /// (`loadBinding`) writes only what it must, and only when protected data can be written (round 7,
    /// correctness L1: a `didSet` here fired for the load at the end of `init` and removed the saved
    /// binding whenever the keychain couldn't give the key).
    public private(set) var keyBinding: KeyBinding?

    /// Sets the key's binding and saves it (or removes it, for nil).
    private func storeBinding(_ binding: KeyBinding?) {
        keyBinding = binding
        if let binding, let data = try? JSONEncoder().encode(binding) {
            UserDefaults.standard.set(data, forKey: Keys.keyBinding)
            UserDefaults.standard.set(true, forKey: Keys.keyBindingMigrated)
        } else {
            UserDefaults.standard.removeObject(forKey: Keys.keyBinding)
        }
    }

    /// The key with its binding, for whatever builds a request; nil with no key. The key comes out of it
    /// only for a URL whose real host the binding allows.
    public var keyGrant: APIKeyGrant? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let keyBinding else { return nil }
        return APIKeyGrant(key: key, binding: keyBinding)
    }

    /// The places the connection would go to now that the saved key doesn't belong to, in words for the
    /// Connection page and the status ("The API key belongs to … Type it again to use it with …"), or nil
    /// when the key may go to every one of them (or there is no key).
    public var keyNotForHere: String? {
        guard let grant = keyGrant else { return nil }
        let outside = endpoints().filter { !grant.binding.allows($0.base) }
        guard !outside.isEmpty else { return nil }
        let hosts = outside.compactMap { ConnectionRule.hostOf($0.base) }
        var unique: [String] = []
        for host in hosts where !unique.contains(host) { unique.append(host) }
        let plainOnly = outside.allSatisfy { $0.base.scheme == "ws" }
            && unique.allSatisfy { $0 == grant.binding.localHost || $0 == grant.binding.vpnHost }
        if plainOnly {
            return "The API key was given for a secure connection to \(grant.binding.places). Type it again to use it unencrypted (ws:// or http://)."
        }
        return "The API key belongs to \(grant.binding.places). Type it again to use it with \(unique.joined(separator: " and "))."
    }

    /// Takes the connection settings the person finished editing. Returns why something couldn't be used,
    /// or nil.
    ///
    /// - A home address that isn't a plain host and port, or a Reflector name that isn't one, is refused by
    ///   itself: the rest is still taken, the saved value stays, and `addressRefused` / `reflectorRefused`
    ///   say why (round 3, startup L2; round 4, security H1).
    /// - Saved certificates and "speaks TLS" records are never forgotten here, whatever the address: they
    ///   are kept per host, and only Forget Saved Certificate (under the strict rule) and Reset This
    ///   Device's Connection clear them (round 6, security M1: pointing the address away and back while
    ///   offline forgot the pin, and the next certificate seen at home was trusted on first use).
    /// - **The API key** (round 4): `apiKey` nil or empty means the key field was left empty: the saved key
    ///   stays, bound where it was. A typed key replaces it and is bound to the address and Reflector as
    ///   committed here (`keyBinding`). Changing the address, the Reflector or the route never touches the
    ///   key: it only ever goes where it is bound.
    /// - The VPN address (issue #109) follows the same rules as the home address: refused by itself when it
    ///   isn't a plain host and port (`vpnRefused`), and a refused one holds back a typed key. `vpn` nil
    ///   leaves the saved VPN address as it is (a caller with no VPN field).
    /// - Refused entirely inside the demo house.
    @discardableResult
    public func commitConnection(host proposedHost: String, reflector proposed: String, apiKey key: String?,
                                 vpn proposedVPN: String? = nil) -> String? {
        guard !isDemoSession else { return Self.demoRefusal }
        let reflectorProblem = ConnectionRule.reflectorProblem(proposed)
        let reflector = reflectorProblem == nil ? proposed : reflectorName
        reflectorRefused = reflectorProblem
        let addressProblem = ConnectionRule.addressProblem(proposedHost)
        let host = addressProblem == nil ? proposedHost : localHost
        addressRefused = addressProblem
        let vpnProblem = proposedVPN.flatMap(ConnectionRule.vpnProblem)
        let vpn = vpnProblem == nil ? (proposedVPN ?? vpnAddress) : vpnAddress
        if proposedVPN != nil { vpnRefused = vpnProblem }
        let typedKey = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // A typed key is taken only together with addresses and a Reflector name that can be used: bound
        // to the saved ones instead, it would go to an address the person was just replacing, possibly one
        // someone else had set (round 5, security M2). It stays in the field to be saved with the fix.
        let refusedPart = addressProblem != nil || reflectorProblem != nil || vpnProblem != nil
        keyHeldBack = refusedPart && !typedKey.isEmpty ? Self.keyHeldBackText : nil

        let before = connectionSignature
        if localHost != host { localHost = host }
        if reflectorName != reflector { reflectorName = reflector }
        if vpnAddress != vpn { vpnAddress = vpn }
        if !typedKey.isEmpty, !refusedPart {
            apiKey = typedKey
            var binding = KeyBinding.of(host: localHost, reflector: reflectorName, vpn: vpnAddress)
            binding.keyHash = KeyBinding.hash(typedKey)
            storeBinding(binding)
        }
        if connectionSignature != before { connectionChanged?() }
        let problems = [addressProblem, vpnProblem, reflectorProblem, keyHeldBack].compactMap { $0 }
        return problems.isEmpty ? nil : problems.joined(separator: " ")
    }

    /// A key typed in the last commit wasn't saved because an address or the Reflector name with it was
    /// refused (round 5, security M2), in words; nil otherwise.
    public private(set) var keyHeldBack: String?
    public static let keyHeldBackText = "The API key wasn\u{2019}t saved, because an address or the Reflector name with it can\u{2019}t be used. Fix that, and the key is saved with it."

    /// Where "Use the Saved Key Here" would bind the saved key: the addresses and Reflector now committed.
    /// Nil when there is no key, when it already belongs there, when nothing usable is committed, or when
    /// the home address was typed plain (`ws://`, `http://`): a key is never moved to an unencrypted address
    /// without being typed for it (round 5, security L2). A VPN address typed plain is left out of the
    /// target for the same reason (the key has to be typed again for it).
    public var rebindTarget: KeyBinding? {
        guard !apiKey.isEmpty else { return nil }
        var binding = KeyBinding.of(host: localHost, reflector: reflectorName, vpn: vpnAddress)
        if binding.vpnPlain {
            binding.vpnHost = nil
            binding.vpnPlain = false
        }
        guard !binding.plain, binding.localHost != nil || binding.reflector != nil || binding.vpnHost != nil,
              binding != keyBinding else { return nil }
        return binding
    }

    /// "Use the Saved Key Here": binds the saved key to the address and Reflector now committed
    /// (`rebindTarget`, which the app names and asks to confirm first), without typing it again. Only in an
    /// admin session of the real house (`mayRebindKey`); never in the demo, never to a plain address.
    @discardableResult
    public func rebindKey() -> Bool {
        guard !isDemoSession, mayRebindKey(), var binding = rebindTarget else { return false }
        binding.keyHash = KeyBinding.hash(apiKey)
        storeBinding(binding)
        connectionChanged?()
        return true
    }

    /// Moves on every Reset This Device's Connection, so a Connection page opened before it (in another
    /// window, say) doesn't commit its old fields over the reset when it closes (round 6, security L3).
    public private(set) var resetGeneration = 0

    /// "Reset This Device's Connection" (round 4, security M2: a kiosk whose certificate changed, or whose
    /// plugin is gone, had no way out but reinstalling): erases the API key and its binding, the address,
    /// the Reflector name, the route, and every host's pin and TLS record. It can't send the key anywhere
    /// because it deletes it, so anyone may use it outside the demo house. The People copy and the admin
    /// session are the `ProfileStore`'s (`resetForNewConnection`). Returns whether it ran.
    @discardableResult
    public func resetConnection() -> Bool {
        guard !isDemoSession else { return false }
        resetGeneration += 1
        apiKey = ""
        storeBinding(nil)
        localHost = ""
        reflectorName = ""
        vpnAddress = ""
        routeMode = .auto
        addressRefused = nil
        vpnRefused = nil
        reflectorRefused = nil
        keyHeldBack = nil
        HostSecurity.forgetEveryHost()
        // The trust delegate's home host goes too, so no certificate is accepted for it until the next
        // connection sets one (round 5, security L3).
        IndigoTrust.shared.setLocalHost(nil)
        connectionChanged?()
        return true
    }

    public private(set) var routeMode: RouteMode {
        didSet { UserDefaults.standard.set(routeMode.rawValue, forKey: Keys.routeMode) }
    }

    /// Changes the route; refused inside the demo house. The key isn't touched: it goes only where it is
    /// bound, whatever the route (round 4). Returns whether it changed.
    @discardableResult
    public func setRouteMode(_ mode: RouteMode) -> Bool {
        guard !isDemoSession, mode != routeMode else { return false }
        routeMode = mode
        connectionChanged?()
        return true
    }

    public var allowEditing: Bool { didSet { UserDefaults.standard.set(allowEditing, forKey: Keys.allowEditing) } }
    public var showLabels: Bool { didSet { UserDefaults.standard.set(showLabels, forKey: Keys.showLabels) } }
    /// Battery levels beside battery-run devices on the plans.
    public var showBattery: Bool { didSet { UserDefaults.standard.set(showBattery, forKey: Keys.showBattery) } }
    public var batterySize: BatterySize { didSet { UserDefaults.standard.set(batterySize.rawValue, forKey: Keys.batterySize) } }
    /// Ask before a tap acts, by kind of thing. A widget or plan item can say otherwise for itself.
    public var askShades: Bool { didSet { UserDefaults.standard.set(askShades, forKey: Keys.askShades) } }
    /// Leaves Z-Wave trouble (devices that didn't answer, Z-Wave errors in Indigo's log) out of Alerts on
    /// this device. It is common and passing; some of the family don't want to see it.
    public var hideZWaveAlerts: Bool { didSet { UserDefaults.standard.set(hideZWaveAlerts, forKey: Keys.hideZWaveAlerts) } }
    public var askLights: Bool { didSet { UserDefaults.standard.set(askLights, forKey: Keys.askLights) } }
    public var askScenes: Bool { didSet { UserDefaults.standard.set(askScenes, forKey: Keys.askScenes) } }

    public func asks(_ kind: AskKind) -> Bool {
        switch kind {
        case .shade: return askShades
        case .light: return askLights
        case .scene: return askScenes
        }
    }

    /// Weather and map widgets with no place of their own show where this device is, asked of the
    /// device itself; with this off, or on a device that can't tell, they use `devicePlace`.
    public var useDeviceLocation: Bool { didSet { UserDefaults.standard.set(useDeviceLocation, forKey: Keys.useDeviceLocation) } }
    /// This device's place typed in by hand, as "latitude, longitude" (empty: none), and its name.
    public var devicePlace: String { didSet { UserDefaults.standard.set(devicePlace, forKey: Keys.devicePlace) } }
    public var devicePlaceName: String { didSet { UserDefaults.standard.set(devicePlaceName, forKey: Keys.devicePlaceName) } }
    /// Where the key is kept: the app's Keychain item, unless a program of its own brings its own place.
    @ObservationIgnored private let keyPlace: APIKeyPlace
    /// Kept with `kSecAttrAccessibleAfterFirstUnlock` (not "this device only") on purpose: restoring a
    /// backup to a new iPhone brings the key along, so the family doesn't have to find it again. Unlike
    /// the device's People identity and the Face ID flags, it doesn't identify this one device.
    public private(set) var apiKey: String {
        didSet {
            let status = keyPlace.save(apiKey)
            keychainProblem = status == errSecSuccess ? nil
                : "The API key couldn\u{2019}t be saved in this device\u{2019}s keychain (error \(status)). It works until the app is closed; type it again later."
        }
    }
    /// Whose personal layer this device shows: an Indigo variable name such as `floorplan_user_robin`, or empty.
    public var owner: String { didSet { UserDefaults.standard.set(owner, forKey: Keys.owner) } }
    /// Practice mode: devices show live, but taps and controls only change what's on screen; nothing is
    /// sent to Indigo (layout saves still are). For testing the app without switching the house.
    public var practiceMode: Bool { didSet { UserDefaults.standard.set(practiceMode, forKey: Keys.practiceMode) } }
    /// Developer mode: a wrench on the floorplan opens tools to fake the time of day and device states.
    public var developerMode: Bool { didSet { UserDefaults.standard.set(developerMode, forKey: Keys.developerMode) } }
    /// 3D styling strength on this device, 0 (flat) to 2 (the Settings slider shows 1 as 50%).
    public var depth: Double { didSet { UserDefaults.standard.set(depth, forKey: Keys.depth) } }
    /// "auto", "light" or "dark" on this device.
    public var appearance: String { didSet { UserDefaults.standard.set(appearance, forKey: Keys.appearance) } }
    /// Each A/V device's own full remote listed in the sidebar's A/V section, as before build 55. Off by
    /// default: the family uses remote dashboards, and a device's full remote is for when something isn't
    /// working (owner, 17 November 2026). They are always on the A/V page, under Device Remotes.
    public var showDeviceRemotes: Bool { didSet { UserDefaults.standard.set(showDeviceRemotes, forKey: Keys.showDeviceRemotes) } }
    /// Settings › Testing › "Use profile permissions (1.0)": the profile in use decides what may be edited
    /// and operated. Off by default during the alpha (owner, 16 November 2026); each device keeps its own.
    /// Changed only through `setUseProfilePermissions`, which the demo house can't (round 3, security H1).
    public private(set) var useProfilePermissions: Bool { didSet { UserDefaults.standard.set(useProfilePermissions, forKey: Keys.useProfilePermissions) } }

    /// Switches "Use profile permissions"; refused inside the demo house. Who may is the caller's check
    /// (`ProfileStore.mayChangeConnection`).
    public func setUseProfilePermissions(_ on: Bool) {
        guard !isDemoSession else { return }
        useProfilePermissions = on
    }
    /// Developer mode: the time of day the plan pretends it is (minutes after midnight), or nil for the real
    /// time. Not saved; the app starts on the real time.
    public var clockOverride: Double?

    /// Now, or today at the developer's chosen time.
    public func now(_ real: Date = Date()) -> Date {
        guard let minutes = clockOverride else { return real }
        return Calendar.current.startOfDay(for: real).addingTimeInterval(minutes * 60)
    }

    public convenience init() { self.init(keyPlace: .app) }

    /// `keyPlace` other than the app's is for a program that isn't the app (the Stream Deck plugin), which must
    /// neither read nor replace the app's key.
    public init(keyPlace: APIKeyPlace) {
        self.keyPlace = keyPlace
        let d = UserDefaults.standard
        localHost = d.string(forKey: Keys.localHost) ?? ""
        reflectorName = d.string(forKey: Keys.reflectorName) ?? ""
        vpnAddress = d.string(forKey: Keys.vpnAddress) ?? ""
        routeMode = RouteMode(rawValue: d.string(forKey: Keys.routeMode) ?? "") ?? .auto
        allowEditing = d.bool(forKey: Keys.allowEditing)
        showLabels = Self.flag(d, Keys.showLabels, default: true)
        showBattery = d.bool(forKey: Keys.showBattery)
        batterySize = BatterySize(rawValue: d.string(forKey: Keys.batterySize) ?? "") ?? .small
        useDeviceLocation = Self.flag(d, Keys.useDeviceLocation, default: true)
        askShades = Self.flag(d, Keys.askShades, default: true)
        hideZWaveAlerts = d.bool(forKey: Keys.hideZWaveAlerts)
        askLights = d.bool(forKey: Keys.askLights)
        askScenes = d.bool(forKey: Keys.askScenes)
        devicePlace = d.string(forKey: Keys.devicePlace) ?? ""
        devicePlaceName = d.string(forKey: Keys.devicePlaceName) ?? ""
        apiKey = keyPlace.read() ?? ""
        keyBinding = nil
        d.removeObject(forKey: Keys.keyWorkedHost)
        d.removeObject(forKey: Keys.keyWorkedReflector)
        owner = d.string(forKey: Keys.owner) ?? ""
        practiceMode = d.bool(forKey: Keys.practiceMode)
        developerMode = d.bool(forKey: Keys.developerMode)
        depth = Self.number(d, Keys.depth, default: 0.5, in: 0...2)
        appearance = d.string(forKey: Keys.appearance) ?? "auto"
        showDeviceRemotes = d.bool(forKey: Keys.showDeviceRemotes)
        useProfilePermissions = Self.flag(d, Keys.useProfilePermissions, default: false)
        // A key in the keychain with nothing else saved is left from an earlier install of the app (the
        // keychain outlives deleting the app; UserDefaults don't): it belongs to nothing this install knows,
        // so it is deleted and the welcome shows as on any new device (round 5, security L5). Only when
        // this device's protected data can be read and the welcome was never finished here: launched
        // before the first unlock (prewarming), UserDefaults can read as empty, and the owner's key would
        // have been deleted (round 6, security L2).
        let readable = keyPlace.isReadable()
        if Self.mayDeleteLeftoverKey(d, apiKey: apiKey, localHost: localHost, reflectorName: reflectorName,
                                     readable: readable) {
            _ = keyPlace.save("")
            apiKey = ""
        }
        // After everything else is set: the key's binding, or for an install from before round 4 (once)
        // the binding made now from what is saved (and saved at once).
        keyBinding = Self.loadBinding(d, apiKey: apiKey, localHost: localHost, reflectorName: reflectorName,
                                      mayWrite: readable)
        if readable {
            d.removeObject(forKey: Keys.keyAddress)
            d.removeObject(forKey: Keys.keyReflector)
        }
    }

    /// No key here, because the place it is kept in can't be opened now (a locked keychain): not the same as none saved.
    public var keyIsLockedAway: Bool { apiKey.isEmpty && !keyPlace.isReadable() }

    /// Reads a key that was locked away when the program started, with the binding saved for it. True when there is one.
    public func readKeyAgain() -> Bool {
        guard apiKey.isEmpty, keyPlace.isReadable(), let key = keyPlace.read(), !key.isEmpty else { return false }
        apiKey = key
        keyBinding = Self.loadBinding(.standard, apiKey: key, localHost: localHost, reflectorName: reflectorName)
        return true
    }

    /// Whether this device's protected files (UserDefaults, the keychain) can be read now: false only
    /// when the app was launched before the device was first unlocked, which the keychain says when asked
    /// for the key (the app's own `init` runs before `UIApplication` exists, so its flag can't be asked).
    /// Replaceable for tests.
    static var protectedDataAvailable: @MainActor () -> Bool = { !Keychain.isLocked(account: "apiKey") }

    /// The leftover-key rule with its round-6 conditions: protected data readable, and the welcome never
    /// finished on this install.
    static func mayDeleteLeftoverKey(_ d: UserDefaults, apiKey: String, localHost: String, reflectorName: String,
                                     readable: Bool) -> Bool {
        readable && !d.bool(forKey: Keys.welcomeDone)
            && isLeftoverKey(d, apiKey: apiKey, localHost: localHost, reflectorName: reflectorName)
    }

    /// A key with no address, no Reflector name, no binding and no round-3 record of where it belonged:
    /// left in the keychain by an install that was deleted (round 5, security L5).
    static func isLeftoverKey(_ d: UserDefaults, apiKey: String, localHost: String, reflectorName: String) -> Bool {
        let blank = { (text: String?) in (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !blank(apiKey) && blank(localHost) && blank(reflectorName) && blank(d.string(forKey: Keys.vpnAddress))
            && d.data(forKey: Keys.keyBinding) == nil
            && blank(d.string(forKey: Keys.keyAddress)) && blank(d.string(forKey: Keys.keyReflector))
    }

    /// The key's binding as saved; with a key but none saved (an install from before round 4, the first
    /// time only), the address and Reflector name saved now, or where round 3 recorded the key as
    /// belonging when a field has since been emptied, saved at once so it can't drift. After that first
    /// time a key without a binding is bound to nowhere and has to be typed again. Nil without a key, but a
    /// saved binding is never removed here: a key the keychain couldn't give this once finds it again next
    /// time (round 6, security L2: removed, the next launch bound the key to whatever address was saved).
    /// Nothing is written, and nothing migrated, while `mayWrite` is false (protected data not readable).
    static func loadBinding(_ d: UserDefaults, apiKey: String, localHost: String, reflectorName: String,
                            mayWrite: Bool = true) -> KeyBinding? {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let save = { (binding: KeyBinding) in
            guard mayWrite, let data = try? JSONEncoder().encode(binding) else { return }
            d.set(data, forKey: Keys.keyBinding)
            d.set(true, forKey: Keys.keyBindingMigrated)
        }
        let hash = KeyBinding.hash(apiKey)
        if let data = d.data(forKey: Keys.keyBinding), var saved = try? JSONDecoder().decode(KeyBinding.self, from: data) {
            if let savedHash = saved.keyHash {
                // Made for another key (the keychain refused the new key when the binding was saved, so the
                // old key came back): the key is no longer known to belong anywhere (round 5, correctness L2).
                // Bound to nowhere, and saved so, so it isn't bound again to the saved address as an install
                // from before round 4 would be; the app asks for it to be typed again.
                guard savedHash == hash else {
                    let nowhere = KeyBinding(localHost: nil, reflector: nil, plain: false, keyHash: hash)
                    save(nowhere)
                    return nowhere
                }
                if mayWrite { d.set(true, forKey: Keys.keyBindingMigrated) }
                return saved
            }
            // Saved before round 5: given the key's digest now.
            saved.keyHash = hash
            save(saved)
            return saved
        }
        // Migrated once already, or protected data can't be read: a key without a binding belongs nowhere
        // (and is saved so only when it can be written).
        guard mayWrite, !d.bool(forKey: Keys.keyBindingMigrated) else {
            let nowhere = KeyBinding(localHost: nil, reflector: nil, plain: false, keyHash: hash)
            save(nowhere)
            return nowhere
        }
        var binding = KeyBinding.of(host: localHost, reflector: reflectorName)
        binding.keyHash = hash
        if binding.localHost == nil, ConnectionRule.parse(localHost) == nil,
           localHost.trimmingCharacters(in: .whitespaces).isEmpty, let old = d.string(forKey: Keys.keyAddress) {
            let plain = old.hasPrefix("ws:")
            if let address = ConnectionRule.parse(plain ? String(old.dropFirst(3)) : old) {
                binding.localHost = address.host
                binding.plain = plain
            }
        }
        if binding.reflector == nil, reflectorName.trimmingCharacters(in: .whitespaces).isEmpty,
           let old = d.string(forKey: Keys.keyReflector), ConnectionRule.reflectorProblem(old) == nil {
            let label = ConnectionRule.reflectorLabel(old)
            binding.reflector = label.isEmpty ? nil : label
        }
        save(binding)
        return binding
    }

    /// A stored yes or no, with a default when it was never set. A launch argument (`-showLabels NO`)
    /// arrives as a string, not a Bool, so words and digits are read too (16 November 2026: such
    /// arguments were silently ignored).
    private static func flag(_ d: UserDefaults, _ key: String, default value: Bool) -> Bool {
        guard let stored = d.object(forKey: key) else { return value }
        if let bool = stored as? Bool { return bool }
        switch (stored as? String)?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "yes", "true", "1", "on": return true
        case "no", "false", "0", "off": return false
        default: return value
        }
    }

    /// A stored number held to `range`, with a default when it was never set or isn't a usable number;
    /// strings (launch arguments such as `-depth 0.2`) are read too.
    private static func number(_ d: UserDefaults, _ key: String, default value: Double,
                               in range: ClosedRange<Double>) -> Double {
        let stored = d.object(forKey: key)
        let number = (stored as? Double) ?? (stored as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard let number, number.isFinite else { return value }
        return min(max(number, range.lowerBound), range.upperBound)
    }

    public struct Endpoint {
        public let route: IndigoRoute
        public let base: URL

        public init(route: IndigoRoute, base: URL) {

            self.route = route

            self.base = base

        }

    }

    /// The home address's host (lowercased, no port), or nil when none is typed.
    public var localHostName: String? { ConnectionRule.parse(localHost)?.host }

    /// A usable Reflector name is saved and the route may use it.
    public var hasReflector: Bool {
        routeMode != .localOnly && ConnectionRule.reflectorProblem(reflectorName) == nil
            && !ConnectionRule.reflectorLabel(reflectorName).isEmpty
    }

    /// The VPN address as it is used (issue #109): parsed strictly, and nil when it is empty, can't be used,
    /// or is the same host and port as the home address.
    public var vpn: ConnectionRule.LocalAddress? {
        ConnectionRule.vpnAddress(home: localHost, vpn: vpnAddress)
    }

    /// The VPN address's host (lowercased, no port) when the VPN route is in use, or nil.
    public var vpnHostName: String? { vpn?.host }

    /// Whether plain `ws`/`http` may be used with this host now: it is the home or VPN host, that address
    /// was typed plain, and the host has never spoken TLS here (`ConnectionRule.localSchemes`).
    public func plainAllowed(forHost host: String) -> Bool {
        let host = host.lowercased()
        let addresses = [ConnectionRule.parse(localHost), vpn].compactMap { $0 }.filter { $0.host == host }
        return addresses.contains { address in
            ConnectionRule.localSchemes(typed: address.typedScheme, speaksTLS: HostSecurity.speaksTLS(host),
                                        mode: routeMode).contains("ws")
        }
    }

    /// Endpoints to try, in order, by `ConnectionRule`: the local address (`wss`, or `ws` only when typed
    /// so for a host that never spoke TLS), then the VPN address under the same rule (issue #109; not when
    /// it is the home address again), then the Reflector (only a valid name). "Local only" tries the home
    /// and VPN addresses; "Reflector only" only the Reflector.
    public func endpoints() -> [Endpoint] {
        var result: [Endpoint] = []

        func add(_ address: ConnectionRule.LocalAddress, route: IndigoRoute) {
            let schemes = ConnectionRule.localSchemes(typed: address.typedScheme,
                                                      speaksTLS: HostSecurity.speaksTLS(address.host),
                                                      mode: routeMode)
            for scheme in schemes {
                // Built from the parsed host and port, and only when the URL reaches exactly that host
                // (round 4, security H1).
                if let url = address.url(scheme: scheme) {
                    result.append(Endpoint(route: route, base: url))
                }
            }
        }
        if routeMode != .reflectorOnly {
            if let address = ConnectionRule.parse(localHost) { add(address, route: .local) }
            if let vpn { add(vpn, route: .vpn) }
        }

        if routeMode != .localOnly, ConnectionRule.reflectorProblem(reflectorName) == nil {
            let name = ConnectionRule.reflectorLabel(reflectorName)
            var parts = URLComponents()
            parts.scheme = "wss"
            parts.host = KeyBinding.reflectorHost(name)
            if !name.isEmpty, let url = parts.url, ConnectionRule.hostOf(url) == KeyBinding.reflectorHost(name) {
                result.append(Endpoint(route: .reflector, base: url))
            }
        }
        return result
    }

    /// Changes to these mean the connection should be re-established.
    public var connectionSignature: String {
        let binding = keyBinding.map {
            "\($0.localHost ?? "")/\($0.reflector ?? "")/\($0.plain)/\($0.vpnHost ?? "")/\($0.vpnPlain)"
        } ?? ""
        return "\(localHost)|\(reflectorName)|\(vpnAddress)|\(routeMode.rawValue)|\(apiKey)|\(binding)"
    }
}

/// Who may change how this device connects (round-2 review, security M2 and M3; round 3, H1): an admin
/// always may; otherwise only on a device that isn't a kiosk, while profile permissions are off. Where no
/// admin can exist, permissions count as off, or the device would be locked out with nobody able to unlock
/// it (round 3, correctness M3). Since round 5 (security M1) the app asks it two ways:
/// - `ProfileStore.mayChangeConnection` (the address, Reflector, key, route, Connect): "no admin can exist"
///   means the plugin isn't answering with People and an admin PIN *now*. Safe because the key only goes
///   where it was typed for.
/// - `ProfileStore.mayChangeProtection` (the permissions switch, trusting or forgetting a certificate,
///   the demo house): "no admin can exist" goes by the People copy kept on this device, so going offline
///   or having the key refused opens none of these; nor, since round 6 (security L1), does Reset or
///   pointing the address elsewhere, because "this device had an admin" (`ProfileStore.hadAdmin`) stays
///   until the house it was seen in sends People without an admin PIN. Reset This Device's Connection is
///   the way out of a stuck connection.
public enum ConnectionAuthority {
    public static func mayChange(isAdmin: Bool, kiosk: Bool, permissionsOn: Bool, adminPossible: Bool = true) -> Bool {
        isAdmin || (!kiosk && (!permissionsOn || !adminPossible))
    }
}

/// Where the API key is kept. The app has one place, its own Keychain item.
public struct APIKeyPlace {
    let read: @MainActor () -> String?
    /// Saves the key, or removes it for an empty one; the Keychain's status, `errSecSuccess` when it worked.
    let save: @MainActor (String) -> OSStatus
    /// False only while the Keychain can't be read at all, when nothing may be concluded from an empty answer.
    let isReadable: @MainActor () -> Bool

    public init(read: @escaping @MainActor () -> String?, save: @escaping @MainActor (String) -> OSStatus,
                isReadable: @escaping @MainActor () -> Bool) {
        self.read = read
        self.save = save
        self.isReadable = isReadable
    }

    @MainActor static let app = APIKeyPlace(
        read: { Keychain.get(account: "apiKey") },
        save: { Keychain.set($0, account: "apiKey", accessible: kSecAttrAccessibleAfterFirstUnlock) },
        isReadable: { ServerSettings.protectedDataAvailable() })
}

public enum Keychain {
    private static let service = "IndigoHome"

    /// For items that identify this one device or only make sense on it (the People device ID, the Face ID
    /// flags): never in a backup, so a restored or cloned device doesn't carry them (review L1).
    public static let thisDeviceOnly = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    public static func get(account: String) -> String? {
        if let value = read(baseQuery(account)) { return value }
        #if os(macOS)
        // Items saved by Mac builds before the data protection keychain was used (review L3) are in the
        // old file keychain: read once and moved.
        var legacy = baseQuery(account)
        legacy.removeValue(forKey: kSecUseDataProtectionKeychain as String)
        if let value = read(legacy) {
            if set(value, account: account) == errSecSuccess { SecItemDelete(legacy as CFDictionary) }
            return value
        }
        #endif
        return nil
    }

    /// True when the keychain refuses to read the item because the device hasn't been unlocked since it
    /// started (`errSecInteractionNotAllowed`): protected data isn't available yet.
    public static func isLocked(account: String) -> Bool {
        var query = baseQuery(account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecInteractionNotAllowed
    }

    private static func read(_ base: [String: Any]) -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves (or, for an empty value, removes) an item: updated in place when it exists, added when it
    /// doesn't, so a failure never loses the value already kept (review L2). Returns the keychain's status;
    /// `errSecSuccess` when it worked.
    @discardableResult
    public static func set(_ value: String, account: String,
                           accessible: CFString = kSecAttrAccessibleAfterFirstUnlock) -> OSStatus {
        let query = baseQuery(account)
        guard !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecItemNotFound ? errSecSuccess : status
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: accessible,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attributes) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status != errSecSuccess {
            print("Keychain: couldn\u{2019}t save \u{201C}\(account)\u{201D} (status \(status))")
        }
        return status
    }

    /// The accounts of this service whose names start with `prefix`.
    public static func accounts(prefix: String) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.filter { $0.hasPrefix(prefix) }
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // The keychain iOS uses; on the Mac, the same one instead of the old file keychain (review L3).
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}
