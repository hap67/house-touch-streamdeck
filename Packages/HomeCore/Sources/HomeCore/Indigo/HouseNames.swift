import Foundation
import Observation

/// Names the family uses that differ from Indigo's: an alias for a device ("Great Room Outlet - under
/// clock" is the Christmas Tree), and which Indigo device folders are not rooms ("Shades", "WeatherCat").
/// One small file kept on the device and shared through the plugin (document kind `names`), like profiles.
@MainActor
@Observable
public final class HouseNames {
    public static let shared = HouseNames()

    public private(set) var aliases: [Int: String] = [:]
    public private(set) var notRooms: Set<Int> = []
    /// Variables, and whole variable folders, that are Indigo's inner workings and not for the family.
    public private(set) var hiddenVariables: Set<Int> = []
    public private(set) var hiddenVariableFolders: Set<Int> = []
    /// Network TVs whose own volume control is shown. Hidden unless listed: where a receiver does the
    /// sound the TV's volume does nothing useful.
    public private(set) var tvVolume: Set<Int> = []
    /// What each device is, as a person confirmed it ("What is this?", owner's rule of 18 November 2026:
    /// ask, don't guess), by device id. Shared like aliases; used before any guess (`DeviceKinds`).
    public private(set) var kinds: [Int: DeviceStyle] = [:]
    /// Buttons someone marked as not working on an A/V device's automatic remote (`DeviceRemote`), by device
    /// id: the Remote Button commands ("send:VOLUMEUP", "input:HDMI_2") left off it, for everyone.
    public private(set) var hiddenButtons: [Int: Set<String>] = [:]
    /// Which Indigo device folder a dashboard, plan, remote or smart dashboard belongs to, for the sidebar
    /// grouped by Indigo folders (owner, 27 November 2026), by `Tagged.key`. A device is in its own folder.
    public private(set) var itemFolders: [String: Int] = [:]
    /// The Batteries page (owner, 27 November 2026): a group chosen for a device by a person, by device id, and
    /// the devices left off the page (mains-powered ones that report a battery, say). Shared for the house.
    public private(set) var batteryGroups: [Int: String] = [:]
    public private(set) var batteryHidden: Set<Int> = []
    public private(set) var problem: String?

    @ObservationIgnored private var plugin: CompanionPlugin?
    @ObservationIgnored private weak var indigo: IndigoStore?
    @ObservationIgnored private var demo = false
    @ObservationIgnored private var syncedVersion = 0
    @ObservationIgnored private var dirty = false
    /// The send or fetch under way, if any.
    @ObservationIgnored private var inflight: Task<Void, Never>?
    /// Counts changes made on this device, so a send knows whether more arrived while it was away.
    @ObservationIgnored private var edits = 0
    /// Moves on every `start`: a fetch or send begun for the other house (the real house's fetch still
    /// away when the demo house starts) drops its answer instead of writing it into this house's file.
    @ObservationIgnored private var generation = 0

    /// The shared document. Read leniently (a missing list or one bad entry loses only that entry), and
    /// fields this build doesn't know are kept in `extra` and written back, so a newer build's field
    /// (as `tvVolume` and `kinds` were) isn't wiped for everyone when this device saves.
    struct File: Codable {
        var aliases: [String: String] = [:]
        var notRooms: [Int] = []
        var hiddenVariables: [Int]? = nil
        var hiddenVariableFolders: [Int]? = nil
        var tvVolume: [Int]? = nil
        var kinds: [String: String]? = nil
        var hiddenButtons: [String: [String]]? = nil
        var itemFolders: [String: Int]? = nil
        var batteryGroups: [String: String]? = nil
        var batteryHidden: [Int]? = nil
        var extra: [String: JSONValue] = [:]

        enum CodingKeys: String, CodingKey, CaseIterable {
            case aliases, notRooms, hiddenVariables, hiddenVariableFolders, tvVolume, kinds, hiddenButtons, itemFolders, batteryGroups, batteryHidden
        }
    }

    private init() {}

    public func start(plugin: CompanionPlugin, indigo: IndigoStore) {
        inflight?.cancel()
        inflight = nil
        generation += 1
        problem = nil
        fetchProblem = nil
        gate.clear()
        self.plugin = plugin
        self.indigo = indigo
        demo = indigo.isDemo
        let defaults = UserDefaults.standard
        syncedVersion = demo ? 0 : defaults.integer(forKey: "namesSyncedVersion")
        dirty = demo ? false : defaults.bool(forKey: "namesDirty")
        if let data = try? Data(contentsOf: url), let file = File(data: data) {
            apply(file)
        } else {
            // No file, or one that can't be read: what this device remembers sharing is gone, so the
            // shared copy is fetched before anything is sent. Otherwise the next change here would
            // replace everyone's names with a near-empty set (stability review, 16 November 2026).
            // Emptied too, so the real house's names don't carry into the demo house or back.
            apply(File())
            syncedVersion = 0
            dirty = false
        }
    }

    /// "Reset This Device's Connection" (round 5, security L4): the old house's names, hidden variables
    /// and folders that aren't rooms are forgotten here and in the file, with the record of what was
    /// shared; the next house's arrive through its plugin.
    public func forgetHouse() {
        guard !demo, let plugin, let indigo else { return }
        try? FileManager.default.removeItem(at: url)
        UserDefaults.standard.removeObject(forKey: "namesSyncedVersion")
        UserDefaults.standard.removeObject(forKey: "namesDirty")
        start(plugin: plugin, indigo: indigo)
        indigo.namesChanged()
    }

    public func alias(for id: Int) -> String? { aliases[id] }

    /// A change made here that hasn't reached the plugin yet: the app tries again every 30 seconds and
    /// when it comes back to the front (`HouseSyncRetry`).
    /// A change the plugin refused for good isn't retried by itself (`ShareGate`).
    public var hasUnsent: Bool { dirty && !demo && !gate.isRefused }

    /// Sets, or with an empty name removes, what a device is called in the app. Indigo's own name is untouched.
    public func setAlias(_ name: String, for id: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { aliases[id] = nil } else { aliases[id] = trimmed }
        changed()
    }

    public func isRoom(_ folder: Int) -> Bool { !notRooms.contains(folder) }

    public func setRoom(_ folder: Int, _ isRoom: Bool) {
        if isRoom { notRooms.remove(folder) } else { notRooms.insert(folder) }
        changed()
    }

    /// Several folders at once (Folders to Show's Select All / Select None), saved and shared once.
    public func setRooms(_ folders: [Int], _ isRoom: Bool) {
        if isRoom { notRooms.subtract(folders) } else { notRooms.formUnion(folders) }
        changed()
    }

    /// Hidden by itself or by its folder. The app's own variables are hidden separately.
    public func isHidden(_ variable: IndigoVariable) -> Bool {
        hiddenVariables.contains(variable.id) || (variable.folderId != 0 && hiddenVariableFolders.contains(variable.folderId))
    }

    public func setHidden(variable id: Int, _ hidden: Bool) {
        if hidden { hiddenVariables.insert(id) } else { hiddenVariables.remove(id) }
        changed()
    }

    public func setHidden(variableFolder id: Int, _ hidden: Bool) {
        if hidden { hiddenVariableFolders.insert(id) } else { hiddenVariableFolders.remove(id) }
        changed()
    }

    public func setTVVolume(_ id: Int, shown: Bool) {
        if shown { tvVolume.insert(id) } else { tvVolume.remove(id) }
        changed()
    }

    private var file: File {
        File(aliases: Dictionary(uniqueKeysWithValues: aliases.map { (String($0.key), $0.value) }),
             notRooms: notRooms.sorted(), hiddenVariables: hiddenVariables.sorted(),
             hiddenVariableFolders: hiddenVariableFolders.sorted(), tvVolume: tvVolume.sorted(),
             // Always written, empty or not: the plugin keeps a stored field a save leaves out (for
             // builds that don't know it), so leaving it out would never clear the last one.
             kinds: Dictionary(uniqueKeysWithValues: kinds.map { (String($0.key), $0.value.rawValue) }),
             hiddenButtons: Dictionary(uniqueKeysWithValues: hiddenButtons.map { (String($0.key), $0.value.sorted()) }),
             itemFolders: itemFolders,
             batteryGroups: Dictionary(uniqueKeysWithValues: batteryGroups.map { (String($0.key), $0.value) }),
             batteryHidden: batteryHidden.sorted(),
             extra: extra)
    }

    /// The shared document's fields this build doesn't know, written back unchanged.
    @ObservationIgnored private var extra: [String: JSONValue] = [:]

    private func apply(_ file: File) {
        extra = file.extra
        var table: [Int: String] = [:]
        for (key, value) in file.aliases { if let id = Int(key), !value.isEmpty { table[id] = value } }
        aliases = table
        notRooms = Set(file.notRooms)
        hiddenVariables = Set(file.hiddenVariables ?? [])
        hiddenVariableFolders = Set(file.hiddenVariableFolders ?? [])
        tvVolume = Set(file.tvVolume ?? [])
        var confirmed: [Int: DeviceStyle] = [:]
        for (key, value) in file.kinds ?? [:] {
            if let id = Int(key), let style = DeviceStyle(rawValue: value), style != .auto { confirmed[id] = style }
        }
        kinds = confirmed
        var buttons: [Int: Set<String>] = [:]
        for (key, list) in file.hiddenButtons ?? [:] {
            if let id = Int(key), !list.isEmpty { buttons[id] = Set(list) }
        }
        hiddenButtons = buttons
        itemFolders = file.itemFolders ?? [:]
        var groups: [Int: String] = [:]
        for (key, name) in file.batteryGroups ?? [:] { if let id = Int(key), !name.isEmpty { groups[id] = name } }
        batteryGroups = groups
        batteryHidden = Set(file.batteryHidden ?? [])
        DeviceKinds.set(confirmed)
        TVVolumeShown.set(tvVolume)
        DeviceAliases.set(table)
        indigo?.namesChanged()
    }

    /// The kind a person confirmed for a device, or nil (not confirmed).
    public func kind(of id: Int) -> DeviceStyle? { kinds[id] }

    /// Confirms what a device is; nil (or Automatic) takes the confirmation away, back to the app's guess.
    public func setKind(_ style: DeviceStyle?, for id: Int) {
        if let style, style != .auto { kinds[id] = style } else { kinds.removeValue(forKey: id) }
        changed()
    }

    /// The buttons left off a device's automatic remote.
    public func hiddenButtons(of id: Int) -> Set<String> { hiddenButtons[id] ?? [] }

    /// Leaves a button off a device's automatic remote for everyone, or puts it back.
    public func setButton(_ command: String, hidden: Bool, on id: Int) {
        var set = hiddenButtons[id] ?? []
        if hidden { set.insert(command) } else { set.remove(command) }
        hiddenButtons[id] = set.isEmpty ? nil : set
        changed()
    }

    /// Puts back every button left off a device's automatic remote.
    public func showAllButtons(on id: Int) {
        guard hiddenButtons[id] != nil else { return }
        hiddenButtons[id] = nil
        changed()
    }

    /// The Indigo folder a sidebar item is filed under: a device's own folder, else the one chosen for it.
    public func folder(of thing: Tagged, device: IndigoDevice? = nil) -> Int? {
        if case .folder(let id) = thing { return id }
        if case .device = thing, let device, device.folderId != 0 { return device.folderId }
        return itemFolders[thing.key]
    }

    /// Puts a device in a group of the Batteries page, or (nil) back in the group worked out for it.
    public func setBatteryGroup(_ name: String?, for id: Int) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        batteryGroups[id] = trimmed.isEmpty ? nil : trimmed
        changed()
    }

    /// Leaves a device off the Batteries page, or brings it back.
    public func setBatteryHidden(_ hidden: Bool, for id: Int) {
        if hidden { batteryHidden.insert(id) } else { batteryHidden.remove(id) }
        changed()
    }

    /// Files a dashboard, plan or remote under an Indigo folder, or (nil) under none.
    public func setFolder(_ folder: Int?, for thing: Tagged) {
        itemFolders[thing.key] = folder
        changed()
    }

    private func changed() {
        DeviceKinds.set(kinds)
        TVVolumeShown.set(tvVolume)
        DeviceAliases.set(aliases)
        indigo?.namesChanged()
        write()
        edits += 1
        dirty = true
        gate.clear()        // a new change is worth sending again, even after a refusal
        if !demo { UserDefaults.standard.set(true, forKey: "namesDirty") }   // the demo house never touches the real house's sharing state
        reconcile()
    }

    private func write() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(file).write(to: url, options: .atomic)
    }

    private var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(demo ? "Names Demo" : "Names", isDirectory: true).appendingPathComponent("names.json")
    }

    /// Nil when this device has the names the plugin says it holds now, or the house keeps none; else why not, in
    /// words to show. What people confirmed devices to be is in them, so a tag isn't turned on from here on last
    /// week's copy.
    public func notCurrent(_ plugin: CompanionPlugin) -> String? {
        if demo { return nil }
        guard let status = plugin.status else {
            // No plugin has ever published here; one that can't be read isn't "none".
            let published = plugin.indigo.variable(named: CompanionPlugin.changesVariable)?.value ?? ""
            return published.isEmpty ? nil : "What the House Touch plugin published in Indigo can\u{2019}t be read. Restart the plugin in Indigo."
        }
        let theirs = status.versions["doc.names.all"] ?? 0
        if theirs == 0 || theirs == syncedVersion { return nil }
        guard let fetchProblem else { return "This device is still reading the house\u{2019}s shared names. Try again in a moment." }
        // It doesn't get better by waiting: with the plugin switched off there is nobody to ask.
        return "This device doesn\u{2019}t have the house\u{2019}s shared names, which say what each device is, and couldn\u{2019}t get them from the House Touch plugin: \(fetchProblem) Check in Indigo that the plugin is switched on."
    }

    /// Why the last fetch failed, or nil when it didn't.
    @ObservationIgnored private var fetchProblem: String?

    /// Brings this device and the Indigo Mac into step. Does nothing without the plugin.
    public func reconcile() {
        guard let plugin, !demo, plugin.isAvailable, inflight == nil else { return }
        let theirs = plugin.status?.versions["doc.names.all"] ?? 0
        guard gate.step(dirty: dirty, theirs: theirs, synced: syncedVersion) != .none else { return }
        let round = generation
        inflight = Task {
            // Round again while changes keep arriving during a send, so none is left behind marked
            // as shared, as activities do (stability review, 16 November 2026).
            var rounds = 0
            var failed = false
            repeat {
                rounds += 1
                failed = !(dirty ? await send(round, theirs: theirs) : await fetch(round))
            } while dirty && rounds < 5 && !failed && round == generation && !gate.isRefused
            if round == generation { inflight = nil }
        }
    }

    /// The change waiting here was refused by the plugin (in its words), or nil.
    public var refusal: String? { refusalShown }
    @ObservationIgnored private var gate = ShareGate() {
        didSet { if refusalShown != gate.refusal { refusalShown = gate.refusal } }
    }
    /// Mirrors `gate.refusal`, observed.
    private var refusalShown: String?

    /// "Discard My Change": drops the refused change and takes the shared copy again.
    public func discardUnsent() {
        guard !demo else { return }
        gate.clear()
        problem = nil
        guard plugin != nil else {
            settle(syncedVersion)
            problem = ShareGate.noSharedCopyText(what: "names")
            return
        }
        // Whether there is a shared copy is the plugin's own answer, not its status, which can be missing
        // for a moment (round-4 review, correctness L5). With none, the change stays here and says so.
        settle(0)
        let round = generation
        Task {
            await inflight?.value
            guard round == generation, await fetch(round), round == generation else { return }
            if syncedVersion == 0 { problem = ShareGate.noSharedCopyText(what: "names") }
        }
    }

    /// False when it failed (or belongs to a house that has since been left).
    private func fetch(_ round: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let doc = try await plugin.doc(kind: "names", id: "all")
            guard round == generation, !Task.isCancelled else { return false }
            // A change made here while the fetch was away is not thrown away by it: the next round
            // sends it, and the plugin says if it clashes.
            guard edits == before else { return true }
            // A copy this build can't read is not settled on: the device would then send its own old
            // names at the plugin's version and replace everyone's.
            if !doc.json.isEmpty, !take(doc.json) {
                problem = Self.unreadable
                fetchProblem = Self.unreadable
                return false
            }
            fetchProblem = nil
            settle(doc.version)
            if !gate.isRefused { problem = nil }
            return true
        } catch {
            guard round == generation else { return false }
            problem = Self.failure(error)
            fetchProblem = error.localizedDescription
            return false
        }
    }

    private func send(_ round: Int, theirs: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let json = String(decoding: try JSONEncoder().encode(file), as: UTF8.self)
            let result = try await plugin.saveDoc(kind: "names", id: "all", json: json, baseVersion: syncedVersion)
            guard round == generation, !Task.isCancelled else { return false }
            gate.clear()
            switch result {
            case .saved(let version):
                problem = nil
                settle(version, stillDirty: edits != before)
            case .conflict(let version, let theirJSON):
                // Changed on another device at the same moment: theirs is kept, and we say so.
                guard take(theirJSON) else {
                    problem = Self.unreadable
                    return false
                }
                settle(version)
                problem = "Names were changed on another device at the same time. Theirs were kept; check yours."
            case .kept(let version, let theirJSON, let reason):
                guard take(theirJSON) else {
                    problem = Self.unreadable
                    return false
                }
                settle(version)
                problem = reason
            }
            return true
        } catch {
            guard round == generation else { return false }
            if let message = CompanionPlugin.finalRefusal(error) {
                if gate.refused(message, theirs: theirs) {
                    // Refused again after someone else saved: their newer copy comes in instead.
                    gate.clear()
                    settle(0)
                    if await fetch(round) { problem = ShareGate.replacedText(message, what: "names") }
                } else {
                    problem = ShareGate.refusedText(message, what: "names")
                }
            } else {
                problem = Self.failure(error)
            }
            return false
        }
    }

    private static func failure(_ error: Error) -> String {
        "Not shared with your other devices yet (\(error.localizedDescription)). House Touch tries again every 30 seconds."
    }

    private static let unreadable = "The names shared by your other devices can't be read by this version of House Touch. Nothing was changed; update the app."

    /// False when the shared copy couldn't be read, so nothing was applied.
    private func take(_ json: String) -> Bool {
        guard let file = File(data: Data(json.utf8)) else { return false }
        apply(file)
        write()
        return true
    }

    private func settle(_ version: Int, stillDirty: Bool = false) {
        syncedVersion = version
        dirty = stillDirty
        guard !demo else { return }
        UserDefaults.standard.set(version, forKey: "namesSyncedVersion")
        UserDefaults.standard.set(stillDirty, forKey: "namesDirty")
    }
}

extension HouseNames.File {
    /// Nil only when the data isn't a JSON object at all.
    init?(data: Data) {
        guard let file = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = file
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func object(_ key: CodingKeys) -> [String: JSONValue]? { (try? c.decodeIfPresent(JSONValue.self, forKey: key))??.object }
        func ids(_ key: CodingKeys) -> [Int]? {
            (try? c.decodeIfPresent(JSONValue.self, forKey: key))??.array?.compactMap { value in
                value.int.flatMap { Double($0) == value.double ? $0 : nil }   // whole numbers only
            }
        }
        aliases = (object(.aliases) ?? [:]).compactMapValues(\.string)
        notRooms = ids(.notRooms) ?? []
        hiddenVariables = ids(.hiddenVariables)
        hiddenVariableFolders = ids(.hiddenVariableFolders)
        tvVolume = ids(.tvVolume)
        kinds = object(.kinds)?.compactMapValues(\.string)
        hiddenButtons = object(.hiddenButtons)?.compactMapValues { $0.array?.compactMap(\.string) }
        itemFolders = object(.itemFolders)?.compactMapValues(\.int)
        batteryGroups = object(.batteryGroups)?.compactMapValues(\.string)
        batteryHidden = ids(.batteryHidden)
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(aliases, forKey: .aliases)
        try c.encode(notRooms, forKey: .notRooms)
        try c.encodeIfPresent(hiddenVariables, forKey: .hiddenVariables)
        try c.encodeIfPresent(hiddenVariableFolders, forKey: .hiddenVariableFolders)
        try c.encodeIfPresent(tvVolume, forKey: .tvVolume)
        try c.encodeIfPresent(kinds, forKey: .kinds)
        try c.encodeIfPresent(hiddenButtons, forKey: .hiddenButtons)
        try c.encodeIfPresent(itemFolders, forKey: .itemFolders)
        try c.encodeIfPresent(batteryGroups, forKey: .batteryGroups)
        try c.encodeIfPresent(batteryHidden, forKey: .batteryHidden)
        try UnknownKeys.write(extra, to: encoder)
    }
}

/// The alias table where a device's `name` can read it from anywhere (names are read off the main thread too).
/// Which network TVs show their own volume, readable from anywhere (see `HouseNames.tvVolume`).
public enum TVVolumeShown {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var ids: Set<Int> = []

    public static func set(_ new: Set<Int>) {
        lock.lock(); ids = new; lock.unlock()
    }

    public static func contains(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.contains(id)
    }
}

public enum DeviceAliases {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [Int: String] = [:]

    public static func set(_ new: [Int: String]) {
        lock.lock(); table = new; lock.unlock()
    }

    public static func name(for id: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        return table[id]
    }
}

/// The confirmed kinds where `DeviceStyle.resolved(for:)` can read them from anywhere (see `HouseNames.kinds`).
public enum DeviceKinds {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [Int: DeviceStyle] = [:]

    public static func set(_ new: [Int: DeviceStyle]) {
        lock.lock(); table = new; lock.unlock()
    }

    public static func kind(for id: Int) -> DeviceStyle? {
        lock.lock(); defer { lock.unlock() }
        return table[id]
    }
}
