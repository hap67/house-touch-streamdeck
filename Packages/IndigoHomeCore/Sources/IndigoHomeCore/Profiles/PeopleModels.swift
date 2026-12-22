import Foundation

// The objects of the People interface (`Docs/Developer/People-API.md`, agreed 17 November 2026): Profiles,
// Devices (app installs) and Device Configs. The plugin holds the only copy of Profiles and Devices; an
// admin changes them. Every object keeps fields it doesn't know and writes them back, so a newer plugin
// or build loses nothing when an older one saves.

/// One person's way into the house: who they are, what they may do, what is approved for them, and the
/// starting layout a new device copies for them.
public struct Profile: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name: String
    public var symbol: String = "person.crop.circle"
    /// A flag, so more than one person can be admin. An admin Profile is granted every permission.
    public var admin = false
    /// The person's own floorplan items (`floorplan_user_…`), if they have any.
    public var person: String? = nil
    /// The plugin says whether a PIN is set; the PIN itself never leaves it.
    public var hasPin = false
    /// Permission names, as the plugin stores them. Unknown names (from a newer build) are kept.
    public var permissions: [String] = Permission.standard.map(\.rawValue)
    /// nil: everything is approved.
    public var approved: Approved? = nil
    /// The starting layout for each size class (`SizeClass.apiKey`), copied by a new device.
    public var layouts: [String: ProfileLayout] = [:]
    /// Which permissions this Profile's list was written with (`Permission.currentSet`; see there). Always
    /// the current one once read; set lower only on a copy sent to a plugin that doesn't know the newer names.
    public var permissionSet = Permission.currentSet
    public var extra: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, symbol, admin, person, hasPin, permissions, approved, layouts, permissionSet
    }

    public init(name: String) {
        self.name = name
        // A floorplan is too small to use on a phone, so a new profile starts with Plans off there.
        layouts[SizeClass.phone.apiKey] = ProfileLayout(hidden: [.plans])
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Profile"
        symbol = (try? c.decodeIfPresent(String.self, forKey: .symbol)) ?? "person.crop.circle"
        admin = (try? c.decodeIfPresent(Bool.self, forKey: .admin)) ?? false
        person = try? c.decodeIfPresent(String.self, forKey: .person)
        hasPin = (try? c.decodeIfPresent(Bool.self, forKey: .hasPin)) ?? false
        permissions = (try? c.decodeIfPresent([String].self, forKey: .permissions)) ?? []
        // Written before "Change my own layout" and "Manage schedules and triggers" existed: everyone could
        // change their own setup, and schedules went with editing plans. Read so, and written back as the
        // current set (the plugin reads a Profile without `permissionSet` the same way).
        let set = (try? c.decodeIfPresent(Int.self, forKey: .permissionSet)) ?? 1
        if set < Permission.currentSet {
            if !permissions.contains(Permission.editOwnLayout.rawValue) { permissions.append(Permission.editOwnLayout.rawValue) }
            if permissions.contains(Permission.editLayout.rawValue), !permissions.contains(Permission.manageSchedules.rawValue) {
                permissions.append(Permission.manageSchedules.rawValue)
            }
        }
        approved = try? c.decodeIfPresent(Approved.self, forKey: .approved)
        layouts = (try? c.decodeIfPresent([String: ProfileLayout].self, forKey: .layouts)) ?? [:]
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(symbol, forKey: .symbol)
        try c.encode(admin, forKey: .admin)
        if let person { try c.encode(person, forKey: .person) } else { try c.encodeNil(forKey: .person) }
        try c.encode(hasPin, forKey: .hasPin)
        try c.encode(permissions, forKey: .permissions)
        if let approved { try c.encode(approved, forKey: .approved) } else { try c.encodeNil(forKey: .approved) }
        try c.encode(layouts, forKey: .layouts)
        try c.encode(permissionSet, forKey: .permissionSet)
        try UnknownKeys.write(extra, to: encoder)
    }

    /// The starting layout for one size class.
    public func layout(_ size: SizeClass) -> ProfileLayout { layouts[size.apiKey] ?? ProfileLayout() }

    public func grants(_ permission: Permission) -> Bool { admin || permissions.contains(permission.rawValue) }

    public mutating func set(_ permission: Permission, _ on: Bool) {
        permissions.removeAll { $0 == permission.rawValue }
        if on { permissions.append(permission.rawValue) }
    }

    /// Whether an item may be shown or chosen: everything when nothing is chosen.
    public func approves(_ kind: Approved.Kind, _ id: String) -> Bool {
        guard let approved, !admin else { return true }
        return approved.ids(kind).contains(id)
    }
}

/// The items approved for a Profile, item by item (owner: no rules for whole folders yet; "Select all in
/// this folder" only ticks boxes).
public struct Approved: Codable, Equatable {
    public var devices: [Int] = []
    public var actionGroups: [Int] = []
    public var variables: [Int] = []
    public var dashboards: [UUID] = []
    public var plans: [UUID] = []
    public var activities: [String] = []
    public var extra: [String: JSONValue] = [:]

    public enum Kind: String, CaseIterable, Identifiable {
        case devices, actionGroups, variables, dashboards, plans, activities
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .devices: return "Devices"
            case .actionGroups: return "Action Groups"
            case .variables: return "Variables"
            case .dashboards: return "Dashboards"
            case .plans: return "Plans"
            case .activities: return "Activities"
            }
        }
        public var symbol: String {
            switch self {
            case .devices: return "lightbulb.2"
            case .actionGroups: return "play.circle"
            case .variables: return "number.square"
            case .dashboards: return "square.grid.2x2"
            case .plans: return "map"
            case .activities: return "play.rectangle"
            }
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case devices, actionGroups, variables, dashboards, plans, activities
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        devices = (try? c.decodeIfPresent([Int].self, forKey: .devices)) ?? []
        actionGroups = (try? c.decodeIfPresent([Int].self, forKey: .actionGroups)) ?? []
        variables = (try? c.decodeIfPresent([Int].self, forKey: .variables)) ?? []
        dashboards = ((try? c.decodeIfPresent([String].self, forKey: .dashboards)) ?? []).compactMap(UUID.init(uuidString:))
        plans = ((try? c.decodeIfPresent([String].self, forKey: .plans)) ?? []).compactMap(UUID.init(uuidString:))
        activities = (try? c.decodeIfPresent([String].self, forKey: .activities)) ?? []
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(devices, forKey: .devices)
        try c.encode(actionGroups, forKey: .actionGroups)
        try c.encode(variables, forKey: .variables)
        try c.encode(dashboards, forKey: .dashboards)
        try c.encode(plans, forKey: .plans)
        try c.encode(activities, forKey: .activities)
        try UnknownKeys.write(extra, to: encoder)
    }

    /// One kind's ids as text, so the chooser treats every kind alike.
    public func ids(_ kind: Kind) -> Set<String> {
        switch kind {
        case .devices: return Set(devices.map(String.init))
        case .actionGroups: return Set(actionGroups.map(String.init))
        case .variables: return Set(variables.map(String.init))
        case .dashboards: return Set(dashboards.map(\.uuidString))
        case .plans: return Set(plans.map(\.uuidString))
        case .activities: return Set(activities)
        }
    }

    public mutating func setIDs(_ ids: Set<String>, for kind: Kind) {
        switch kind {
        case .devices: devices = ids.compactMap(Int.init).sorted()
        case .actionGroups: actionGroups = ids.compactMap(Int.init).sorted()
        case .variables: variables = ids.compactMap(Int.init).sorted()
        case .dashboards: dashboards = ids.compactMap(UUID.init(uuidString:)).sorted { $0.uuidString < $1.uuidString }
        case .plans: plans = ids.compactMap(UUID.init(uuidString:)).sorted { $0.uuidString < $1.uuidString }
        case .activities: activities = ids.sorted()
        }
    }
}

/// One install of the app (an iPhone, iPad or Mac), named by the admin. The id is made by the app and kept
/// in its Keychain; no Apple ID is involved.
public struct InstalledDevice: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var model: String = ""
    public var lastSeen: String? = nil
    /// Which Profiles it may use; nil is all.
    public var profiles: [UUID]? = nil
    /// A kiosk: switching is locked to this Profile, and leaving it needs the admin.
    public var lockedTo: UUID? = nil
    /// False until an admin has set it up; until then it shows everything.
    public var setUp = false
    public var extra: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable { case id, name, model, lastSeen, profiles, lockedTo, setUp }

    public init(id: UUID, name: String, model: String, lastSeen: Date? = nil, profiles: [UUID]? = nil,
         lockedTo: UUID? = nil, setUp: Bool = false) {
        self.id = id
        self.name = name
        self.model = model
        self.lastSeen = lastSeen.map { ISO8601DateFormatter().string(from: $0) }
        self.profiles = profiles
        self.lockedTo = lockedTo
        self.setUp = setUp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Device"
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
        lastSeen = try? c.decodeIfPresent(String.self, forKey: .lastSeen)
        profiles = ((try? c.decodeIfPresent([String].self, forKey: .profiles)) ?? nil)?.compactMap(UUID.init(uuidString:))
        lockedTo = ((try? c.decodeIfPresent(String.self, forKey: .lockedTo)) ?? nil).flatMap(UUID.init(uuidString:))
        setUp = (try? c.decodeIfPresent(Bool.self, forKey: .setUp)) ?? false
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(model, forKey: .model)
        try c.encodeIfPresent(lastSeen, forKey: .lastSeen)
        if let profiles { try c.encode(profiles, forKey: .profiles) } else { try c.encodeNil(forKey: .profiles) }
        if let lockedTo { try c.encode(lockedTo, forKey: .lockedTo) } else { try c.encodeNil(forKey: .lockedTo) }
        try c.encode(setUp, forKey: .setUp)
        try UnknownKeys.write(extra, to: encoder)
    }

    public var lastSeenDate: Date? { lastSeen.flatMap(Self.date(from:)) }

    /// ISO 8601 with or without fractions, or Python's isoformat() without a zone.
    public static func date(from lastSeen: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: lastSeen) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: lastSeen) { return date }
        // Python's isoformat() without a zone.
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss"] {
            local.dateFormat = format
            if let date = local.date(from: lastSeen) { return date }
        }
        return nil
    }
}

/// A tag a person makes for themselves (owner: people make their own tags to build their own smart
/// dashboards). Kept in their Device Config; it can only go on items approved for them.
public struct PersonalTag: Codable, Identifiable, Equatable {
    public var id = UUID().uuidString
    public var name: String
    /// What carries it, as `Tagged` keys: "device:1001", "screen:<uuid>".
    public var items: [String] = []
    public var extra: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable { case id, name, items }

    public init(name: String) { self.name = name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Tag"
        items = (try? c.decodeIfPresent([String].self, forKey: .items)) ?? []
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(items, forKey: .items)
        try UnknownKeys.write(extra, to: encoder)
    }
}

/// What one person sees on one device: made and changed by the person, only from approved items.
public struct DeviceConfig: Codable, Equatable {
    public var device: UUID
    public var profile: UUID
    public var version = 0
    public var layouts: [String: ProfileLayout] = [:]
    public var tags: [PersonalTag] = []
    /// This device has its own setup for the Profile, chosen on purpose in My Setup (owner, 26 November
    /// 2026: dashboards per profile, then optionally per device under that profile). Without it the
    /// Profile's own setup shows and `layouts` is ignored (older builds wrote it on every edit).
    public var ownSetup = false
    public var extra: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable { case device, profile, version, layouts, tags, ownSetup }

    public init(device: UUID, profile: UUID) {
        self.device = device
        self.profile = profile
    }

    /// `{ "version": 0 }` (none yet) reads as an empty config; the caller fills in device and profile.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = ((try? c.decodeIfPresent(String.self, forKey: .device)) ?? nil).flatMap(UUID.init(uuidString:)) ?? UUID()
        profile = ((try? c.decodeIfPresent(String.self, forKey: .profile)) ?? nil).flatMap(UUID.init(uuidString:)) ?? UUID()
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 0
        layouts = (try? c.decodeIfPresent([String: ProfileLayout].self, forKey: .layouts)) ?? [:]
        tags = (try? c.decodeIfPresent([PersonalTag].self, forKey: .tags)) ?? []
        ownSetup = (try? c.decodeIfPresent(Bool.self, forKey: .ownSetup)) ?? false
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(device, forKey: .device)
        try c.encode(profile, forKey: .profile)
        try c.encode(version, forKey: .version)
        try c.encode(layouts, forKey: .layouts)
        try c.encode(tags, forKey: .tags)
        if ownSetup { try c.encode(true, forKey: .ownSetup) }
        try UnknownKeys.write(extra, to: encoder)
    }
}

/// The `people` reply: everything an admin edits, at one version.
public struct PeopleCopy: Equatable {
    public var version: Int
    public var adminPinSet: Bool
    public var profiles: [Profile]
    public var devices: [InstalledDevice]
    /// The Owner: the one admin Profile that alone may make or remove admins, change another admin's PIN,
    /// remove an admin Profile, hand Owner on and start People over. nil while there are no admins.
    public var owner: UUID? = nil
    /// The plugin keeps an Owner (a plugin that does always sends "owner", even when it is null). An older
    /// plugin doesn't, and then nothing is Owner-only here either.
    public var hasOwnerRules = false
    /// The permission names the plugin knows (its `permissions` list); nil from a plugin too old to say,
    /// which knows only the first fourteen. A name it doesn't know is left out of what is sent to it.
    public var knownPermissions: [String]? = nil
    /// The household's choice that the Indigo Mac checks Profile permissions on every change sent to it
    /// (plugin 0.13 and later; false from an older plugin, which checks nothing).
    public var enforcePermissions = false
    /// The plugin sent `enforcePermissions` at all: only a plugin that knows the setting shows its switch
    /// (round-2 review, startup L2: against plugin 0.13.0 it showed, and flipped back when used).
    public var hasEnforcePermissions = false

    public init(version: Int, adminPinSet: Bool, profiles: [Profile], devices: [InstalledDevice], owner: UUID? = nil, hasOwnerRules: Bool = false) {
        self.version = version
        self.adminPinSet = adminPinSet
        self.profiles = profiles
        self.devices = devices
        self.owner = owner
        self.hasOwnerRules = hasOwnerRules
    }
}

extension PeopleCopy: Codable {
    private enum CodingKeys: String, CodingKey { case version, adminPinSet, profiles, devices, owner, permissions, enforcePermissions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 0
        adminPinSet = (try? c.decodeIfPresent(Bool.self, forKey: .adminPinSet)) ?? false
        hasOwnerRules = c.contains(.owner)
        let ownerText: String? = (try? c.decodeIfPresent(String.self, forKey: .owner)) ?? nil
        owner = ownerText.flatMap(UUID.init(uuidString:))
        // One unreadable Profile or Device doesn't lose the rest.
        profiles = ((try? c.decodeIfPresent([JSONValue].self, forKey: .profiles)) ?? [])
            .compactMap { try? JSONValue.decode(Profile.self, from: $0) }
        devices = ((try? c.decodeIfPresent([JSONValue].self, forKey: .devices)) ?? [])
            .compactMap { try? JSONValue.decode(InstalledDevice.self, from: $0) }
        knownPermissions = try? c.decodeIfPresent([String].self, forKey: .permissions)
        let enforce = (try? c.decodeIfPresent(Bool.self, forKey: .enforcePermissions)) ?? nil
        hasEnforcePermissions = enforce != nil
        enforcePermissions = enforce ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(adminPinSet, forKey: .adminPinSet)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(devices, forKey: .devices)
        // Written only when the plugin sent one, so the cached copy reads back the same way.
        if hasOwnerRules {
            if let owner { try c.encode(owner.uuidString, forKey: .owner) } else { try c.encodeNil(forKey: .owner) }
        }
        try c.encodeIfPresent(knownPermissions, forKey: .permissions)
        // Written only when the plugin sent it, so the cached copy reads back the same way.
        if hasEnforcePermissions { try c.encode(enforcePermissions, forKey: .enforcePermissions) }
    }
}

extension JSONValue {
    public static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }
}

// MARK: - This install

/// This install's identity: a UUID made once and kept in the Keychain (never synced), a default name and
/// the model, sent to the plugin on connecting.
@MainActor
public enum DeviceIdentity {
    public static let id: UUID = {
        // "This device only" (review L1): never in a backup, so a device restored from another one's backup
        // finds no ID and registers as a new device instead of passing as the old one. An ID saved before
        // this rule is moved to it on first read (a backup already taken still carries the old copy).
        if let stored = Keychain.get(account: "peopleDeviceID").flatMap(UUID.init(uuidString:)) {
            Keychain.set(stored.uuidString, account: "peopleDeviceID", accessible: Keychain.thisDeviceOnly)
            return stored
        }
        let new = UUID()
        Keychain.set(new.uuidString, account: "peopleDeviceID", accessible: Keychain.thisDeviceOnly)
        return new
    }()

    /// "iPad", "iPhone" or "Mac", until the admin names it.
    public static var defaultName: String {
        ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp ? "Mac" : PlatformDevice.model
    }

    /// The hardware model, as the device reports it: "iPad (iPad17,3)".
    public static var model: String {
        var identifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        if identifier.isEmpty {
            var info = utsname()
            uname(&info)
            identifier = withUnsafeBytes(of: &info.machine) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        return identifier.isEmpty ? defaultName : "\(defaultName) (\(identifier))"
    }
}
