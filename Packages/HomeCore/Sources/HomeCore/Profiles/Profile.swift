import SwiftUI
import Observation

/// A group of window sizes that are laid out alike. Chosen from the measured window, never from a
/// device's name, so a Split View window or a new device simply falls into the group it measures as.
public enum SizeClass: String, CaseIterable, Codable, Identifiable {
    /// Shorter side under 500 points: every iPhone, the Duo folded, a narrow iPad window.
    case phone
    /// Shorter side 500 to 799: the Duo opened, iPad mini.
    case small
    /// Shorter side 800 to 999: 10- and 11-inch iPads.
    case medium
    /// Shorter side 1000 or more: 13-inch iPads (and later a Mac window).
    case large

    public var id: String { rawValue }

    public init(window: CGSize) {
        switch min(window.width, window.height) {
        case ..<500: self = .phone
        case ..<800: self = .small
        case ..<1000: self = .medium
        default: self = .large
        }
    }

    /// The lowest shorter side each size starts at.
    static func floor(_ size: SizeClass) -> CGFloat {
        switch size {
        case .phone: return 0
        case .small: return 500
        case .medium: return 800
        case .large: return 1000
        }
    }

    /// How far past a line a window must grow before it lays out as the next size up.
    public static let comeBackMargin: CGFloat = 40

    /// The size for a window that is already laid out as `current`, with a margin against flip-flopping
    /// (owner, 20 November 2026): it goes down as soon as the shorter side is under a size's line, but comes
    /// back up only once it is `comeBackMargin` past the line, so a window dragged to just about 800 or 500
    /// points doesn't switch back and forth. With no current size, the plain rule (`init(window:)`).
    public static func settled(window: CGSize, current: SizeClass?) -> SizeClass {
        let plain = SizeClass(window: window)
        guard let current, plain.rank > current.rank else { return plain }
        let side = min(window.width, window.height)
        var result = current
        for size in SizeClass.allCases where size.rank > current.rank && size.rank <= plain.rank {
            if side >= floor(size) + comeBackMargin { result = size }
        }
        return result
    }

    var rank: Int { SizeClass.allCases.firstIndex(of: self) ?? 0 }

    public var label: String {
        switch self {
        case .phone: return "Phone"
        case .small: return "Small tablet"
        case .medium: return "Tablet"
        case .large: return "Large tablet"
        }
    }

    /// The name the People interface uses for this size (`Docs/Developer/People-API.md`): "phone",
    /// "smallTablet", "tablet", "largeTablet".
    public var apiKey: String {
        switch self {
        case .phone: return "phone"
        case .small: return "smallTablet"
        case .medium: return "tablet"
        case .large: return "largeTablet"
        }
    }

    public var examples: String {
        switch self {
        case .phone: return "iPhones, a foldable folded"
        case .small: return "iPad mini, a foldable opened"
        case .medium: return "10- and 11-inch iPads"
        case .large: return "13-inch iPads"
        }
    }
}

/// The parts of the app a profile can show or hide.
public enum AppSection: String, CaseIterable, Codable, Identifiable {
    case rooms, plans, dashboards, alerts, av, browse

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .rooms: return "Folders"
        case .plans: return "Plans (floorplans)"
        case .dashboards: return "Dashboards"
        case .alerts: return "Alerts"
        case .av: return "A/V"
        case .browse: return "Browse (devices, action groups, variables, log)"
        }
    }
}

/// What a profile shows on one size class.
public struct ProfileLayout: Codable, Equatable {
    /// Sections left out on this size.
    public var hidden: Set<AppSection> = []
    /// Where the app opens (a stored Place), or nil for the usual start.
    public var start: String? = nil
    /// The dashboards shown, in this order; nil shows them all.
    public var dashboards: [UUID]? = nil
    /// Phone only: the tabs along the bottom, in this order, before Browse (which is always last). Up to
    /// `PhoneTabs.maximumChosen`; nil chooses them from what the house has (`PhoneTabs`). New in polish
    /// batch 4 (17 November 2026); older builds ignore it.
    public var tabs: [AppSection]? = nil
    /// The sidebar's sections in this order (owner, 17 November 2026); nil is the usual order.
    public var order: [AppSection]? = nil
    /// The remote the toolbar's remote button opens; nil opens the last one used (owner, 17 November 2026;
    /// moved here from the profile itself for Device Configs).
    public var remote: UUID? = nil
    /// The A/V system the remote button opens (owner, 18 November 2026, note 11: a system, not a room):
    /// its remote dashboard. Nil falls back to `remote` (a remote dashboard chosen before systems, read
    /// as its system), then to the last remote used.
    public var system: String? = nil
    /// Sidebar items left out (stored Places: one plan, dashboard, folder…), set with Edit Sidebar's tick
    /// boxes; nil hides none (owner, 18 November 2026: moved here from the device so each person keeps
    /// their own, and a profile's starting layout can carry them to new devices).
    public var hiddenItems: [String]? = nil
    /// Sidebar items shown only while the sidebar's "…" is on (owner, 27 November 2026: a short list for
    /// every day, the occasional ones a tap away, without the steps of bringing back a hidden one).
    public var transientItems: [String]? = nil
    /// How the sidebar groups its items (`SidebarGrouping` raw value); nil is by category, as before.
    public var grouping: String? = nil
    /// The tag type whose tags head the groups when grouping by tags; nil or empty is every tag.
    public var groupTagType: String? = nil
    /// The one list's order when grouping freeform (stored Places); items not in it follow in the usual order.
    public var freeOrder: [String]? = nil
    /// The order of dashboards and remotes in the sidebar while `dashboards` is nil (every dashboard shown), set by
    /// dragging or Move Up / Move Down in Edit Sidebar (owner, 17 December 2026); ones not in it follow in the usual
    /// order. With `dashboards` set, that list is the order. Older builds keep it as an unknown field.
    public var dashboardOrder: [UUID]? = nil
    /// How each smart dashboard's devices are ordered for this person, by smart dashboard id (owner,
    /// 27 November 2026: one person wants batteries by name, another by room).
    public var smartArrangements: [String: SmartArrangement]? = nil
    /// Fields a newer build wrote that this one doesn't know: kept and written back (review, 17 November).
    public var extra: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable { case hidden, start, dashboards, tabs, order, remote, system, hiddenItems, transientItems, grouping, groupTagType, freeOrder, dashboardOrder, smartArrangements }

    public init(hidden: Set<AppSection> = [], start: String? = nil, dashboards: [UUID]? = nil, tabs: [AppSection]? = nil,
         order: [AppSection]? = nil, remote: UUID? = nil) {
        self.hidden = hidden
        self.start = start
        self.dashboards = dashboards
        self.tabs = tabs
        self.order = order
        self.remote = remote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hidden = Set(((try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? []).compactMap(AppSection.init(rawValue:)))
        start = try? c.decodeIfPresent(String.self, forKey: .start)
        dashboards = try? c.decodeIfPresent([UUID].self, forKey: .dashboards)
        tabs = ((try? c.decodeIfPresent([String].self, forKey: .tabs)) ?? nil)?.compactMap(AppSection.init(rawValue:))
        order = ((try? c.decodeIfPresent([String].self, forKey: .order)) ?? nil)?.compactMap(AppSection.init(rawValue:))
        remote = try? c.decodeIfPresent(UUID.self, forKey: .remote)
        system = (try? c.decodeIfPresent(String.self, forKey: .system)) ?? nil
        hiddenItems = (try? c.decodeIfPresent([String].self, forKey: .hiddenItems)) ?? nil
        transientItems = (try? c.decodeIfPresent([String].self, forKey: .transientItems)) ?? nil
        grouping = (try? c.decodeIfPresent(String.self, forKey: .grouping)) ?? nil
        groupTagType = (try? c.decodeIfPresent(String.self, forKey: .groupTagType)) ?? nil
        freeOrder = (try? c.decodeIfPresent([String].self, forKey: .freeOrder)) ?? nil
        dashboardOrder = (try? c.decodeIfPresent([UUID].self, forKey: .dashboardOrder)) ?? nil
        smartArrangements = (try? c.decodeIfPresent([String: SmartArrangement].self, forKey: .smartArrangements)) ?? nil
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(order?.map(\.rawValue), forKey: .order)
        try c.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
        try c.encodeIfPresent(start, forKey: .start)
        try c.encodeIfPresent(dashboards, forKey: .dashboards)
        try c.encodeIfPresent(tabs?.map(\.rawValue), forKey: .tabs)
        try c.encodeIfPresent(remote, forKey: .remote)
        try c.encodeIfPresent(system, forKey: .system)
        try c.encodeIfPresent(hiddenItems, forKey: .hiddenItems)
        try c.encodeIfPresent(transientItems, forKey: .transientItems)
        try c.encodeIfPresent(grouping, forKey: .grouping)
        try c.encodeIfPresent(groupTagType, forKey: .groupTagType)
        try c.encodeIfPresent(freeOrder, forKey: .freeOrder)
        try c.encodeIfPresent(dashboardOrder, forKey: .dashboardOrder)
        try c.encodeIfPresent(smartArrangements, forKey: .smartArrangements)
        try UnknownKeys.write(extra, to: encoder)
    }
}

/// Keeps a JSON object's fields that this build doesn't know, so a file written by a newer build survives
/// being edited and saved by an older one.
public enum UnknownKeys {
    public struct Key: CodingKey {
        public var stringValue: String
        public var intValue: Int? { nil }
        public init(_ s: String) { stringValue = s }
        public init?(stringValue: String) { self.stringValue = stringValue }
        public init?(intValue: Int) { nil }
    }

    public static func read(_ decoder: Decoder, known: [String]) -> [String: JSONValue] {
        guard let c = try? decoder.container(keyedBy: Key.self) else { return [:] }
        var found: [String: JSONValue] = [:]
        for key in c.allKeys where !known.contains(key.stringValue) {
            if let value = try? c.decode(JSONValue.self, forKey: key) { found[key.stringValue] = value }
        }
        return found
    }

    public static func write(_ extra: [String: JSONValue], to encoder: Encoder) throws {
        guard !extra.isEmpty else { return }
        var c = encoder.container(keyedBy: Key.self)
        for (name, value) in extra { try c.encode(value, forKey: Key(name)) }
    }
}

// `Profile` and `ProfileStore` are in People.swift (Profiles and Device Configs, 17 November 2026).

/// The phone's tabs (polish audit 3.2, 17 November 2026): the same sections as the sidebar, so A/V is a
/// tab of its own instead of a row inside Browse. A profile can choose them for the phone
/// (`ProfileLayout.tabs`); otherwise they follow what the house has: Folders, Plans (only when there is a
/// plan), Dashboards, Alerts, and A/V (when there is an A/V device or a remote). Browse is always the last
/// tab, so five at most, which is all an iPhone shows without a "More" tab. When the house has all five,
/// Alerts is the one left to Browse: the status line above every page already says when there is one and
/// opens the list.
@MainActor
public enum PhoneTabs {
    /// Tabs a profile may choose, before Browse.
    public static let maximumChosen = 4
    /// The sections a profile can put in a tab (Browse is always there).
    public static let choosable: [AppSection] = [.rooms, .plans, .dashboards, .alerts, .av]

    /// The sections shown as tabs before Browse, in order.
    /// Whether the house has A/V, remembered between launches so the tabs don't change a moment after
    /// launch when Indigo's devices arrive (review, 17 November 2026).
    @MainActor public static func hasAV(_ indigo: IndigoStore, _ screens: ScreenStore) -> Bool {
        let key = indigo.isDemo ? "phoneTabsHasAVDemo" : "phoneTabsHasAV"
        // Media Control off in the plugin's modules: no A/V tab, whatever remotes were built.
        if indigo.mediaControlOff { return false }
        if screens.screens.contains(where: \.remote) { return true }
        guard !indigo.devices.isEmpty else { return UserDefaults.standard.bool(forKey: key) }
        let now = !indigo.avDevices.isEmpty
        if UserDefaults.standard.bool(forKey: key) != now { UserDefaults.standard.set(now, forKey: key) }
        return now
    }

    public static func sections(profiles: ProfileStore, size: SizeClass, hasPlans: Bool, hasAV: Bool) -> [AppSection] {
        let wanted: [AppSection]
        if let chosen = profiles.layout(size).tabs {
            wanted = chosen.filter { choosable.contains($0) }
        } else {
            var automatic: [AppSection] = [.rooms]
            if hasPlans { automatic.append(.plans) }
            automatic += [.dashboards, .alerts]
            if hasAV { automatic.append(.av) }
            // Sections the profile hides go first, so Alerts only gives way when there are really five.
            automatic = automatic.filter { profiles.shows($0, on: size) }
            if automatic.count > maximumChosen { automatic.removeAll { $0 == .alerts } }
            // In the sidebar's order, so the two agree (owner, 17 November 2026).
            let order = profiles.sidebarOrder(size)
            wanted = automatic.sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
        }
        var seen = Set<AppSection>()
        return Array(wanted.filter { profiles.shows($0, on: size) && seen.insert($0).inserted }.prefix(maximumChosen))
    }
}

/// Sections switched off on this device in Settings (a house with no floorplans has no use for Plans).
/// On top of whatever the active profile hides; kept on the device.
@MainActor
@Observable
public final class HiddenSections {
    public static let shared = HiddenSections()
    private static let key = "hiddenSections"
    private var hidden: Set<String>

    private init() {
        hidden = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }

    public func contains(_ section: AppSection) -> Bool { hidden.contains(section.rawValue) }

    /// At least one section stays on: switching off the last is ignored (UI Tester, 26 November 2026: every
    /// one could be switched off, leaving an empty sidebar and tab bar with no word of warning). "None"
    /// leaves the last one in the list on.
    public func set(_ section: AppSection, shown: Bool) {
        if !shown, AppSection.allCases.allSatisfy({ $0 == section || hidden.contains($0.rawValue) }) { return }
        if shown { hidden.remove(section.rawValue) } else { hidden.insert(section.rawValue) }
        UserDefaults.standard.set(Array(hidden).sorted(), forKey: Self.key)
    }

    // Single items of the sidebar (one plan, dashboard, remote, A/V device or folder), by where they lead.
    private static let itemsKey = "hiddenSidebarItems"
    private var items = Set(UserDefaults.standard.stringArray(forKey: HiddenSections.itemsKey) ?? [])

    public func hides(_ item: String) -> Bool { items.contains(item) }

    /// Everything hidden this way (copied once into the person's Device Config, see `ProfileStore`).
    public var allItems: [String] { items.sorted() }

    public func toggle(_ item: String) {
        if items.contains(item) { items.remove(item) } else { items.insert(item) }
        UserDefaults.standard.set(Array(items).sorted(), forKey: Self.itemsKey)
    }

    /// Hides or shows several items at once (Edit Sidebar's Select All / Select None).
    public func set(_ keys: [String], hidden: Bool) {
        if hidden { items.formUnion(keys) } else { items.subtract(keys) }
        UserDefaults.standard.set(Array(items).sorted(), forKey: Self.itemsKey)
    }
}
