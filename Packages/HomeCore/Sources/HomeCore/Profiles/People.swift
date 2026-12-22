import SwiftUI
import Observation

/// The household's Profiles and Devices, the admin session, and this person's Device Config on this
/// device (`Docs/Developer/People-API.md`; owner's design "Profiles and Device Configs", 17 November 2026).
///
/// - The plugin holds the only copy of Profiles and Devices; an admin changes them, inside an admin
///   session the plugin grants for the admin PIN. It ends after 10 minutes without use, and 2 hours after
///   the unlock whatever happens; while the app is in active use it says "still here" every 30 seconds. Edits show at once here and are sent a moment
///   later (`people_save`, with the version they were based on; a clash asks Keep Mine / Use Theirs).
/// - Without the plugin there are no Profiles and everything shows, as before (owner agreed).
/// - In the demo house all of it is a stand-in kept in memory (admin PIN 1234), and nothing is sent.
/// - Fresh start (owner, 17 November 2026): the old profiles are not read; the list starts empty.
///
/// Which Profile is active is each device's own choice; the sidebar, tabs and dashboards come from that
/// Profile's Device Config on this device, falling back to the Profile's starting layout.
/// What a PIN sheet does once its PIN is accepted and before the unlock changes anything: it closes itself and waits
/// until it has gone. The unlock can take away the view that showed the sheet ("Unlock to Manage" is shown only while
/// there is no admin session); on the Mac a sheet left without it stayed open with a Cancel that did nothing (owner,
/// build 88, 17 December 2026).
public typealias UnlockStep = @MainActor () async -> Void

@MainActor
@Observable
public final class ProfileStore {
    // MARK: State

    private var allProfiles: [Profile] = []
    public private(set) var devices: [InstalledDevice] = []
    public private(set) var version = 0
    public private(set) var adminPinSet = false
    /// A copy has been read (from the plugin, the cache or the demo house).
    public private(set) var heard = false
    /// The Profile this device chose; see `active` (a kiosk's lock wins).
    private var chosenID: UUID?
    /// The last thing that went wrong with Profiles or Devices, in words.
    public var problem: String?
    /// Someone else saved Profiles or Devices first: their copy, for Keep Mine / Use Theirs.
    public var conflict: PeopleCopy?

    public private(set) var adminToken: String?
    /// When the admin session ends if nothing more is done (the plugin's idle limit, moved on by use).
    public private(set) var adminExpires: Date?
    /// When it ends whatever happens: 2 hours after the unlock (nil from an older plugin, whose sessions
    /// last 10 minutes from the unlock).
    public private(set) var adminEnds: Date?
    /// Whether the app is on screen in any window; renewals stop when it isn't. Each window's shell reports
    /// its own scene (`sceneChanged`), so one window going to the background doesn't stop renewals while
    /// another is in use (round-2 review, threading L4). True until any scene has reported.
    public var appActive: Bool { !scenesReported || !activeScenes.isEmpty }
    @ObservationIgnored private var activeScenes: Set<String> = []
    @ObservationIgnored private var scenesReported = false

    /// A window's scene became active or stopped being active (or the window went away: `active` false).
    public func sceneChanged(_ id: String, active: Bool) {
        scenesReported = true
        if active { activeScenes.insert(id) } else { activeScenes.remove(id) }
    }
    /// The last touch anywhere in the app (the shell reports them); renewals stop after a few quiet minutes.
    @ObservationIgnored public private(set) var lastActivity = Date()
    /// The Profile the admin session acts as, as the plugin proved it (its PIN typed on this device, or no
    /// PIN). The session is the Owner's when this is the Owner.
    public private(set) var adminProfileID: UUID?

    /// The Owner (`Docs/Developer/People-API.md`): the one admin Profile that alone may make or remove
    /// admins, change another admin Profile's PIN, remove an admin Profile, hand Owner on, and start People
    /// over. nil while there are no admin Profiles.
    public private(set) var ownerID: UUID?
    /// The plugin keeps an Owner; with an older plugin nothing is Owner-only.
    public private(set) var hasOwnerRules = false

    /// The active Profile's Device Config on this device (nil: none yet, the starting layout applies).
    public private(set) var config: DeviceConfig?
    /// The plugin refused a change to it (items not approved), in its own words.
    public var configProblem: String?
    /// Someone saved this Device Config from elsewhere first.
    public var configConflict: DeviceConfig?

    public let deviceID: UUID
    public let demo: Bool

    @ObservationIgnored private let plugin: CompanionPlugin
    @ObservationIgnored private let settings: ServerSettings
    @ObservationIgnored private var pendingPins: [UUID: String?] = [:]
    /// Owner handed on to this Profile, sent with the next save.
    @ObservationIgnored private var pendingOwner: UUID?
    /// Proofs from Profile PINs typed here (memory only; the plugin's last 10 minutes from the last use).
    @ObservationIgnored private var proofs: [UUID: String] = [:]
    /// The Device Config wasn't saved because the Profile's PIN has to be typed again.
    public private(set) var configNeedsPIN = false
    @ObservationIgnored private var peopleDirty = false
    @ObservationIgnored private var edits = 0
    /// The wait before sending a change (cancelled by the next change).
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    /// The send that wait started, while it is under way: a newer change never cancels it (scrub D2).
    @ObservationIgnored private var pushRunning: Task<Void, Never>?
    /// Another push was asked for while `pushRunning` was under way: it runs once more when it comes back.
    @ObservationIgnored private var pushAgain = false
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var renewTask: Task<Void, Never>?
    /// The plugin's idle limit for admin sessions.
    @ObservationIgnored private var adminIdle: TimeInterval = 600
    /// The permission names the plugin knows (nil: an older plugin, which knows the first fourteen).
    @ObservationIgnored private var knownPermissions: [String]?
    @ObservationIgnored private var savedConfig: DeviceConfig?
    /// The wait before a My Setup change is sent, and the send on the network (round 5, correctness L4).
    @ObservationIgnored private var configDebounce: Task<Void, Never>?
    @ObservationIgnored private var configPush: Task<Void, Never>?
    // The demo house's stand-in for the plugin.
    @ObservationIgnored private var demoAdminPIN: String?
    @ObservationIgnored private var demoPins: [UUID: String] = [:]
    @ObservationIgnored private var demoConfigs: [UUID: DeviceConfig] = [:]
    @ObservationIgnored private var wrongTries = 0
    @ObservationIgnored private var pausedUntil: Date?

    public init(plugin: CompanionPlugin, settings: ServerSettings, demo: Bool) {
        self.plugin = plugin
        self.settings = settings
        self.demo = demo
        deviceID = DeviceIdentity.id
        if !demo { BiometricPIN.migrateFlagsOnce() }
        chosenID = UserDefaults.standard.string(forKey: Self.activeKey(demo)).flatMap(UUID.init(uuidString:))
        if !demo, let data = try? Data(contentsOf: Self.cacheURL), let copy = try? JSONDecoder().decode(PeopleCopy.self, from: data) {
            take(copy, write: false)
        }
        // The Profile in use now (a kiosk's lock from the copy kept here, else the one chosen): its saved
        // setup, not the chosen one's, so a kiosk launching before the plugin answers shows its own.
        followedID = activeID
        if !demo, let id = followedID { config = Self.cachedConfig(id) }
        savedConfig = config
        PermissionGate.store = self
        plugin.requester = { [weak self] in self?.requesterFields ?? [:] }
    }

    /// Who is asking, sent with every change the plugin may check against Profile permissions: this
    /// device, the Profile in use with its proof (a Profile with a PIN), and the admin session if one is
    /// running (which the plugin allows everything).
    public var requesterFields: [String: Any] {
        var fields: [String: Any] = ["device": deviceID.uuidString]
        if let id = activeID {
            fields["profile"] = id.uuidString
            if let proof = proofs[id] { fields["proof"] = proof }
        }
        if let adminToken { fields["token"] = adminToken }
        return fields
    }

    /// Whether the PIN of this Profile has been typed here and the plugin hasn't refused what came of it since.
    public func hasProof(_ id: UUID) -> Bool { proofs[id] != nil }

    /// The plugin asked for this Profile's PIN again: what was kept from the last time is no good any more.
    public func proofRefused(_ id: UUID) { proofs[id] = nil }

    // MARK: What the rest of the app reads

    /// Whether Profiles exist here at all: in the demo house, with the plugin, or (before Indigo has sent
    /// its variables) from the copy kept since last time, so a kiosk doesn't show everything at launch.
    public var available: Bool {
        if demo || pluginHasPeople { return true }
        return heard && plugin.indigo.variables.isEmpty
    }

    /// The plugin is there and keeps People (0.10.0 and later publish a `people` version). An older
    /// plugin has none, so everything shows.
    public var pluginHasPeople: Bool {
        guard let status = plugin.status else { return false }
        if status.versions["people"] != nil { return true }
        // Also by version number, for a plugin that hasn't published a `people` version yet.
        let parts = status.plugin.split(separator: ".").compactMap { Int($0) }
        return parts.count >= 2 && (parts[0] > 0 || parts[1] >= 10)
    }

    /// Every Profile, in the admin's order (none without the plugin).
    public var profiles: [Profile] { available ? allProfiles : [] }

    /// This install, as the plugin knows it.
    public var thisDevice: InstalledDevice? { available ? devices.first { $0.id == deviceID } : nil }

    /// Set up by an admin. A new install isn't, and shows everything (owner: keep installing simple).
    public var isSetUp: Bool { thisDevice?.setUp ?? false }

    /// The Profiles this device may switch to: on a device nobody has set up, every one (a Profile with a
    /// PIN asks for it); once set up, the admin's list for it.
    public var usable: [Profile] {
        guard let device = thisDevice, device.setUp, let only = device.profiles else { return profiles }
        return profiles.filter { only.contains($0.id) }
    }

    /// What the switcher offers: the Profiles this device may switch to, but none while switching isn't
    /// allowed here (a kiosk outside an admin session, or a profile without "Switch profiles").
    public var offered: [Profile] { canSwitch ? usable : [] }

    /// A kiosk's Profile: switching is locked to it. While Profiles aren't `available` (the plugin's status
    /// variable is missing from what Indigo sends, or the plugin is stopped) the lock comes from the last
    /// copy kept on this device, so a kiosk doesn't open up when the variable goes (round 3, security L4).
    public var lockedProfile: Profile? {
        if available {
            guard let device = thisDevice, device.setUp, let id = device.lockedTo else { return nil }
            return profiles.first { $0.id == id }
        }
        guard !demo, let device = devices.first(where: { $0.id == deviceID }), device.setUp,
              let id = device.lockedTo else { return nil }
        return allProfiles.first { $0.id == id }
    }

    /// Whether this device's address, Reflector, key and route may be changed here, and Connect used
    /// (`ConnectionAuthority`). Never from inside the demo house, whose people are made up (round 3,
    /// security H1). Where no admin can exist now, permissions count as off for this (round 3, correctness
    /// M3): "now" means connected to Indigo at this moment, with the plugin answering with People and an
    /// admin PIN set, not just the copy kept from last time or the plugin's status variable still in memory
    /// from before the connection dropped or the key was refused (round 4, correctness M2; round 5,
    /// correctness M1). Unlocking needs the plugin, so a device that is offline could otherwise never fix
    /// its own connection. A kiosk's lock still comes from the kept copy. Safe because the key only goes
    /// where it was typed for. The protections are `mayChangeProtection`.
    public var mayChangeConnection: Bool {
        guard !demo else { return false }
        return ConnectionAuthority.mayChange(isAdmin: isAdmin, kiosk: lockedProfile != nil,
                                             permissionsOn: settings.useProfilePermissions,
                                             adminPossible: adminPossibleNow)
    }

    /// An admin could unlock right now: connected, the plugin answering with People, an admin PIN set.
    public var adminPossibleNow: Bool { plugin.indigo.isConnected && pluginHasPeople && adminPinSet }

    /// Someone could unlock as admin, or make the admin PIN, right now: connected and the plugin answering
    /// with People. With no admin PIN in that house, "Create the Admin PIN" is the way out for a device
    /// that remembers having had an admin elsewhere (round 7, correctness L3).
    public var adminReachableNow: Bool { !demo && plugin.indigo.isConnected && pluginHasPeople }

    /// Connected to Indigo now (outside the demo house), for wording what is waiting on what.
    public var connectedNow: Bool { !demo && plugin.indigo.isConnected }

    /// Whether "Try the coming profile rules" may be switched, a certificate trusted or forgotten, or the
    /// demo house entered here (round 5, security M1): an admin, or a device that isn't a kiosk where
    /// profile permissions are off, or where the People copy kept on this device shows no admin PIN (no
    /// admin can ever unlock). Unlike `mayChangeConnection`, being offline or having the key refused opens
    /// nothing here: these decide what reaches the device, not where the key goes. A stuck device uses
    /// Reset This Device's Connection. Never from inside the demo house.
    ///
    /// Round 6 (security L1): "this device had an admin" (`hadAdmin`) counts as an admin PIN too, across
    /// Reset This Device's Connection and connection changes, until the house it was seen in sends People
    /// without one. Otherwise Reset (open to anyone) or pointing the address at another server emptied the
    /// copy and opened all of these.
    public var mayChangeProtection: Bool {
        guard !demo else { return false }
        return ConnectionAuthority.mayChange(isAdmin: isAdmin, kiosk: lockedProfile != nil,
                                             permissionsOn: settings.useProfilePermissions,
                                             adminPossible: adminPinSet || hadAdmin)
    }

    /// Whether Features in Testing (Settings › Testing) shows here and may be changed: an unlocked admin, and
    /// stricter than `mayChangeProtection` about everyone else, because profile permissions being off isn't
    /// enough: where an admin PIN exists (or this device had an admin), only unlocking opens it. With no admin
    /// PIN at all it is as for the permissions switch: any device that isn't a kiosk. Never inside the demo
    /// house. Where it isn't known whether there is an admin PIN it stays shut: before this device has ever
    /// had the house's People, unless it is connected and Indigo's variables show no plugin that keeps them.
    public var mayChangeTestingFeatures: Bool {
        guard !demo else { return false }
        if isAdmin { return true }
        let noPeopleHere = plugin.indigo.isConnected && !plugin.indigo.variables.isEmpty && !pluginHasPeople
        guard !adminPinSet, !hadAdmin, heard || noPeopleHere else { return false }
        return mayChangeProtection
    }

    /// Where an admin PIN typed now would go: the host of the Indigo Mac (or Reflector) this device is
    /// connected to, shown on the PIN sheet (round 6, security L1), with "(unencrypted)" when it goes over
    /// plain http (round 7). Nil offline, without a usable web address, and in the demo house.
    public var adminPINGoesTo: String? {
        guard !demo, plugin.indigo.isConnected, let base = plugin.indigo.webBase,
              let host = ConnectionRule.hostOf(base) else { return nil }
        return base.scheme == "http" ? "\(host) (unencrypted)" : host
    }

    // MARK: This device had an admin (round 6, security L1)

    static let hadAdminKey = "peopleHadAdminAt"

    /// A People copy with an admin PIN has been seen on this device (or an admin PIN was made here), and
    /// the house it came from hasn't since sent People without one. Kept in this device's UserDefaults;
    /// Reset This Device's Connection leaves it. Never in the demo house.
    public private(set) var hadAdmin: Bool = UserDefaults.standard.array(forKey: ProfileStore.hadAdminKey) != nil

    /// The places (home host, Reflector host) the key is bound to now. Only for a copy whose source isn't
    /// known (in tests).
    private var placesNow: [String] {
        var places: [String] = []
        if let host = settings.keyBinding?.localHost { places.append(host) }
        if let host = settings.keyBinding?.vpnHost, !places.contains(host) { places.append(host) }
        if let name = settings.keyBinding?.reflector { places.append(KeyBinding.reflectorHost(name)) }
        return places
    }

    /// Notes what a People copy says about an admin. With an admin PIN: remembered, with the host it came
    /// from (`source`). Without one, read live from the plugin: forgotten only when it came from a host the
    /// admin was seen at (any host, when none was known), so another server's People can't clear it.
    /// Round 7 (security L1): the host People actually came from, not every place the key is bound to,
    /// or a made-up home address beside the real Reflector name counted as the house the admin was seen in.
    private func noteAdmin(in copy: PeopleCopy, live: Bool, source: String?) {
        guard !demo else { return }
        let defaults = UserDefaults.standard
        let seen = defaults.array(forKey: Self.hadAdminKey) as? [String]
        if copy.adminPinSet {
            var places = seen ?? []
            if let source, !places.contains(source) { places.append(source) }
            defaults.set(places, forKey: Self.hadAdminKey)
            hadAdmin = true
        } else if live, let seen, let source, seen.isEmpty || seen.contains(source) {
            defaults.removeObject(forKey: Self.hadAdminKey)
            hadAdmin = false
        }
    }

    /// The host requests to the plugin go to now (what `CompanionPlugin.request` reads before sending).
    private var requestHost: String? { plugin.indigo.webBase.flatMap { ConnectionRule.hostOf($0) } }

    /// For tests: forgets "this device had an admin".
    func forgetHadAdminForTests() {
        UserDefaults.standard.removeObject(forKey: Self.hadAdminKey)
        hadAdmin = false
    }

    /// "Reset This Device's Connection" (round 4, security M2): the People copy kept here, the admin
    /// session, Profile proofs and PINs kept for Face ID are forgotten, so nothing of the old house is left
    /// to lock or unlock this device. Its People device ID stays, so a kiosk connected to the same house
    /// again is still a kiosk.
    public func resetForNewConnection() {
        guard !demo else { return }
        // Ended first, while the key is still there to send the plugin's admin_lock with (round 5,
        // security L4); `DeviceReset` calls this before the settings erase the key.
        endAdminSession()
        proofs = [:]
        pendingPins = [:]
        pendingOwner = nil
        peopleDirty = false
        pushTask?.cancel()
        pushRunning?.cancel()
        pushRunning = nil
        pushAgain = false
        configDebounce?.cancel()
        configPush?.cancel()
        allProfiles = []
        devices = []
        version = 0
        adminPinSet = false
        heard = false
        conflict = nil
        problem = nil
        ownerID = nil
        hasOwnerRules = false
        enforcePermissions = false
        pendingEnforce = nil
        config = nil
        savedConfig = nil
        followedID = nil
        configProblem = nil
        configConflict = nil
        configNeedsPIN = false
        configPending = false
        saidHello = false
        chosenID = nil
        UserDefaults.standard.removeObject(forKey: Self.activeKey(demo))
        BiometricPIN.forgetAll()
        try? FileManager.default.removeItem(at: Self.folder)
    }

    /// The Profile in use: a kiosk's lock, else the one chosen here while this device may still use it (an
    /// admin can take a Profile off a device's list after it was chosen).
    public var active: Profile? {
        if let locked = lockedProfile { return locked }
        return usable.first { $0.id == chosenID }
    }

    public var activeID: UUID? { active?.id }

    public var isAdmin: Bool { adminToken != nil }

    /// The Owner's Profile, when there is one.
    public var owner: Profile? { hasOwnerRules ? profiles.first { $0.id == ownerID } : nil }

    /// Whether this admin session may do the Owner-only things: it acts as the Owner, or the plugin has no
    /// Owner (an older plugin, or no admin Profiles yet, when any admin may make the first one).
    /// The Owner's Profile must have a PIN for this (the plugin's rule, 18 November 2026): without one,
    /// anyone with the admin PIN could act as the Owner by naming it.
    public var isOwnerSession: Bool {
        guard isAdmin else { return false }
        guard hasOwnerRules, let ownerID else { return true }
        return adminProfileID == ownerID && owner?.hasPin == true
    }

    /// The session acts as the Owner, but the Owner's Profile has no PIN, so Owner-only changes are refused.
    public var ownerNeedsPin: Bool {
        guard isAdmin, hasOwnerRules, let ownerID, adminProfileID == ownerID else { return false }
        return owner?.hasPin != true
    }

    /// The plugin's Indigo menu item that chooses the Owner, and gives an Owner without a PIN its PIN.
    public static let chooseOwnerMenu = "Plugins \u{203A} House Touch \u{203A} Choose House Touch Owner\u{2026}"

    /// What the plugin says when the Owner's Profile has no PIN. Since the round-3 review (L1) it is
    /// given one only on the Indigo Mac: an admin session acts as a PIN-less Owner just by naming it.
    public static let ownerNeedsPinNote = "The Owner\u{2019}s profile has no PIN, so Owner-only changes are refused. On the Indigo Mac, choose \(chooseOwnerMenu) to give it one."

    /// One line under a control only the Owner may use.
    public var ownerOnlyNote: String {
        ownerNeedsPin ? Self.ownerNeedsPinNote : "Only the Owner (\(owner?.name ?? "the Owner")) can do this."
    }

    /// Whether this session may change a Profile's name, icon, plan items, approved items and starting
    /// layouts: anyone's but the Owner's, which only the Owner may change. A session acting as an Owner
    /// without a PIN may open it (the plugin refuses its changes, and its PIN is given on the Indigo Mac).
    public func mayEditRecord(of profile: Profile) -> Bool {
        !hasOwnerRules || profile.id != ownerID || (isAdmin && adminProfileID == ownerID)
    }

    /// Changing the shared admin PIN is the Owner's (with no Owner yet, any admin's).
    public var mayChangeAdminPIN: Bool { isOwnerSession }

    /// A new admin PIN has at least this many digits; one set earlier with 4 or 5 still unlocks.
    public static let adminPINMinimum = 6
    public static let adminPINTooShort = "Admin PINs need 6 digits."

    /// The household's choice that the Indigo Mac checks Profile permissions on every change sent to it,
    /// whatever each device's own "Use profile permissions" says. Changed by an admin.
    public private(set) var enforcePermissions = false
    @ObservationIgnored private var pendingEnforce: Bool?

    /// Turns the Indigo Mac's checking on or off (admin; sent with the next save).
    public func setEnforcePermissions(_ on: Bool) {
        guard isAdmin, on != enforcePermissions else { return }
        enforcePermissions = on
        pendingEnforce = on
        changed()
    }

    /// Whether the switcher can be used: not a kiosk, and (with permissions on) a Profile allowed to.
    public var canSwitch: Bool {
        // Not on a locked device, even for an admin: the lock stays the Profile in use, so a pick would
        // only flash another Profile's setup and then fall back while the person thought they were editing
        // the one they picked (18 November 2026). The lock is changed under People, this device.
        if lockedProfile != nil { return false }
        guard settings.useProfilePermissions, !isAdmin, let active else { return true }
        return active.grants(.switchProfiles)
    }

    /// "Everything (no profile)" is offered on a device nobody has set up, and to an admin; never where
    /// switching isn't allowed.
    public var offersEverything: Bool { canSwitch && (!isSetUp || isAdmin) }

    /// What the profile in use grants (everything with no profile, an admin Profile, or an admin session).
    public func grants(_ permission: Permission) -> Bool {
        guard !isAdmin, let active else { return true }
        return active.grants(permission)
    }

    /// Whether approval limits what shows: only with permissions on (alpha), outside an admin session.
    private var limitsToApproved: Bool { settings.useProfilePermissions && !isAdmin }

    /// What to show on a window of this size: the Device Config's, else the Profile's starting layout,
    /// else everything.
    public func layout(_ size: SizeClass) -> ProfileLayout {
        guard let active else { return ProfileLayout() }
        return myLayout(size, for: active)
    }

    /// A Profile's setup first, the same on every device; then, only where someone chose it, this device's
    /// own setup under that Profile (owner, 26 November 2026: "if I'm editing in a profile, then it only
    /// updates that profile"; "dashboards were per profile, then optionally per device under that
    /// profile"). Before, every edit quietly made this device's own copy of the Profile's setup, so hiding
    /// something in Robin's profile on one iPad left her other devices showing it.
    private func myLayout(_ size: SizeClass, for profile: Profile) -> ProfileLayout {
        if let config, config.profile == profile.id, config.ownSetup, let mine = config.layouts[size.apiKey] { return mine }
        return profile.layout(size)
    }

    /// This device has its own setup for the Profile in use (My Setup's switch).
    public var usesOwnSetup: Bool {
        guard let active, let config, config.profile == active.id else { return false }
        return config.ownSetup
    }

    /// Gives this device its own setup for the Profile in use, starting as a copy of the Profile's, or
    /// (off) goes back to the Profile's, dropping this device's.
    public func setOwnSetup(_ on: Bool) {
        guard let active else { return }
        changeConfig { config in
            config.ownSetup = on
            config.layouts = [:]
            if on { for size in SizeClass.allCases { config.layouts[size.apiKey] = active.layout(size) } }
        }
    }

    /// The sidebar's usual order (polish batch 2).
    public static let standardOrder: [AppSection] = [.alerts, .dashboards, .plans, .rooms, .av, .browse]

    /// The sidebar's sections in order: the profile's for this size, else this device's own, else the
    /// usual one. Sections missing from a saved order (a newer kind) go at the end.
    public func sidebarOrder(_ size: SizeClass) -> [AppSection] {
        let saved = layout(size).order ?? deviceOrder
        let known = (saved ?? []).filter { Self.standardOrder.contains($0) }
        guard !known.isEmpty else { return Self.standardOrder }
        var seen = Set<AppSection>(), result: [AppSection] = []
        for section in known where seen.insert(section).inserted { result.append(section) }
        return result + Self.standardOrder.filter { !seen.contains($0) }
    }

    /// Saves a new order: into this person's Device Config, or this device's own with no profile.
    public func setSidebarOrder(_ order: [AppSection], for size: SizeClass) {
        let value = order == Self.standardOrder ? nil : order
        if active != nil {
            // The same order on every size of screen: one profile, one sidebar.
            changeEveryLayout { $0.order = value }
        } else {
            deviceOrder = value
        }
    }

    private var deviceOrderKey: String { demo ? "sidebarOrderDemo" : "sidebarOrder" }
    /// This device's own order, used when no profile is active.
    private var deviceOrder: [AppSection]? {
        get {
            _ = orderEdits
            return UserDefaults.standard.stringArray(forKey: deviceOrderKey)?.compactMap(AppSection.init(rawValue:))
        }
        set {
            UserDefaults.standard.set(newValue?.map(\.rawValue), forKey: deviceOrderKey)
            orderEdits += 1
        }
    }
    private var orderEdits = 0

    /// Whether Edit Sidebar has hidden an item on this size: the person's choice (Device Config, else the
    /// profile's starting layout), or this device's own when no profile is in use.
    public func hides(_ item: String, on size: SizeClass) -> Bool {
        if active != nil { return layout(size).hiddenItems?.contains(item) ?? false }
        _ = itemEdits
        return HiddenSections.shared.hides(item)
    }

    /// Hides or shows sidebar items (Edit Sidebar's tick boxes and Select All / None).
    public func setHidden(_ keys: [String], hidden: Bool, on size: SizeClass) {
        guard active != nil else {
            HiddenSections.shared.set(keys, hidden: hidden)
            itemEdits += 1
            return
        }
        // Hidden on every size of screen, so it is hidden for this profile on every device (a phone, an
        // iPad mini and a 13-inch iPad are different sizes).
        changeEveryLayout { layout in
            var items = Set(layout.hiddenItems ?? [])
            if hidden { items.formUnion(keys) } else { items.subtract(keys) }
            layout.hiddenItems = items.isEmpty ? nil : items.sorted()
        }
    }
    private var itemEdits = 0

    // MARK: Grouping and Visible / Transient / Hidden (owner, 27 November 2026)

    /// The new sidebar choices with no profile in use: this device's own, kept as a ProfileLayout.
    private var deviceSidebarKey: String { demo ? "deviceSidebarLayoutDemo" : "deviceSidebarLayout" }
    private var deviceSidebar: ProfileLayout {
        get {
            _ = itemEdits
            guard let data = UserDefaults.standard.data(forKey: deviceSidebarKey) else { return ProfileLayout() }
            // Asked several times for every sidebar row, so it is read again only when it has changed.
            if let read = readDeviceSidebar, read.data == data { return read.layout }
            let layout = (try? JSONDecoder().decode(ProfileLayout.self, from: data)) ?? ProfileLayout()
            readDeviceSidebar = (data, layout)
            return layout
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: deviceSidebarKey)
            itemEdits += 1
        }
    }

    @ObservationIgnored private var readDeviceSidebar: (data: Data, layout: ProfileLayout)?

    /// Where the sidebar's grouping, transient items and freeform order are read from.
    private func sidebarLayout(_ size: SizeClass) -> ProfileLayout {
        active != nil ? layout(size) : deviceSidebar
    }

    /// Changes them: the Profile's (every size of screen), or this device's own with no profile.
    private func changeSidebar(_ body: (inout ProfileLayout) -> Void) {
        if active != nil { changeEveryLayout(body) } else { var layout = deviceSidebar; body(&layout); deviceSidebar = layout }
    }

    public func grouping(_ size: SizeClass) -> SidebarGrouping {
        sidebarLayout(size).grouping.flatMap(SidebarGrouping.init(rawValue:)) ?? .category
    }

    public func setGrouping(_ grouping: SidebarGrouping) {
        changeSidebar { $0.grouping = grouping == .category ? nil : grouping.rawValue }
    }

    /// The tag type heading the groups by tags; empty is every tag.
    public func groupTagType(_ size: SizeClass) -> String { sidebarLayout(size).groupTagType ?? "" }

    public func setGroupTagType(_ type: String) {
        changeSidebar { $0.groupTagType = type.isEmpty ? nil : type }
    }

    public func freeOrder(_ size: SizeClass) -> [String] { sidebarLayout(size).freeOrder ?? [] }

    public func setFreeOrder(_ order: [String]) {
        changeSidebar { $0.freeOrder = order.isEmpty ? nil : order }
    }

    /// How a smart dashboard's devices are ordered for the person in use (or this device, with no profile).
    public func smartArrangement(_ id: String, on size: SizeClass) -> SmartArrangement {
        sidebarLayout(size).smartArrangements?[id] ?? SmartArrangement()
    }

    public func setSmartArrangement(_ arrangement: SmartArrangement, for id: String) {
        changeSidebar { layout in
            var all = layout.smartArrangements ?? [:]
            var arrangement = arrangement
            // A freeform layout in a newer format than this build knows is never replaced from here.
            if let old = all[id], old.layoutIsNewer { arrangement.layout = old.layout }
            all[id] = arrangement == SmartArrangement() ? nil : arrangement
            layout.smartArrangements = all.isEmpty ? nil : all
        }
    }

    public func visibility(_ item: String, on size: SizeClass) -> SidebarVisibility {
        if hides(item, on: size) { return .hidden }
        return sidebarLayout(size).transientItems?.contains(item) == true ? .transient : .visible
    }

    /// Whether any item is transient (the sidebar's "…" shows only then).
    public func hasTransient(_ size: SizeClass) -> Bool { !(sidebarLayout(size).transientItems ?? []).isEmpty }

    /// Sets items Visible, Transient or Hidden.
    public func setVisibility(_ keys: [String], _ visibility: SidebarVisibility, on size: SizeClass) {
        setHidden(keys, hidden: visibility == .hidden, on: size)
        changeSidebar { layout in
            var items = Set(layout.transientItems ?? [])
            if visibility == .transient { items.formUnion(keys) } else { items.subtract(keys) }
            layout.transientItems = items.isEmpty ? nil : items.sorted()
        }
    }

    /// Before 18 November 2026 Edit Sidebar's hiding was kept on the device for everyone, and until
    /// 26 November 2026 each device kept its own setup for each Profile. The first time a Profile is used
    /// here with this build, a Profile that has hidden nothing yet takes this device's setup (its Device
    /// Config's layouts, else what this device hid for everyone), so what was hidden doesn't all come back.
    private func adoptDeviceSetup(_ profile: UUID, from config: DeviceConfig?) {
        let key = "profileSetupAdopted." + profile.uuidString
        guard !UserDefaults.standard.bool(forKey: key), let current = allProfiles.first(where: { $0.id == profile }) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard SizeClass.allCases.allSatisfy({ current.layout($0).hiddenItems == nil }) else { return }
        var changes: [String: ProfileLayout] = [:]
        if let layouts = config?.layouts, !layouts.isEmpty {
            changes = layouts
        } else if !HiddenSections.shared.allItems.isEmpty {
            for size in SizeClass.allCases {
                var layout = current.layout(size)
                layout.hiddenItems = HiddenSections.shared.allItems
                changes[size.apiKey] = layout
            }
        }
        guard !changes.isEmpty else { return }
        setProfileLayouts(profile, changes)
    }

    /// This device's own setup becomes the Profile's, for every device, and this device follows it again.
    public func makeStartingLayout(_ size: SizeClass) {
        guard let active, usesOwnSetup, let layouts = config?.layouts, !layouts.isEmpty else { return }
        setProfileLayouts(active.id, layouts)
        setOwnSetup(false)
    }

    public func shows(_ section: AppSection, on size: SizeClass) -> Bool {
        !HiddenSections.shared.contains(section) && !layout(size).hidden.contains(section)
    }

    /// The dashboards to list, filtered and ordered by the profile in use.
    public func visible(_ screens: [ScreenDocument], on size: SizeClass) -> [ScreenDocument] {
        // A dashboard is either common (everyone's) or kept to chosen profiles; that is the dashboard's
        // own setting. With permissions on, only approved ones; then the person's own list picks and orders.
        let active = active
        let allowed = screens.filter { screen in
            if let active, let only = screen.profiles, !only.contains(active.id) { return false }
            if let active, limitsToApproved, !active.approves(.dashboards, screen.id.uuidString) { return false }
            return true
        }
        guard let wanted = layout(size).dashboards else {
            // Every one, in the order set in Edit Sidebar where there is one; the rest after, as they come.
            guard let order = sidebarLayout(size).dashboardOrder, !order.isEmpty else { return allowed }
            let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            return allowed.enumerated().sorted { a, b in
                let ra = rank[a.element.id] ?? Int.max, rb = rank[b.element.id] ?? Int.max
                return ra != rb ? ra < rb : a.offset < b.offset
            }.map(\.element)
        }
        return wanted.compactMap { id in allowed.first { $0.id == id } }
    }

    /// Moves dashboards (or remotes) in the sidebar as a drag or Move Up / Move Down does: `shown` are the rows of one
    /// group on screen, `all` every dashboard and remote listed (`visible`), in their order. A Profile that picks its
    /// dashboards keeps its pick in the new order; otherwise the order is kept beside "every dashboard" (`dashboardOrder`).
    public func moveDashboards(_ shown: [UUID], from source: IndexSet, to destination: Int, all: [UUID]) {
        let whole = SidebarGroups.reordered(shown, from: source, to: destination, all: all)
        let rank = Dictionary(whole.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        // Each size keeps its own pick, put in the new order; those not listed now (kept from this person, or gone)
        // stay after the rest. Without a pick, the order is kept beside "every dashboard".
        changeSidebar { layout in
            if active != nil, let picked = layout.dashboards {
                layout.dashboards = picked.enumerated().sorted { a, b in
                    let ra = rank[a.element] ?? Int.max, rb = rank[b.element] ?? Int.max
                    return ra != rb ? ra < rb : a.offset < b.offset
                }.map(\.element)
            } else {
                layout.dashboardOrder = whole
            }
        }
    }

    /// Every dashboard the profile in use may see, in the order given: the dashboard's own "Who sees it"
    /// and, with permissions on, approval, as in `visible`, but not the person's own pick and order. For
    /// Find and Edit and for reopening a dashboard at launch, which must not reach one kept from them.
    public func allowedDashboards(_ screens: [ScreenDocument]) -> [ScreenDocument] {
        guard let active else { return screens }
        return screens.filter { screen in
            if let only = screen.profiles, !only.contains(active.id) { return false }
            if limitsToApproved, !active.approves(.dashboards, screen.id.uuidString) { return false }
            return true
        }
    }

    /// The remote the toolbar's remote button opens on this size.
    public func remote(_ size: SizeClass) -> UUID? { layout(size).remote }
    /// The A/V system the remote button opens on this size, if the profile chose one.
    public func remoteSystem(_ size: SizeClass) -> String? { layout(size).system }

    // MARK: Switching

    /// Whether switching to this Profile asks for its PIN first.
    public func needsPIN(_ id: UUID?) -> Bool {
        guard let id, id != activeID, !isAdmin, let profile = profiles.first(where: { $0.id == id }) else { return false }
        return profile.hasPin
    }

    /// Switches without asking (callers ask for a PIN first when `needsPIN`). On a locked device the
    /// choice is only remembered: the lock stays the Profile in use.
    public func activate(_ id: UUID?) {
        guard lockedProfile == nil || isAdmin else { return }
        chosenID = id
        UserDefaults.standard.set(id?.uuidString, forKey: Self.activeKey(demo))
        followActive()
    }

    /// The Profile whose Device Config `config` holds: the one in use when it was last followed.
    @ObservationIgnored private var followedID: UUID?

    /// Keeps "My Setup" on the Profile in use. `active` changes with the switcher, but also when a device is
    /// locked or unlocked here, when People arrive from another device, and when Profiles become available;
    /// each of those calls this (and AppShell does on any change of `activeID`), and so do `changeConfig`
    /// and `loadConfig`, so an edit never lands on the setup of a Profile no longer in use. Before
    /// 18 November 2026 only the switcher reloaded it: a device locked to Kitchen kept editing Jordan's
    /// setup, saved under Jordan (refused, and resent at every reconnect), and nothing changed on screen.
    public func followActive() {
        let now = activeID
        guard now != followedID else { return }
        followedID = now
        // A My Setup change still waiting to be saved belongs to the Profile being left: saved for it now,
        // and the waiting save can't land on the new one (round-2 review, correctness L6).
        var leftProblem: String?
        if let clash = configConflict, clash.profile != now {
            // A clash on the Profile being left can't be settled from the new one's My Setup: the change
            // made here is dropped, said, and that Profile's copy from the plugin is kept for later.
            configConflict = nil
            configDebounce?.cancel()
            configPush?.cancel()
            leftProblem = "The change to \(profileName(clash.profile))\u{2019}s setup wasn\u{2019}t saved: it was changed on another device at the same time."
            Task { [weak self] in await self?.refetchLeftConfig(clash.profile) }
        } else if let pending = config, pending.profile != now {
            configDebounce?.cancel()
            configPush?.cancel()
            // A change held for a PIN, or one whose save failed, goes too, so it isn't dropped without a
            // word (round-3 review, correctness L5): it is tried once more, and a refusal is said, naming
            // the Profile it was for.
            if configPending || configNeedsPIN || pending != savedConfig {
                let base = savedConfig?.version ?? 0
                Task { [weak self] in await self?.pushLeftConfig(pending, base: base) }
            }
        }
        if !demo, let person = active?.person { settings.owner = person }
        config = now.flatMap { demo ? demoConfigs[$0] : Self.cachedConfig($0) }
        savedConfig = config
        configProblem = leftProblem
        configNeedsPIN = false
        configPending = false
        Task { [weak self] in await self?.loadConfig() }
    }

    /// Checks a Profile's PIN with the plugin, then switches to it.
    /// Checks a Profile's PIN with the plugin, keeps the proof it gives, then switches to it. During an admin
    /// session the session acts as this Profile from now on (how the Owner proves who they are). Typed for
    /// the Profile already in use (its proof ran out), it saves the waiting Device Config instead.
    /// `before`: called once the PIN is accepted and before anything changes here (see `UnlockStep`).
    public func unlockProfile(_ id: UUID, pin: String, before: UnlockStep? = nil) async throws {
        try checkPause()
        if demo {
            if demoPins[id] != nil { guard demoPins[id] == pin else { throw wrong("That PIN isn\u{2019}t right.") } }
            await before?()
            proofs[id] = "demo-proof"
            if isAdmin { adminProfileID = id }
        } else {
            do {
                let unlocked = try await plugin.profileUnlock(profile: id, pin: pin, device: deviceID, token: adminToken)
                await before?()
                if let proof = unlocked.proof { proofs[id] = proof }
                if isAdmin, unlocked.owner != nil { adminProfileID = id }
                if isAdmin { noteAdminUse() }
            } catch PeopleError.wrongPIN(let message) {
                throw wrong(message)
            } catch PeopleError.refused(let message) {
                throw wrong(message, wrongPIN: false)
            }
        }
        wrongTries = 0
        // Kept for Face ID only when the person says yes in the PIN sheet afterwards (review M2).
        if id == activeID {
            if configNeedsPIN {
                configNeedsPIN = false
                configProblem = nil
                await pushConfig()
                await pushLayouts()
            }
        } else {
            activate(id)
        }
    }

    /// The Owner's Profile has no PIN: the admin session becomes the Owner's by naming it.
    public func actAsOwner() async {
        guard let owner, !owner.hasPin else { return }
        do { try await unlockProfile(owner.id, pin: "") } catch { problem = error.localizedDescription }
    }

    /// The Keychain account for a PIN kept for Face ID: admin, or one Profile; the demo house's apart.
    public func pinAccount(_ profile: UUID?) -> String {
        (demo ? "demo." : "") + (profile.map { "profile." + $0.uuidString } ?? "admin")
    }

    // MARK: Admin session

    /// First setup: makes the admin PIN (no session needed while none is set), then unlocks with it.
    public func createAdminPIN(_ pin: String, before: UnlockStep? = nil) async throws {
        guard pin.count >= Self.adminPINMinimum else { throw PeopleError.refused(Self.adminPINTooShort) }
        // Where the PIN goes, read before the request is sent (round 7, security L1).
        let source = requestHost
        if demo {
            demoAdminPIN = pin
        } else {
            try await plugin.adminSetPIN(pin, token: adminToken)
        }
        await before?()
        adminPinSet = true
        noteAdmin(in: PeopleCopy(version: version, adminPinSet: true, profiles: [], devices: []), live: true,
                  source: source)
        try await adminUnlock(pin: pin)
    }

    /// Changes the admin PIN; needs the session.
    public func changeAdminPIN(_ pin: String) async throws {
        guard let token = adminToken else { throw PeopleError.adminSessionNeeded("Unlock as admin first.") }
        guard pin.count >= Self.adminPINMinimum else { throw PeopleError.refused(Self.adminPINTooShort) }
        guard mayChangeAdminPIN else { throw PeopleError.refused(ownerOnlyNote) }
        if demo { demoAdminPIN = pin } else { try await plugin.adminSetPIN(pin, token: token) }
        if BiometricPIN.has(pinAccount(nil)) { BiometricPIN.store(pin, account: pinAccount(nil)) }
    }

    /// `before`: called once the PIN is accepted and before the session starts (see `UnlockStep`).
    public func adminUnlock(pin: String, before: UnlockStep? = nil) async throws {
        try checkPause()
        if demo {
            guard pin == demoAdminPIN else { throw wrong("That isn\u{2019}t the admin PIN.") }
            await before?()
            startSession(token: "demo-session", expires: Date().addingTimeInterval(600),
                         ends: Date().addingTimeInterval(2 * 3600), idle: 600, profile: demoProven(activeID))
        } else {
            do {
                // The Profile in use goes along, with its proof, so the session can act as it (the Owner).
                let session = try await plugin.adminUnlock(pin: pin, device: deviceID, profile: activeID,
                                                           proof: activeID.flatMap { proofs[$0] })
                await before?()
                startSession(token: session.token, expires: session.expires, ends: session.ends,
                             idle: session.idleSeconds ?? 600, profile: session.profile)
            } catch PeopleError.wrongPIN(let message) {
                throw wrong(message)
            } catch PeopleError.refused(let message) {
                throw wrong(message, wrongPIN: false)
            }
        }
        wrongTries = 0
        // Kept for Face ID only when the person says yes in the PIN sheet (review M2).
        if peopleDirty { await pushOnce() }
    }

    public func endAdminSession() {
        if let token = adminToken, !demo {
            // Built now, while the key is there (round 5, security L4), and sent without waiting.
            plugin.sendNow("admin_lock", body: ["token": token])
        }
        endSession()
    }

    /// Ends the admin session and waits (up to `timeout` seconds) for the plugin to hear it: for Reset This
    /// Device's Connection, which then erases the pins, the trust delegate's host and the key the request
    /// needs (round 6, correctness L1: sent without waiting, it usually went after them and failed).
    public func endAdminSessionWaiting(timeout: Double) async {
        guard let token = adminToken, !demo else {
            endSession()
            return
        }
        let request = plugin.prepare("admin_lock", body: ["token": token])
        endSession()
        if let request { await CompanionPlugin.send(request, timeout: timeout) }
    }

    /// The demo house's stand-in for the plugin's check: a Profile without a PIN, or one typed here.
    private func demoProven(_ id: UUID?) -> UUID? {
        guard let id else { return nil }
        return demoPins[id] == nil || proofs[id] != nil ? id : nil
    }

    private func startSession(token: String, expires: Date, ends: Date?, idle: TimeInterval, profile: UUID?) {
        adminToken = token
        adminExpires = expires
        adminEnds = ends
        adminIdle = idle
        adminProfileID = profile
        lastActivity = Date()
        // Ends here when the plugin's time is up; the time moves on with use, so it is looked at again.
        expiryTask?.cancel()
        expiryTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.adminToken == token, let end = self.adminExpires else { return }
                if end.timeIntervalSinceNow <= 0 { self.endSession(); return }
                try? await Task.sleep(for: .seconds(min(30, max(1, end.timeIntervalSinceNow))))
            }
        }
        // "Still here" every 30 seconds while the app is on screen and was touched in the last 3 minutes, so
        // setting up the house doesn't mean unlocking again and again. An older plugin (no `ends`) can't
        // renew, and its sessions end 10 minutes after the unlock as before.
        renewTask?.cancel()
        guard ends != nil else { return }
        renewTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.renewEvery))
                guard !Task.isCancelled, let self, self.adminToken == token else { return }
                guard self.appActive, Date().timeIntervalSince(self.lastActivity) < Self.activeWithin else { continue }
                await self.renewAdmin()
            }
        }
    }

    /// How often the app says "still here", and how recent a touch must be for it to.
    public static let renewEvery: TimeInterval = 30
    public static let activeWithin: TimeInterval = 3 * 60

    /// A touch anywhere in the app (throttled by the caller).
    public func noteActivity() { lastActivity = Date() }

    /// The plugin extends the session with each admin request: mirrored here so the time shown moves on.
    private func noteAdminUse() {
        guard adminToken != nil else { return }
        let next = Date().addingTimeInterval(adminIdle)
        adminExpires = adminEnds.map { min(next, $0) } ?? adminExpires
    }

    /// Renews the admin session now (the plugin's `admin_renew`).
    public func renewAdmin() async {
        guard let token = adminToken else { return }
        if demo {
            noteAdminUse()
            return
        }
        do {
            let renewed = try await plugin.adminRenew(token: token)
            guard adminToken == token else { return }
            adminExpires = renewed.expires
            if let ends = renewed.ends { adminEnds = ends }
        } catch PeopleError.adminSessionNeeded {
            if adminToken == token { endSession() }
        } catch {
            // Not reachable for a moment: the session runs on, and the next renewal tries again.
        }
    }

    /// Words for the time left: "Ends in 8 minutes if unused" and "At the latest at 3:45 PM".
    public func adminTimeLeft(at now: Date = Date()) -> (idle: String, latest: String?) {
        guard let end = adminExpires else { return ("", nil) }
        let minutes = max(0, Int((end.timeIntervalSince(now) / 60).rounded(.up)))
        let capped = adminEnds.map { end >= $0 } ?? true
        let idle: String
        if capped {
            idle = minutes <= 1 ? "Ends within a minute" : "Ends in \(minutes) minutes"
        } else {
            idle = minutes <= 1 ? "Ends within a minute if unused" : "Ends in \(minutes) minutes if unused"
        }
        let latest = adminEnds.map { "At the latest at \($0.formatted(date: .omitted, time: .shortened))" }
        return (idle, capped ? nil : latest)
    }

    private func endSession() {
        expiryTask?.cancel()
        renewTask?.cancel()
        adminToken = nil
        adminExpires = nil
        adminEnds = nil
        adminProfileID = nil
    }

    /// Five wrong PINs in a row pause tries for a minute (the plugin's rule; mirrored in the demo house).
    private func checkPause() throws {
        if let until = pausedUntil, until > Date() {
            throw PeopleError.paused("Too many wrong PINs. Try again in \(Int(until.timeIntervalSinceNow.rounded(.up))) seconds.")
        }
    }

    private func wrong(_ message: String, wrongPIN: Bool = true) -> PeopleError {
        wrongTries += 1
        if wrongTries >= 5 {
            wrongTries = 0
            pausedUntil = Date().addingTimeInterval(60)
            return .paused("Too many wrong PINs. Try again in a minute.")
        }
        let left = 5 - wrongTries
        guard wrongPIN else { return .refused(message) }
        return .wrongPIN(demo ? message + (left == 1 ? " 1 try left." : " \(left) tries left.") : message)
    }

    // MARK: Admin changes

    public func saveProfile(_ profile: Profile) {
        if let index = allProfiles.firstIndex(where: { $0.id == profile.id }) {
            allProfiles[index] = profile
        } else {
            allProfiles.append(profile)
        }
        // The first admin Profile becomes the Owner (the plugin does the same when it saves).
        if hasOwnerRules, ownerID == nil, let first = allProfiles.first(where: \.admin) { ownerID = first.id }
        if !demo, profile.id == activeID, let person = profile.person, person != settings.owner { settings.owner = person }
        changed()
    }

    public func deleteProfile(_ id: UUID) {
        allProfiles.removeAll { $0.id == id }
        for index in devices.indices {
            devices[index].profiles?.removeAll { $0 == id }
            if devices[index].lockedTo == id { devices[index].lockedTo = nil }
        }
        pendingPins[id] = nil
        proofs[id] = nil
        if chosenID == id { activate(nil) }
        followActive()
        changed()
    }

    public func moveProfiles(from source: IndexSet, to destination: Int) {
        allProfiles.move(fromOffsets: source, toOffset: destination)
        changed()
    }

    /// A new PIN for a Profile, or nil to remove it; sent once with the next save.
    public func setPIN(_ pin: String?, for id: UUID) {
        guard let index = allProfiles.firstIndex(where: { $0.id == id }) else { return }
        allProfiles[index].hasPin = pin != nil
        pendingPins[id] = .some(pin)
        proofs[id] = nil                         // the plugin ends a changed PIN's proofs
        // A PIN kept here for Face ID is the old one now, whether the PIN was removed or replaced (scrub B1).
        BiometricPIN.forget(pinAccount(id))
        changed()
    }

    /// Whether this session may change a Profile's PIN: anyone's but another admin's, which is the Owner's.
    public func mayChangePIN(of profile: Profile) -> Bool {
        isOwnerSession || !profile.admin || profile.id == adminProfileID
    }

    /// Hands Owner to another admin Profile (the Owner only); the old Owner stays an admin.
    public func makeOwner(_ id: UUID) {
        guard isOwnerSession, allProfiles.first(where: { $0.id == id })?.admin == true else { return }
        ownerID = id
        pendingOwner = id
        changed()
    }

    /// Starts People over (the Owner only): every Profile, PIN and Device Config goes, devices stay known
    /// but no longer set up, and the admin PIN and this session stay, so the new Profiles can be made now.
    public func startOver() async {
        guard isOwnerSession else { return }
        if demo {
            demoPins = [:]
            demoConfigs = [:]
            demoOtherConfigs = []
            version += 1
        } else {
            guard let token = adminToken else { return }
            do { try await plugin.peopleReset(token: token) } catch {
                problem = error.localizedDescription
                return
            }
        }
        allProfiles = []
        ownerID = nil
        pendingPins = [:]
        pendingOwner = nil
        proofs = [:]
        peopleDirty = false
        adminProfileID = nil
        for index in devices.indices {
            devices[index].profiles = nil
            devices[index].lockedTo = nil
            devices[index].setUp = false
        }
        activate(nil)
        if !demo { await refresh() }
    }

    public func saveDevice(_ device: InstalledDevice) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) { devices[index] = device } else { devices.append(device) }
        // Locking or unlocking this device, or changing what it may use, can change the Profile in use.
        followActive()
        changed()
    }

    /// Removes a person's Device Config from a device (admin only).
    public func deleteConfig(device: UUID, profile: UUID) async {
        if demo {
            if device == deviceID { demoConfigs[profile] = nil }
            demoOtherConfigs.removeAll { $0.device == device && $0.profile == profile }
        } else {
            guard let token = adminToken else { problem = "Unlock as admin to remove it."; return }
            do { try await plugin.configDelete(token: token, device: device, profile: profile) } catch {
                problem = error.localizedDescription
                return
            }
            noteAdminUse()
        }
        if device == deviceID, profile == activeID {
            config = nil
            savedConfig = nil
            Self.cache(nil, for: profile)
        }
    }

    /// The Device Configs that exist for one device: in the demo house a made-up list; with the plugin,
    /// one per Profile it may use that has one (the interface has no listing, so each is asked for).
    public func configs(on device: UUID) async -> [DeviceConfig] {
        if demo {
            var found = demoOtherConfigs.filter { $0.device == device }
            if device == deviceID { found += demoConfigs.values }
            return found
        }
        var found: [DeviceConfig] = []
        let candidates = devices.first { $0.id == device }?.profiles.map { ids in profiles.filter { ids.contains($0.id) } } ?? profiles
        for profile in candidates {
            if let config = try? await plugin.config(device: device, profile: profile.id), config.version > 0 { found.append(config) }
        }
        return found
    }

    @ObservationIgnored private var demoOtherConfigs: [DeviceConfig] = []

    private func changed() {
        edits += 1
        peopleDirty = true
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self else { return }
            // Only the wait is cancelled by a newer change, never a send already under way (scrub D2: the
            // plugin may have saved it, and the next send would then clash with this device's own change).
            // A send under way sends the newer change itself when it comes back, since `edits` moved.
            await self.pushOnce()
        }
    }

    /// `push()`, but never alongside one already under way (scrub D2): a second one sent on the same old
    /// version would clash with this device's own save. While one runs, it is asked to run once more when
    /// it comes back, and this waits for it.
    private func pushOnce() async {
        if let running = pushRunning {
            pushAgain = true
            await running.value
            // Still asked for: the task had already finished its last pass when this came in (its creator
            // hadn't cleared `pushRunning` yet), so nobody took the request. Start (or join) a push now.
            guard pushAgain else { return }
            pushAgain = false
            if pushRunning == running { pushRunning = nil }
            await pushOnce()
            return
        }
        let run = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.pushAgain = false
                await self.push()
            } while self.pushAgain && !Task.isCancelled
        }
        pushRunning = run
        await run.value
        if pushRunning == run { pushRunning = nil }
    }

    /// Sends Profiles and Devices (and any new PINs) on the version they were based on.
    public func push() async {
        guard peopleDirty, conflict == nil else { return }
        if demo {
            for (id, pin) in pendingPins { demoPins[id] = pin }
            pendingPins = [:]
            version += 1
            peopleDirty = false
            return
        }
        guard let token = adminToken else {
            problem = "The admin session ended before the change was saved. Unlock as admin to save it."
            return
        }
        let before = edits, pins = pendingPins, handOn = pendingOwner, enforce = pendingEnforce
        do {
            let result = try await plugin.peopleSave(token: token, profiles: forPlugin(allProfiles), devices: devices, pins: pins,
                                                     owner: handOn, enforcePermissions: enforce, baseVersion: version)
            // Reset cancels a save under way: whatever it brings back belongs to the old house.
            guard !Task.isCancelled else { return }
            switch result {
            case .saved(let new):
                noteAdminUse()
                version = new
                for id in pins.keys { pendingPins[id] = nil }
                if pendingOwner == handOn { pendingOwner = nil }
                if pendingEnforce == enforce { pendingEnforce = nil }
                peopleDirty = edits != before
                problem = nil
                writeCache()
                if peopleDirty { await push() }
            case .conflict(let theirs):
                conflict = theirs
            }
        } catch PeopleError.adminSessionNeeded {
            guard !Task.isCancelled else { return }
            endSession()
            problem = "The admin session ended before the change was saved. Unlock as admin to save it."
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }

    /// Profiles as this plugin can take them: an older plugin refuses a permission name it doesn't know, so
    /// those are left out, and the Profile is then marked as written before them (`permissionSet` 1), which
    /// reads back with "Change my own layout" on, as before.
    private func forPlugin(_ list: [Profile]) -> [Profile] {
        let known = Set(knownPermissions ?? Permission.allCases.filter { !$0.withoutAllowEditing }.map(\.rawValue))
        guard !Permission.allCases.allSatisfy({ known.contains($0.rawValue) }) else { return list }
        return list.map { profile in
            var copy = profile
            copy.permissions = profile.permissions.filter { known.contains($0) }
            if !known.contains(Permission.editOwnLayout.rawValue) { copy.permissionSet = 1 }
            return copy
        }
    }

    /// After a clash: send this device's copy again, over theirs.
    public func keepMine() {
        guard let theirs = conflict else { return }
        version = theirs.version
        adminPinSet = theirs.adminPinSet
        conflict = nil
        peopleDirty = true
        Task { await pushOnce() }
    }

    /// After a clash: take their copy; changes made here since the last save are dropped.
    public func useTheirs() {
        guard let theirs = conflict else { return }
        conflict = nil
        pendingPins = [:]
        pendingOwner = nil
        pendingEnforce = nil
        peopleDirty = false
        take(theirs)
    }

    // MARK: Device Config

    /// The person's own layout for one size on this device, as the "My setup" page edits it.
    public func myLayout(_ size: SizeClass) -> ProfileLayout {
        guard let active else { return ProfileLayout() }
        return myLayout(size, for: active)
    }

    /// Whether this session may show a dashboard to Profiles other than the one in use ("Who sees it", Duplicate): an
    /// admin session, or a house with no admin PIN (never one seen on this device). Owner, 17 December 2026.
    public var mayShowToOthers: Bool { isAdmin || (!adminPinSet && !hadAdmin) }

    /// The Profiles a duplicate may be shown to: any, with `mayShowToOthers`; else those this device may use.
    public var duplicateChoices: [Profile] { mayShowToOthers ? profiles : usable }

    /// Puts a dashboard in these Profiles' sidebars on every size (`ProfileLayout.showing`), so it shows up without Edit
    /// Sidebar. The Profile in use through its own setup when this device has one; others' only with
    /// `mayShowToOthers` (the plugin checks too).
    public func showInSidebars(_ id: UUID, key: String, profiles ids: [UUID]) {
        for pid in Set(ids) {
            if pid == activeID {
                changeEveryLayout { $0 = $0.showing(dashboard: id, key: key) }
                continue
            }
            guard mayShowToOthers, let profile = allProfiles.first(where: { $0.id == pid }) else { continue }
            var changes: [String: ProfileLayout] = [:]
            for size in SizeClass.allCases {
                let before = profile.layout(size), after = before.showing(dashboard: id, key: key)
                if after != before { changes[size.apiKey] = after }
            }
            if !changes.isEmpty { setProfileLayouts(pid, changes) }
        }
    }

    /// Changes the Profile in use's setup for one size: the Profile's, for every device, unless this
    /// device has its own setup.
    public func changeMyLayout(_ size: SizeClass, _ body: (inout ProfileLayout) -> Void) {
        guard let active else { return }
        var layout = myLayout(size, for: active)
        body(&layout)
        if usesOwnSetup {
            changeConfig { $0.layouts[size.apiKey] = layout }
        } else {
            setProfileLayouts(active.id, [size.apiKey: layout])
        }
    }

    /// The same change on every size of screen (Edit Sidebar's hiding and the sidebar's order).
    public func changeEveryLayout(_ body: (inout ProfileLayout) -> Void) {
        guard let active else { return }
        var changes: [String: ProfileLayout] = [:]
        for size in SizeClass.allCases {
            var layout = myLayout(size, for: active)
            body(&layout)
            changes[size.apiKey] = layout
        }
        if usesOwnSetup {
            changeConfig { config in for (size, layout) in changes { config.layouts[size] = layout } }
        } else {
            setProfileLayouts(active.id, changes)
        }
    }

    /// Whether this device shows its own setup for this size instead of the Profile's.
    public func hasOwnSetup(_ size: SizeClass) -> Bool {
        usesOwnSetup && config?.layouts[size.apiKey] != nil
    }

    /// Back to the Profile's setup on this device.
    public func resetMyLayout(_ size: SizeClass) { setOwnSetup(false) }

    /// Layout changes not yet sent, by Profile, then size.
    @ObservationIgnored private var pendingLayouts: [UUID: [String: ProfileLayout]] = [:]
    @ObservationIgnored private var layoutDebounce: Task<Void, Never>?

    /// Takes the change here at once (the sidebar follows it), then sends it to the plugin a moment later,
    /// changes close together in one go.
    private func setProfileLayouts(_ id: UUID, _ changes: [String: ProfileLayout]) {
        guard let index = allProfiles.firstIndex(where: { $0.id == id }) else { return }
        for (size, layout) in changes { allProfiles[index].layouts[size] = layout }
        writeCache()
        configProblem = nil
        guard !demo else { return }
        pendingLayouts[id, default: [:]].merge(changes) { $1 }
        configPending = true
        layoutDebounce?.cancel()
        layoutDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.pushLayouts()
        }
    }

    /// Sends the waiting layout changes. A Profile's PIN proof that ran out keeps them waiting until it is
    /// typed again (My Setup offers it); a refusal drops them and takes the plugin's copy back.
    private func pushLayouts() async {
        if !saidHello { await hello() }
        guard saidHello else { configProblem = "Not saved: the House Touch plugin hasn\u{2019}t answered yet."; return }
        for (id, layouts) in pendingLayouts {
            do {
                let new = try await plugin.profileLayoutSave(device: deviceID, profile: id, layouts: layouts,
                                                             proof: proofs[id], token: adminToken)
                // A newer change made while this one was out stays waiting.
                if pendingLayouts[id] == layouts { pendingLayouts[id] = nil }
                if new > version { version = new }
                writeCache()
            } catch {
                guard !Self.isCancellation(error) else { continue }
                switch error {
                case PeopleError.pinNeeded(let message):
                    proofs[id] = nil
                    if id == activeID { configNeedsPIN = true }
                    configProblem = message
                    continue
                default:
                    pendingLayouts[id] = nil
                    configProblem = "The change to \(profileName(id))\u{2019}s setup wasn\u{2019}t saved: \(error.localizedDescription)"
                    Task { [weak self] in await self?.refresh() }
                }
            }
        }
        configPending = !pendingLayouts.isEmpty
    }

    public func changeConfig(_ body: (inout DeviceConfig) -> Void) {
        followActive()
        guard let active else { return }
        // Never from another Profile's setup (it is always the one in use after `followActive`; checked
        // again so a change can't be saved under the wrong Profile).
        let current = config?.profile == active.id ? config : (demo ? demoConfigs[active.id] : Self.cachedConfig(active.id))
        var copy = current ?? DeviceConfig(device: deviceID, profile: active.id)
        body(&copy)
        config = copy
        configProblem = nil
        configNeedsPIN = false
        configPending = true
        configEdits += 1
        let edit = configEdits
        // Changes close together wait for each other (600 ms); a save already on the network is left to
        // finish and the next one follows it, instead of being cancelled: a cancelled save said
        // "cancelled", and one the plugin had taken before the cancel made the next look like a clash
        // (round 5, correctness L4).
        configDebounce?.cancel()
        configDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            let previous = self.configPush
            self.configPush = Task { [weak self] in
                await previous?.value
                guard !Task.isCancelled else { return }
                await self?.pushConfig()
                if !Task.isCancelled, self?.configEdits == edit { self?.configPending = false }
            }
        }
    }
    @ObservationIgnored private var configEdits = 0

    /// A My Setup change not yet saved: held for a PIN, waiting to be sent, or different from what was last
    /// saved. A reconnect's fetch then leaves it alone instead of overwriting it (review M3, correctness).
    /// Another Profile's setup is never counted: it isn't this Profile's to save.
    private var holdsUnsavedConfig: Bool {
        if let config, config.profile != activeID { return false }
        return configNeedsPIN || configPending || config != savedConfig
    }
    @ObservationIgnored private var configPending = false

    /// Fetches the active Profile's Device Config on this device (not while a change here is unsaved).
    public func loadConfig() async {
        followActive()
        guard let active else { return }
        if demo {
            // A change made since (the fetch is a moment behind the switch) isn't overwritten, as with the plugin.
            guard !holdsUnsavedConfig else { return }
            config = demoConfigs[active.id]
            savedConfig = config
            return
        }
        guard pluginHasPeople, configConflict == nil else { return }
        if holdsUnsavedConfig {
            // An earlier save that failed (not one held for a PIN or about to go) is tried again instead.
            if !configNeedsPIN, !configPending { await pushConfig() }
            return
        }
        do {
            let fetched = try await plugin.config(device: deviceID, profile: active.id)
            // Checked again: a change made (or held for a PIN) while the fetch was out wins over it.
            guard active.id == activeID, !holdsUnsavedConfig else { return }
            let found = fetched.version > 0 ? fetched : nil
            config = found
            savedConfig = found
            Self.cache(found, for: active.id)
            adoptDeviceSetup(active.id, from: found)
        } catch {
            configProblem = error.localizedDescription
        }
    }

    private func pushConfig() async {
        guard var mine = config, mine.profile == activeID, configConflict == nil else { return }
        if demo {
            if let refusal = demoRefusal(mine) {
                configProblem = refusal
                config = savedConfig
                return
            }
            mine.version += 1
            config = mine
            savedConfig = mine
            demoConfigs[mine.profile] = mine
            return
        }
        // The plugin only takes a Device Config from a device that has said hello (404 otherwise).
        if !saidHello { await hello() }
        guard saidHello else { configProblem = "Not saved: the House Touch plugin hasn\u{2019}t answered yet."; return }
        let base = savedConfig?.version ?? 0
        do {
            // A Profile with a PIN proves it (the proof from typing it here, or the admin session).
            let result = try await plugin.configSave(device: deviceID, profile: mine.profile, config: mine,
                                                     baseVersion: base,
                                                     proof: proofs[mine.profile], token: adminToken)
            // Switched to another profile while the save was on the network: its answer belongs to the
            // profile left, not the one on screen now (round-3 review, correctness L5).
            guard mine.profile == activeID else {
                if case .saved(let new) = result {
                    mine.version = new
                    Self.cache(mine, for: mine.profile)
                } else {
                    configProblem = "The change to \(profileName(mine.profile))\u{2019}s setup wasn\u{2019}t saved: it was changed on another device at the same time."
                    await refetchLeftConfig(mine.profile)
                }
                return
            }
            switch result {
            case .saved(let new):
                mine.version = new
                if config?.profile == mine.profile { config?.version = new }
                savedConfig = mine
                Self.cache(mine, for: mine.profile)
            case .conflict(let theirs):
                if Self.sameSetup(theirs, mine) {
                    // The plugin already has exactly this (an earlier save of it got through): saved, at
                    // its version, not a clash (round 5, correctness L4).
                    mine.version = theirs.version
                    if config?.profile == mine.profile { config?.version = theirs.version }
                    savedConfig = mine
                    Self.cache(mine, for: mine.profile)
                } else {
                    configConflict = theirs
                }
            }
        } catch {
            if case PeopleError.pinNeeded = error { proofs[mine.profile] = nil }
            // A request cut off on purpose is not a failure worth a message, for the Profile left (round-4
            // review, correctness L3) or the one in use (round 5, correctness L4): the next save follows.
            guard !Self.isCancellation(error) else { return }
            guard mine.profile == activeID else {
                configProblem = "The change to \(profileName(mine.profile))\u{2019}s setup wasn\u{2019}t saved: \(error.localizedDescription)"
                return
            }
            switch error {
            case PeopleError.pinNeeded(let message):
                // Kept here, unsaved, until the PIN is typed again (MySetupView offers it).
                configNeedsPIN = true
                configProblem = message
            case PeopleError.refused(let message):
                configProblem = message
                config = savedConfig
            default:
                configProblem = error.localizedDescription
            }
        }
    }

    private func profileName(_ id: UUID) -> String {
        profiles.first { $0.id == id }?.name ?? "the last profile"
    }

    /// Saves a My Setup change made for a Profile that has since been switched away from (its save was
    /// still waiting). Kept in the cache when saved; a refusal or a clash is only reported, since the
    /// Profile isn't the one on screen any more.
    private func pushLeftConfig(_ mine: DeviceConfig, base: Int) async {
        var mine = mine
        if demo {
            guard demoRefusal(mine) == nil else { return }
            mine.version += 1
            demoConfigs[mine.profile] = mine
            return
        }
        if !saidHello { await hello() }
        guard saidHello else { return }
        do {
            switch try await plugin.configSave(device: deviceID, profile: mine.profile, config: mine,
                                               baseVersion: base, proof: proofs[mine.profile], token: adminToken) {
            case .saved(let new):
                mine.version = new
                Self.cache(mine, for: mine.profile)
            case .conflict:
                // Changed on another device meanwhile: take its copy into the cache, so switching back shows
                // it instead of this device's stale one (round-4 review, correctness L3).
                configProblem = "The change to \(profileName(mine.profile))\u{2019}s setup wasn\u{2019}t saved: it was changed on another device at the same time."
                await refetchLeftConfig(mine.profile)
            }
        } catch PeopleError.pinNeeded {
            let name = profileName(mine.profile)
            configProblem = "The change to \(name)\u{2019}s setup wasn\u{2019}t saved: it needs \(name)\u{2019}s PIN. Switch back to \(name), type the PIN, and make the change again."
        } catch where Self.isCancellation(error) {
            return
        } catch {
            configProblem = "The change to \(profileName(mine.profile))\u{2019}s setup wasn\u{2019}t saved: \(error.localizedDescription)"
        }
    }

    /// After a clash on a profile that has been switched away from: its current copy from the plugin goes
    /// into the cache (nothing on screen changes; a failure leaves the cache as it was).
    private func refetchLeftConfig(_ profile: UUID) async {
        guard !demo, let fetched = try? await plugin.config(device: deviceID, profile: profile) else { return }
        Self.cache(fetched.version > 0 ? fetched : nil, for: profile)
    }

    /// Two Device Configs with the same content, whatever their version numbers.
    static func sameSetup(_ a: DeviceConfig, _ b: DeviceConfig) -> Bool {
        var a = a
        a.version = b.version
        return a == b
    }

    /// A request cut off on purpose (a task cancelled, or URLSession's own cancel), not a real failure.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? URLError, error.code == .cancelled { return true }
        return false
    }

    public func keepMyConfig() {
        guard let theirs = configConflict else { return }
        configConflict = nil
        savedConfig?.version = theirs.version
        if savedConfig == nil { savedConfig = theirs }
        config?.version = theirs.version
        Task { await pushConfig() }
    }

    public func useTheirConfig() {
        guard let theirs = configConflict else { return }
        configConflict = nil
        config = theirs
        savedConfig = theirs
        Self.cache(theirs, for: theirs.profile)
    }

    /// The demo house's version of the plugin's approval check.
    private func demoRefusal(_ config: DeviceConfig) -> String? {
        guard let profile = profiles.first(where: { $0.id == config.profile }), profile.approved != nil, !profile.admin else { return nil }
        let boards = config.layouts.values.flatMap { $0.dashboards ?? [] }
        if boards.contains(where: { !profile.approves(.dashboards, $0.uuidString) }) {
            return "A dashboard in this setup isn\u{2019}t approved for \(profile.name). Nothing was saved."
        }
        for item in config.tags.flatMap(\.items) {
            let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let kinds: [String: Approved.Kind] = ["device": .devices, "actionGroup": .actionGroups, "variable": .variables,
                                                  "screen": .dashboards, "dashboard": .dashboards, "plan": .plans,
                                                  "activity": .activities]
            let kind = kinds[parts[0]]
            if let kind, !profile.approves(kind, parts[1]) {
                return "A tag is on something not approved for \(profile.name). Nothing was saved."
            }
        }
        return nil
    }

    // MARK: Talking to the plugin

    /// On connecting: says hello (registers this install, updates when it was last seen), then fetches.
    public func hello() async {
        guard !demo, pluginHasPeople else { return }
        do {
            let me = try await plugin.deviceHello(device: deviceID, name: DeviceIdentity.defaultName, model: DeviceIdentity.model)
            if let index = devices.firstIndex(where: { $0.id == me.id }) { devices[index] = me } else { devices.append(me) }
            saidHello = true
            followActive()
        } catch {
            problem = error.localizedDescription
        }
        await refresh()
        await loadConfig()
    }

    /// Fetches Profiles and Devices when the plugin's `people` version has moved.
    public func refresh() async {
        guard !demo, pluginHasPeople else { return }
        // An admin's unsent change is sent first; a clash then asks.
        if peopleDirty { await pushOnce(); return }
        // The host People comes from, read before the request is sent (round 7, security L1).
        let source = requestHost
        do {
            take(try await plugin.people(), source: source)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// The plugin published new versions: fetch what moved.
    public func statusChanged() {
        guard !demo, let versions = plugin.status?.versions else { return }
        if let people = versions["people"], people != version { Task { await refresh() } }
        if let mine = versions["config.\(deviceID.uuidString)"], mine != lastConfigVersion {
            lastConfigVersion = mine
            Task { await loadConfig() }
        }
    }

    @ObservationIgnored private var lastConfigVersion = -1
    /// `device_hello` has been answered since launch.
    @ObservationIgnored private var saidHello = false

    /// For tests: takes a People copy as if read from the plugin, without writing the cache.
    /// `from`: the host it came from; by default the key's home host.
    func takeForTests(_ copy: PeopleCopy, live: Bool = false, from: String? = nil) {
        take(copy, write: false, live: live, source: from ?? placesNow.first)
    }

    /// For tests: an admin session, as after the right PIN.
    func startSessionForTests() {
        startSession(token: "test-session", expires: Date().addingTimeInterval(600), ends: nil, idle: 600, profile: nil)
    }

    /// `live`: read from the plugin just now (by default, when it is also written to the cache).
    /// `source`: the host it was read from, when known.
    private func take(_ copy: PeopleCopy, write: Bool = true, live: Bool? = nil, source: String? = nil) {
        noteAdmin(in: copy, live: live ?? write, source: source)
        allProfiles = copy.profiles
        // Layout changes made here and not yet sent stay on top of an older copy.
        for (id, layouts) in pendingLayouts {
            guard let index = allProfiles.firstIndex(where: { $0.id == id }) else { continue }
            for (size, layout) in layouts { allProfiles[index].layouts[size] = layout }
        }
        devices = copy.devices
        version = copy.version
        adminPinSet = copy.adminPinSet
        ownerID = copy.owner
        hasOwnerRules = copy.hasOwnerRules
        knownPermissions = copy.knownPermissions
        enforcePermissions = pendingEnforce ?? copy.enforcePermissions
        pluginKnowsEnforce = copy.hasEnforcePermissions
        heard = true
        // On a kiosk, PINs kept here for Face ID or Touch ID are forgotten, so a face that unlocked admin
        // before the device was locked can't on the shared device (round-2 review, security L5).
        if lockedProfile != nil, !demo, BiometricPIN.anyKept { BiometricPIN.forgetAll() }
        if write { writeCache() }
        // People from another device can lock or unlock this one, or take a Profile off its list.
        followActive()
    }

    /// The plugin sends the "Indigo Mac checks permissions" setting (a plugin that doesn't know it would
    /// ignore a change to it, and the switch would flip back).
    public private(set) var pluginKnowsEnforce = false

    private func writeCache() {
        guard !demo else { return }
        var copy = PeopleCopy(version: version, adminPinSet: adminPinSet, profiles: allProfiles, devices: devices,
                              owner: ownerID, hasOwnerRules: hasOwnerRules)
        copy.knownPermissions = knownPermissions
        copy.enforcePermissions = enforcePermissions
        copy.hasEnforcePermissions = pluginKnowsEnforce
        try? FileManager.default.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(copy).write(to: Self.cacheURL, options: .atomic)
    }

    /// For tests: where the People copy and Device Configs are kept instead of Application Support.
    static var folderForTests: URL?

    private static var folder: URL {
        if let folderForTests { return folderForTests }
        return (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("People", isDirectory: true)
    }

    private static var cacheURL: URL { folder.appendingPathComponent("people.json") }

    private static func configURL(_ profile: UUID) -> URL { folder.appendingPathComponent("config-\(profile.uuidString).json") }

    private static func cachedConfig(_ profile: UUID) -> DeviceConfig? {
        guard let data = try? Data(contentsOf: configURL(profile)) else { return nil }
        return try? JSONDecoder().decode(DeviceConfig.self, from: data)
    }

    private static func cache(_ config: DeviceConfig?, for profile: UUID) {
        let url = configURL(profile)
        guard let config else { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(config).write(to: url, options: .atomic)
    }

    /// A new key for the fresh start, so an old profile id chosen on this device is not carried over.
    private static func activeKey(_ demo: Bool) -> String { demo ? "peopleActiveProfileDemo" : "peopleActiveProfile" }

    // MARK: Demo house

    /// The demo house's people: Sam (admin) and a limited Kitchen iPad with PIN 2468, this device (not set
    /// up yet) and a kiosk. Admin PIN 1234. Launch arguments for simulator checks:
    /// `-IndigoHomeDemoNoAdminPIN` (first setup), `-IndigoHomeDemoNoProfiles` (the empty list),
    /// `-IndigoHomeAdminUnlocked` (start in an admin session), `-IndigoHomeDemoProfile` (use Sam),
    /// `-IndigoHomeDemoSetUp` (this device set up).
    public func installDemo(indigo: IndigoStore, screens: ScreenStore, layout: LayoutStore) {
        guard demo else { return }
        let arguments = ProcessInfo.processInfo.arguments
        demoAdminPIN = arguments.contains("-IndigoHomeDemoNoAdminPIN") ? nil : "1234"
        adminPinSet = demoAdminPIN != nil
        hasOwnerRules = true
        heard = true
        guard !arguments.contains("-IndigoHomeDemoNoProfiles") && adminPinSet else { return }

        var sam = Profile(name: "Sam")
        sam.id = UUID(uuidString: "5A1A0000-0000-4000-8000-000000000001")!
        sam.symbol = "person.crop.circle"
        sam.admin = true
        sam.permissions = Permission.allCases.map(\.rawValue)

        var kitchen = Profile(name: "Kitchen iPad")
        kitchen.id = UUID(uuidString: "5A1A0000-0000-4000-8000-000000000002")!
        kitchen.symbol = "ipad.landscape"
        kitchen.hasPin = true
        kitchen.permissions = [Permission.operateShades, .switchProfiles].map(\.rawValue)
        var approved = Approved()
        let kitchenFolder = 2
        approved.devices = indigo.devices.values.filter { $0.folderId == kitchenFolder }.map(\.id).sorted()
            + indigo.devices.values.filter { $0.name.hasPrefix("Great Room Cans") }.map(\.id)
        approved.actionGroups = indigo.actionGroups.values.filter { ["All Lights Off", "Goodnight"].contains($0.name) }.map(\.id).sorted()
        approved.dashboards = Array(screens.screens.prefix(1).map(\.id))
        approved.plans = []
        kitchen.approved = approved
        kitchen.layouts[SizeClass.medium.apiKey] = ProfileLayout(hidden: [.plans, .browse, .av],
                                                                 start: screens.screens.first.map { Place.screen($0.id).stored })
        kitchen.layouts[SizeClass.small.apiKey] = kitchen.layouts[SizeClass.medium.apiKey]
        demoPins[kitchen.id] = "2468"
        allProfiles = [sam, kitchen]
        ownerID = sam.id                                // Sam, the admin, is the Owner
        hasOwnerRules = true

        let kitchenDevice = InstalledDevice(id: UUID(uuidString: "5A1A0000-0000-4000-8000-0000000000D1")!,
                                            name: "Kitchen iPad", model: "iPad mini (iPad16,1)",
                                            lastSeen: Date().addingTimeInterval(-2 * 3600),
                                            profiles: [kitchen.id], lockedTo: kitchen.id, setUp: true)
        let me = InstalledDevice(id: deviceID, name: DeviceIdentity.defaultName, model: DeviceIdentity.model,
                                 lastSeen: Date(), setUp: arguments.contains("-IndigoHomeDemoSetUp"))
        devices = [me, kitchenDevice]
        var kioskConfig = DeviceConfig(device: kitchenDevice.id, profile: kitchen.id)
        kioskConfig.version = 3
        demoOtherConfigs = [kioskConfig]
        version = 1

        if arguments.contains("-IndigoHomeDemoProfile") {
            chosenID = sam.id
            var mine = DeviceConfig(device: deviceID, profile: sam.id)
            mine.version = 2
            mine.tags = [PersonalTag(name: "Movie night")]
            mine.tags[0].items = indigo.devices.values.filter { $0.name.hasPrefix("Great Room") }.prefix(3).map { "device:\($0.id)" }
            demoConfigs[sam.id] = mine
            config = mine
            savedConfig = mine
        }
        // `-IndigoHomeDemoKitchen`: use the Kitchen iPad profile, which hides Plans, Browse and A/V on Small
        // tablet and Tablet but not on Large tablet (Mac checks of View › Lay Out As).
        if arguments.contains("-IndigoHomeDemoKitchen") {
            chosenID = kitchen.id
        }
        if arguments.contains("-IndigoHomeAdminUnlocked") {
            startSession(token: "demo-session", expires: Date().addingTimeInterval(600),
                         ends: Date().addingTimeInterval(2 * 3600), idle: 600, profile: demoProven(chosenID))
        }
        followActive()
    }
}
