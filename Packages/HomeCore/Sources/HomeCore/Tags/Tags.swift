import SwiftUI
import Observation

/// A tag the family gives to things: "TVs", "Master Bedroom", "Temperature Sensor". Indigo allows a
/// device one folder; a thing can carry any number of tags (owner, 15 and 16 November 2026).
public struct HomeTag: Codable, Identifiable, Hashable {
    public var id = UUID().uuidString
    public var name = "Tag"
    /// What kind of tag it is, for sorting the list and for the app to use later: "Room", "Kind"...
    /// Free text; empty is none.
    public var type = ""

    public init(name: String, type: String = "") {
        self.name = name
        self.type = type
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? box.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? box.decode(String.self, forKey: .name)) ?? "Tag"
        type = (try? box.decode(String.self, forKey: .type)) ?? ""
    }
}

/// Which tags a category or smart dashboard follows, and how.
public struct TagRule: Codable, Equatable {
    public var tags: [String] = []
    /// Every tag must be there (true), or any one will do (false, the default).
    public var matchAll = false

    public func matches(_ carried: Set<String>) -> Bool {
        guard !tags.isEmpty else { return false }
        return matchAll ? tags.allSatisfy(carried.contains) : tags.contains(where: carried.contains)
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        tags = (try? box.decode([String].self, forKey: .tags)) ?? []
        matchAll = (try? box.decode(Bool.self, forKey: .matchAll)) ?? false
    }
}

/// A smart category in the sidebar: lists every dashboard (only dashboards) carrying its tags.
public struct TagCategory: Codable, Identifiable, Equatable {
    public var id = UUID().uuidString
    public var name = "Category"
    public var rule = TagRule()

    public init() {}

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? box.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? box.decode(String.self, forKey: .name)) ?? "Category"
        rule = (try? box.decode(TagRule.self, forKey: .rule)) ?? TagRule()
    }
}

/// A smart dashboard: every device carrying its tags, in a flowing grid. It has no arrangement of its
/// own, since what is on it changes by itself.
public struct SmartDashboard: Codable, Identifiable, Equatable {
    public var id = UUID().uuidString
    public var name = "Smart Dashboard"
    public var symbol = "sparkles.rectangle.stack"
    public var rule = TagRule()
    /// What every widget on it shows: "auto", or one of the Device widget's readings ("battery",
    /// "temperature", "states.<name>"…) (owner, 27 November 2026: a battery dashboard must show the batteries).
    public var shows = "auto"
    /// "widgets" (a grid of widgets, the usual) or "list": one row per device, its name and reading, every
    /// device on it (owner, 27 November 2026: battery status for every shade at a glance).
    public var style = "widgets"

    public init() {}

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? box.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? box.decode(String.self, forKey: .name)) ?? "Smart Dashboard"
        symbol = (try? box.decode(String.self, forKey: .symbol)) ?? "sparkles.rectangle.stack"
        rule = (try? box.decode(TagRule.self, forKey: .rule)) ?? TagRule()
        shows = (try? box.decode(String.self, forKey: .shows)) ?? "auto"
        style = (try? box.decode(String.self, forKey: .style)) ?? "widgets"
    }
}

/// How a smart dashboard's devices are ordered, each person's own choice (kept in their profile's setup).
public struct SmartArrangement: Codable, Equatable {
    public enum Sort: String, Codable, CaseIterable, Identifiable {
        case name, folder, custom, freeform
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .name: "Name"
            case .folder: "Indigo Folder"
            case .custom: "My Own Order"
            case .freeform: "Freeform"
            }
        }
    }

    public var sort: Sort = .name
    /// Device ids in order, for My Own Order; devices not in it follow by name.
    public var order: [Int] = []
    /// Freeform (owner, 27 November 2026): where each device's widget sits on the grid (widget ids
    /// "smart-<device id>"), plus Text and Outline widgets of the person's own, as a dashboard file.
    public var layout: JSONValue? = nil

    /// The freeform layout was made by a newer build in a format this one doesn't know (its `schema`, as a
    /// dashboard file's): it is neither used for places here nor edited, and stays as it came.
    public var layoutIsNewer: Bool { layout.map(ScreenDocument.init(json:))?.isNewer ?? false }

    public init(sort: Sort = .name, order: [Int] = [], layout: JSONValue? = nil) {
        self.sort = sort
        self.order = order
        self.layout = layout
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        sort = (try? box.decode(String.self, forKey: .sort)).flatMap(Sort.init(rawValue:)) ?? .name
        order = (try? box.decode([Int].self, forKey: .order)) ?? []
        layout = (try? box.decodeIfPresent(JSONValue.self, forKey: .layout)) ?? nil
    }

    /// The devices in this order. `folderRank` places a folder (smaller first); ties go by name.
    public func arrange(_ devices: [IndigoDevice], folderRank: (Int) -> Int) -> [IndigoDevice] {
        let byName = devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        switch sort {
        case .name, .freeform:
            return byName
        case .folder:
            return byName.enumerated().sorted { a, b in
                let (ra, rb) = (folderRank(a.element.folderId), folderRank(b.element.folderId))
                return ra != rb ? ra < rb : a.offset < b.offset
            }.map(\.element)
        case .custom:
            let byID = Dictionary(byName.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<Int>()
            let saved = order.compactMap { id -> IndigoDevice? in seen.insert(id).inserted ? byID[id] : nil }
            return saved + byName.filter { !seen.contains($0.id) }
        }
    }
}

/// What can carry tags, written as a key in the shared file: "device:123", "screen:<id>", "smart:<id>".
public enum Tagged: Hashable {
    case device(Int)
    case screen(UUID)
    case smart(String)
    /// A floorplan, and an Indigo device folder, so the sidebar can group them by tag (27 November 2026).
    case plan(UUID)
    case folder(Int)

    public var key: String {
        switch self {
        case .device(let id): return "device:\(id)"
        case .screen(let id): return "screen:\(id.uuidString)"
        case .smart(let id): return "smart:\(id)"
        case .plan(let id): return "plan:\(id.uuidString)"
        case .folder(let id): return "folder:\(id)"
        }
    }

    /// The thing a sidebar row leads to, or nil for an overview or a Browse page.
    public init?(place: Place) {
        switch place {
        case .screen(let id): self = .screen(id)
        case .smart(let id): self = .smart(id)
        case .plan(let id): self = .plan(id)
        case .room(let id): self = .folder(id)
        case .device(let id): self = .device(id)
        default: return nil
        }
    }
}

/// The house's tags, what carries them, the smart categories and the smart dashboards: one small file
/// on the device, shared through the plugin (document kind `tags`), like the names.
@MainActor
@Observable
public final class TagStore {
    public static let shared = TagStore()

    public private(set) var tags: [HomeTag] = []
    /// Entity key -> the ids of its tags.
    public private(set) var assigned: [String: [String]] = [:]
    public private(set) var categories: [TagCategory] = []
    public private(set) var smart: [SmartDashboard] = []
    public private(set) var problem: String?

    @ObservationIgnored private var plugin: CompanionPlugin?
    @ObservationIgnored private var demo = false
    /// For Indigo's own tags (Indigo 2026.1): its library and what each object carries.
    @ObservationIgnored public private(set) weak var indigo: IndigoStore?
    @ObservationIgnored private var syncedVersion = 0
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var inflight: Task<Void, Never>?
    @ObservationIgnored private var edits = 0
    /// Fields written by a newer build, kept and written back.
    @ObservationIgnored private var extra: [String: JSONValue] = [:]

    private struct File: Codable {
        var tags: [HomeTag] = []
        var assigned: [String: [String]] = [:]
        var categories: [TagCategory] = []
        var smart: [SmartDashboard] = []

        init() {}

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            tags = (try? box.decode([HomeTag].self, forKey: .tags)) ?? []
            assigned = (try? box.decode([String: [String]].self, forKey: .assigned)) ?? [:]
            categories = (try? box.decode([TagCategory].self, forKey: .categories)) ?? []
            smart = (try? box.decode([SmartDashboard].self, forKey: .smart)) ?? []
        }
    }

    private init() {}

    /// "Reset This Device's Connection" (round 5, security L4): the old house's tags are forgotten here
    /// and in the file, with the record of what was shared.
    public func forgetHouse() {
        guard !demo, let plugin, let indigo else { return }
        try? FileManager.default.removeItem(at: url)
        UserDefaults.standard.removeObject(forKey: "tagsSyncedVersion")
        UserDefaults.standard.removeObject(forKey: "tagsDirty")
        start(plugin: plugin, indigo: indigo)
    }

    public func start(plugin: CompanionPlugin, indigo: IndigoStore) {
        // A fetch or send begun for the other house drops its answer (round-2 review, startup L3).
        inflight?.cancel()
        inflight = nil
        generation += 1
        gate.clear()
        problem = nil
        self.plugin = plugin
        demo = indigo.isDemo
        self.indigo = indigo
        syncedVersion = demo ? 0 : UserDefaults.standard.integer(forKey: "tagsSyncedVersion")
        dirty = demo ? false : UserDefaults.standard.bool(forKey: "tagsDirty")
        if !((try? Data(contentsOf: url)).map(read) ?? false) {
            // No file, or one that can't be read: fetch the shared copy before sending anything, so a
            // lost file can't replace everyone's tags with an empty set (stability review, 16 November 2026).
            tags = []; assigned = [:]; categories = []; smart = []; extra = [:]
            syncedVersion = 0
            dirty = false
        }
    }

    // MARK: Reading

    public func tag(_ id: String) -> HomeTag? { tags.first { $0.id == id } }

    /// Sorted by type, then name, as lists show them.
    public var sortedTags: [HomeTag] {
        tags.sorted {
            if $0.type != $1.type { return $0.type.isEmpty ? false : ($1.type.isEmpty ? true : $0.type < $1.type) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public var types: [String] {
        var seen: [String] = []
        for tag in sortedTags where !tag.type.isEmpty && !seen.contains(tag.type) { seen.append(tag.type) }
        return seen
    }

    public func tagIDs(_ thing: Tagged) -> Set<String> {
        Set((assigned[thing.key] ?? []).filter { id in tags.contains { $0.id == id } })
    }

    public func tags(_ thing: Tagged) -> [HomeTag] {
        let ids = tagIDs(thing)
        return sortedTags.filter { ids.contains($0.id) }
    }

    /// How many things carry a tag, for the manager.
    public func uses(_ tagID: String) -> Int { assigned.values.filter { $0.contains(tagID) }.count }

    public func category(_ id: String) -> TagCategory? { categories.first { $0.id == id } }
    public func smartDashboard(_ id: String) -> SmartDashboard? { smart.first { $0.id == id } }

    /// The devices a smart dashboard shows, among those Indigo has, by name.
    public func devices(for board: SmartDashboard, in indigo: IndigoStore) -> [IndigoDevice] {
        indigo.devices.values
            .filter { matches(board.rule, carried: carriedKeys(.device($0.id), device: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Puts a device on a smart dashboard by giving it the dashboard's tags (owner, 27 November 2026: it stays a
    /// tag dashboard): every one when the rule needs all of them, else the first. Indigo's tag where Indigo has
    /// one by that name, otherwise the app's.
    public func addDevice(_ id: Int, to board: SmartDashboard) {
        let wanted = board.rule.matchAll ? board.rule.tags : Array(board.rule.tags.prefix(1))
        for ruleID in wanted { give(ruleID, to: id, true) }
    }

    /// Takes a device off a smart dashboard by taking every one of the dashboard's tags off it.
    public func removeDevice(_ id: Int, from board: SmartDashboard) {
        for ruleID in board.rule.tags { give(ruleID, to: id, false) }
    }

    private func give(_ ruleID: String, to device: Int, _ on: Bool) {
        let isIndigoRule = ruleID.hasPrefix(Self.indigoPrefix)
        let key = isIndigoRule ? String(ruleID.dropFirst(Self.indigoPrefix.count)) : tag(ruleID).map(key(of:))
        var handled = false
        if let key, !key.hasPrefix("app:"), let indigo, indigo.tagLibrary?[key] != nil {
            let carries = indigo.devices[device]?.indigoTags.contains(key) ?? false
            if on != carries { indigo.setIndigoTag(key, on: .device(device), on) }
            handled = true
        }
        guard !isIndigoRule, tag(ruleID) != nil else { return }
        var ids = tagIDs(.device(device))
        if on { if handled { return }; ids.insert(ruleID) } else { ids.remove(ruleID) }
        set(ids, on: .device(device))
    }

    /// The dashboards and smart dashboards a category lists.
    public func members(of category: TagCategory, screens: [ScreenDocument]) -> (screens: [ScreenDocument], smart: [SmartDashboard]) {
        (screens.filter { matches(category.rule, carried: carriedKeys(.screen($0.id))) },
         smart.filter { matches(category.rule, carried: carriedKeys(.smart($0.id))) })
    }

    // MARK: Indigo's own tags, merged with the app's by name

    // Indigo 2026.1 has tags of its own, one library for the whole house. Indigo things (devices for now;
    // variables, action groups and schedules carry them too) use Indigo's; app things (dashboards, smart
    // dashboards) can't carry Indigo's and keep the app's. Rules (categories, smart dashboards) may name
    // either: an app tag by its id, an Indigo tag as "indigo:<name>". Matching is by name, in Indigo's
    // grammar, so the app tag "Master Bedroom" and the Indigo tag "master-bedroom" are the same tag.

    public static let indigoPrefix = "indigo:"

    /// The name a tag is matched by: Indigo's grammar when the name converts, else the app tag's own id.
    public func key(of tag: HomeTag) -> String { IndigoTag.convert(tag.name) ?? "app:\(tag.id)" }

    /// The keys a rule follows.
    public func ruleKeys(_ rule: TagRule) -> [String] {
        rule.tags.compactMap { id in
            if id.hasPrefix(Self.indigoPrefix) { return String(id.dropFirst(Self.indigoPrefix.count)) }
            return tag(id).map(key(of:))
        }
    }

    /// The keys a thing carries: its app tags, and for a device its Indigo tags.
    public func carriedKeys(_ thing: Tagged, device: IndigoDevice? = nil) -> Set<String> {
        var keys = Set(tags(thing).map(key(of:)))
        if case .device(let id) = thing, let device = device ?? indigo?.devices[id] {
            keys.formUnion(device.indigoTags)
        }
        return keys
    }

    public func matches(_ rule: TagRule, carried: Set<String>) -> Bool {
        let wanted = ruleKeys(rule)
        guard !wanted.isEmpty else { return false }
        return rule.matchAll ? wanted.allSatisfy(carried.contains) : wanted.contains(where: carried.contains)
    }

    /// A tag as a rule's picker offers it: Indigo's, the app's, or both under one name.
    public struct Entry: Identifiable {
        public let key: String
        public var app: HomeTag?
        public var indigo: IndigoTag?
        public var id: String { key }
        public var name: String { indigo?.name ?? app?.name ?? key }
        public var type: String { app?.type ?? "" }

        public init(key: String, app: HomeTag? = nil, indigo: IndigoTag? = nil) {
            self.key = key
            self.app = app
            self.indigo = indigo
        }
    }

    /// Every tag a rule can follow: the Indigo library's and the app's, merged by name.
    public var entries: [Entry] {
        var byKey: [String: Entry] = [:]
        for tag in (indigo?.tagLibrary ?? [:]).values { byKey[tag.name] = Entry(key: tag.name, indigo: tag) }
        for tag in sortedTags {
            let key = key(of: tag)
            if byKey[key] == nil { byKey[key] = Entry(key: key, app: tag) } else if byKey[key]?.app == nil { byKey[key]?.app = tag }
        }
        return byKey.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The id a rule stores for a key: Indigo's when its library has it, else the app tag's.
    public func ruleID(forKey key: String) -> String? {
        if indigo?.tagLibrary?[key] != nil { return Self.indigoPrefix + key }
        return sortedTags.first { self.key(of: $0) == key }.map(\.id)
    }

    /// A rule tag's name, for describing a rule.
    public func ruleTagName(_ id: String) -> String? {
        if id.hasPrefix(Self.indigoPrefix) { return String(id.dropFirst(Self.indigoPrefix.count)) }
        return tag(id)?.name
    }

    // MARK: Moving the app's tags on Indigo things to Indigo

    /// What "Move Tags to Indigo" would do: shown to the admin first, done only on confirmation.
    public struct MovePlan {
        public struct Give: Hashable {
            public let deviceID: Int; public let tagID: String; public let name: String

            public init(deviceID: Int, tagID: String, name: String) {
                self.deviceID = deviceID
                self.tagID = tagID
                self.name = name
            }
        }
        /// Names to add to Indigo's library, with the app tags they come from.
        public var create: [(name: String, from: [String])] = []
        /// Each app tag on a device, as the Indigo tag it becomes (some the device may already carry).
        public var give: [Give] = []
        /// App tags on devices whose names have no letters, so they can't become Indigo tags.
        public var unconvertible: [HomeTag] = []
        public var isEmpty: Bool { give.isEmpty && unconvertible.isEmpty }

        public init(create: [(name: String, from: [String])] = [], give: [Give] = [], unconvertible: [HomeTag] = []) {
            self.create = create
            self.give = give
            self.unconvertible = unconvertible
        }
    }

    public func movePlan() -> MovePlan {
        guard let indigo, let library = indigo.tagLibrary else { return MovePlan() }
        var plan = MovePlan()
        var newNames: [String: [String]] = [:]
        var stuck: [String: HomeTag] = [:]
        for (key, ids) in assigned where key.hasPrefix("device:") {
            guard let deviceID = Int(key.dropFirst("device:".count)), indigo.devices[deviceID] != nil else { continue }
            for id in ids {
                guard let tag = tag(id) else { continue }
                guard let name = IndigoTag.convert(tag.name) else { stuck[tag.id] = tag; continue }
                plan.give.append(.init(deviceID: deviceID, tagID: tag.id, name: name))
                if library[name] == nil, !(newNames[name]?.contains(tag.name) ?? false) { newNames[name, default: []].append(tag.name) }
            }
        }
        plan.create = newNames.map { ($0.key, $0.value.sorted()) }.sorted { $0.name < $1.name }
        plan.give.sort { ($0.name, $0.deviceID) < ($1.name, $1.deviceID) }
        plan.unconvertible = stuck.values.sorted { $0.name < $1.name }
        return plan
    }

    /// After Indigo shows a device carrying the Indigo tag, the app tag comes off that device, and rules
    /// naming the app tag name the Indigo tag instead (matching is by name, so nothing shown changes). The
    /// app tag itself stays: dashboards may still carry it.
    public func finishMove(_ give: MovePlan.Give) {
        guard indigo?.devices[give.deviceID]?.indigoTags.contains(give.name) == true else { return }
        let key = Tagged.device(give.deviceID).key
        assigned[key]?.removeAll { $0 == give.tagID }
        if assigned[key]?.isEmpty == true { assigned[key] = nil }
        let indigoID = Self.indigoPrefix + give.name
        for index in categories.indices { categories[index].rule.tags = Self.swap(categories[index].rule.tags, give.tagID, indigoID) }
        for index in smart.indices { smart[index].rule.tags = Self.swap(smart[index].rule.tags, give.tagID, indigoID) }
        changed()
    }

    private static func swap(_ ids: [String], _ old: String, _ new: String) -> [String] {
        guard ids.contains(old) else { return ids }
        var out: [String] = []
        for id in ids { let next = id == old ? new : id; if !out.contains(next) { out.append(next) } }
        return out
    }

    /// Takes one app tag off one thing (the device chooser's "older app tags").
    public func remove(_ tagID: String, from thing: Tagged) {
        var ids = tagIDs(thing)
        guard ids.remove(tagID) != nil else { return }
        set(ids, on: thing)
    }

    // MARK: Changing

    @discardableResult
    public func makeTag(_ name: String, type: String = "") -> HomeTag? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let same = tags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) { return same }
        let tag = HomeTag(name: trimmed, type: type.trimmingCharacters(in: .whitespacesAndNewlines))
        tags.append(tag)
        changed()
        return tag
    }

    public func update(_ tag: HomeTag) {
        guard let index = tags.firstIndex(where: { $0.id == tag.id }) else { return }
        var tidy = tag
        tidy.name = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
        tidy.type = tag.type.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tidy.name.isEmpty, tidy != tags[index] else { return }
        tags[index] = tidy
        changed()
    }

    /// Deletes a tag everywhere: from everything carrying it and from every category and smart dashboard.
    public func deleteTag(_ id: String) {
        tags.removeAll { $0.id == id }
        for key in Array(assigned.keys) {
            assigned[key]?.removeAll { $0 == id }
            if assigned[key]?.isEmpty == true { assigned[key] = nil }
        }
        for index in categories.indices { categories[index].rule.tags.removeAll { $0 == id } }
        for index in smart.indices { smart[index].rule.tags.removeAll { $0 == id } }
        changed()
    }

    public func set(_ tagIDs: Set<String>, on thing: Tagged) {
        let ordered = sortedTags.map(\.id).filter(tagIDs.contains)
        guard ordered != (assigned[thing.key] ?? []) else { return }
        assigned[thing.key] = ordered.isEmpty ? nil : ordered
        changed()
    }

    public func toggle(_ tagID: String, on thing: Tagged) {
        var ids = tagIDs(thing)
        if ids.contains(tagID) { ids.remove(tagID) } else { ids.insert(tagID) }
        set(ids, on: thing)
    }

    public func save(_ category: TagCategory) {
        if let index = categories.firstIndex(where: { $0.id == category.id }) { categories[index] = category } else { categories.append(category) }
        changed()
    }

    public func deleteCategory(_ id: String) {
        categories.removeAll { $0.id == id }
        changed()
    }

    public func moveCategories(from source: IndexSet, to destination: Int) {
        categories.move(fromOffsets: source, toOffset: destination)
        changed()
    }

    public func save(_ board: SmartDashboard) {
        if let index = smart.firstIndex(where: { $0.id == board.id }) { smart[index] = board } else { smart.append(board) }
        changed()
    }

    /// A duplicated dashboard's tags: the same as the one it was copied from.
    public func copyTags(from original: Tagged, to copy: Tagged) {
        guard let ids = assigned[original.key], !ids.isEmpty else { return }
        assigned[copy.key] = ids
        changed()
    }

    /// A copy of a smart dashboard: its rule, what it shows and how, under a new id and name, with its tags.
    @discardableResult
    public func duplicateSmart(_ board: SmartDashboard, named name: String) -> SmartDashboard {
        var copy = board
        copy.id = UUID().uuidString
        copy.name = name
        save(copy)
        copyTags(from: .smart(board.id), to: .smart(copy.id))
        return copy
    }

    public func deleteSmart(_ id: String) {
        smart.removeAll { $0.id == id }
        assigned[Tagged.smart(id).key] = nil
        changed()
    }

    private func changed() {
        write()
        edits += 1
        dirty = true
        gate.clear()        // a new change is worth sending again, even after a refusal
        if !demo { UserDefaults.standard.set(true, forKey: "tagsDirty") }   // the demo house never touches the real house's sharing state
        reconcile()
    }

    // MARK: The file

    private var encoded: Data {
        var fields = extra
        let encoder = JSONEncoder()
        func value<T: Encodable>(_ thing: T) -> JSONValue {
            (try? JSONDecoder().decode(JSONValue.self, from: encoder.encode(thing))) ?? .null
        }
        fields["tags"] = value(tags)
        fields["assigned"] = value(assigned)
        fields["categories"] = value(categories)
        fields["smart"] = value(smart)
        return (try? encoder.encode(JSONValue.object(fields))) ?? Data("{}".utf8)
    }

    @discardableResult
    private func read(_ data: Data) -> Bool {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return false }
        tags = file.tags
        assigned = file.assigned
        categories = file.categories
        smart = file.smart
        let known: Set<String> = ["tags", "assigned", "categories", "smart"]
        extra = ((try? JSONDecoder().decode(JSONValue.self, from: data))?.object ?? [:]).filter { !known.contains($0.key) }
        return true
    }

    private func write() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoded.write(to: url, options: .atomic)
    }

    private var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(demo ? "Tags Demo" : "Tags", isDirectory: true).appendingPathComponent("tags.json")
    }

    // MARK: Sharing through the plugin

    /// A change made here that hasn't reached the plugin yet: tried again every 30 seconds and when the
    /// app comes back to the front (`HouseSyncRetry`).
    /// A change the plugin refused for good isn't retried by itself (`ShareGate`).
    public var hasUnsent: Bool { dirty && !demo && !gate.isRefused }

    /// The change waiting here was refused by the plugin (in its words), or nil.
    public var refusal: String? { refusalShown }
    @ObservationIgnored private var gate = ShareGate() {
        didSet { if refusalShown != gate.refusal { refusalShown = gate.refusal } }
    }
    private var refusalShown: String?
    /// Moves on every `start`, so an answer for the house that was left is dropped.
    @ObservationIgnored private var generation = 0

    /// "Discard My Change": drops the refused change and takes the shared copy again.
    public func discardUnsent() {
        guard !demo else { return }
        gate.clear()
        problem = nil
        guard plugin != nil else {
            settle(syncedVersion)
            problem = ShareGate.noSharedCopyText(what: "tags")
            return
        }
        // Whether there is a shared copy is the plugin's own answer, not its status, which can be missing
        // for a moment (round-4 review, correctness L5). With none, the change stays here and says so.
        settle(0)
        let round = generation
        Task {
            await inflight?.value
            guard round == generation, await fetch(round), round == generation else { return }
            if syncedVersion == 0 { problem = ShareGate.noSharedCopyText(what: "tags") }
        }
    }

    /// Brings this device and the Indigo Mac into step. Does nothing without the plugin.
    public func reconcile() {
        guard let plugin, !demo, plugin.isAvailable, inflight == nil else { return }
        let theirs = plugin.status?.versions["doc.tags.all"] ?? 0
        guard gate.step(dirty: dirty, theirs: theirs, synced: syncedVersion) != .none else { return }
        let round = generation
        inflight = Task {
            var rounds = 0
            var failed = false
            repeat {
                rounds += 1
                failed = !(dirty ? await send(round, theirs: theirs) : await fetch(round))
            } while dirty && rounds < 5 && !failed && round == generation && !gate.isRefused
            if round == generation { inflight = nil }
        }
    }

    /// False when it failed (or belongs to a house that has since been left).
    private func fetch(_ round: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let doc = try await plugin.doc(kind: "tags", id: "all")
            guard round == generation, !Task.isCancelled else { return false }
            guard edits == before else { return true }
            if !doc.json.isEmpty, read(Data(doc.json.utf8)) { write() }
            settle(doc.version)
            if !gate.isRefused { problem = nil }
            return true
        } catch {
            guard round == generation else { return false }
            problem = error.localizedDescription
            return false
        }
    }

    private func send(_ round: Int, theirs: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let json = String(decoding: encoded, as: UTF8.self)
            let result = try await plugin.saveDoc(kind: "tags", id: "all", json: json, baseVersion: syncedVersion)
            guard round == generation, !Task.isCancelled else { return false }
            gate.clear()
            switch result {
            case .saved(let version):
                problem = nil
                settle(version, stillDirty: edits != before)
            case .conflict(let version, let theirJSON):
                if read(Data(theirJSON.utf8)) { write() }
                settle(version)
                problem = "Tags were changed on another device at the same time. Theirs were kept; check yours."
            case .kept(let version, let theirJSON, let reason):
                if read(Data(theirJSON.utf8)) { write() }
                settle(version)
                problem = reason
            }
            return true
        } catch {
            guard round == generation else { return false }
            if let message = CompanionPlugin.finalRefusal(error) {
                if gate.refused(message, theirs: theirs) {
                    gate.clear()
                    settle(0)
                    if await fetch(round) { problem = ShareGate.replacedText(message, what: "tags") }
                } else {
                    problem = ShareGate.refusedText(message, what: "tags")
                }
            } else {
                problem = error.localizedDescription
            }
            return false
        }
    }

    private func settle(_ version: Int, stillDirty: Bool = false) {
        syncedVersion = version
        dirty = stillDirty
        guard !demo else { return }
        UserDefaults.standard.set(version, forKey: "tagsSyncedVersion")
        UserDefaults.standard.set(stillDirty, forKey: "tagsDirty")
    }
}
