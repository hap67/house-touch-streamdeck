import Foundation
import Observation

/// The house's dashboard themes (`ThemeDocument`): one small file on the device, shared through the plugin as
/// document kind `themes` (id `all`), the way `HouseNames` shares names. Without the plugin the themes stay
/// on this device. The demo house keeps a file of its own and never shares.
@MainActor
@Observable
public final class ThemeStore {
    public static let shared = ThemeStore()

    public private(set) var document = ThemeDocument()
    public private(set) var problem: String?

    /// Developer mode: say day or night outright for themes (nil follows Indigo). Not saved. Launch with
    /// `-IndigoHomeThemeNight on` or `off` for simulator checks.
    public var developerNight: Bool? = {
        switch ThemeStore.launchValue("-IndigoHomeThemeNight") {
        case "on", "yes", "true": return true
        case "off", "no", "false": return false
        default: return nil
        }
    }()
    /// Developer mode: show this theme in place of the house default. Not saved. Launch with
    /// `-IndigoHomeTheme wallPanel` (any built-in's id) for screenshots.
    public var developerHouseTheme: String? = ThemeStore.launchValue("-IndigoHomeTheme")

    nonisolated private static func launchValue(_ flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    @ObservationIgnored private var plugin: CompanionPlugin?
    @ObservationIgnored private var demo = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var syncedVersion = 0
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var inflight: Task<Void, Never>?
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var generation = 0

    private init() {}

    public func start(plugin: CompanionPlugin, demo: Bool) {
        inflight?.cancel()
        inflight = nil
        generation += 1
        problem = nil
        gate.clear()
        self.plugin = plugin
        self.demo = demo
        started = true
        let defaults = UserDefaults.standard
        syncedVersion = demo ? 0 : defaults.integer(forKey: "themesSyncedVersion")
        dirty = demo ? false : defaults.bool(forKey: "themesDirty")
        if let data = try? Data(contentsOf: url), let doc = ThemeDocument(data: data) {
            document = doc
        } else {
            // No file: the shared copy is fetched before anything is sent (as names).
            document = ThemeDocument()
            syncedVersion = 0
            dirty = false
        }
    }

    /// "Reset This Device's Connection": the old house's themes are forgotten here.
    public func forgetHouse() {
        guard !demo, let plugin else { return }
        try? FileManager.default.removeItem(at: url)
        UserDefaults.standard.removeObject(forKey: "themesSyncedVersion")
        UserDefaults.standard.removeObject(forKey: "themesDirty")
        start(plugin: plugin, demo: false)
    }

    // MARK: Reading

    public func theme(_ id: String) -> DashboardTheme? { document.theme(id) }
    public var allThemes: [DashboardTheme] { document.allThemes }
    public var customThemes: [DashboardTheme] { document.allThemes.filter { !$0.isBuiltIn } }
    public func exists(_ id: String) -> Bool { document.theme(id) != nil }

    /// The theme shown for a dashboard (or nil for none) with this profile in use, by day or night.
    public func resolve(dashboard: ScreenDocument?, profile: UUID?, isNight: Bool, increaseContrast: Bool) -> DashboardTheme {
        let levels = ThemeLevels(
            dashboard: dashboard?.theme, dashboardNight: dashboard?.nightTheme,
            profile: profile.flatMap { document.profiles[$0] }, profileNight: profile.flatMap { document.profileNights[$0] },
            house: developerHouseTheme ?? document.houseDefault, houseNight: developerHouseTheme == nil ? document.houseNight : nil)
        let id = ThemeResolver.resolve(levels, isNight: isNight, increaseContrast: increaseContrast, exists: exists)
        return theme(id) ?? BuiltInThemes.standard
    }

    public func profileTheme(_ profile: UUID) -> String? { document.profiles[profile] }
    public func profileNightTheme(_ profile: UUID) -> String? { document.profileNights[profile] }

    // MARK: Changing (the views check who may)

    public func setHouseDefault(_ id: String?) { change { $0.houseDefault = id } }
    public func setHouseNight(_ id: String?) { change { $0.houseNight = id } }

    public func setProfileTheme(_ id: String?, for profile: UUID) { change { $0.profiles[profile] = id } }
    public func setProfileNightTheme(_ id: String?, for profile: UUID) { change { $0.profileNights[profile] = id } }

    /// Saves a custom theme (new or changed). Refused (false) for a built-in's id or a theme whose words
    /// would be hard to read (`DashboardTheme.contrastProblems`).
    @discardableResult
    public func save(_ theme: DashboardTheme) -> Bool {
        guard !theme.isBuiltIn, theme.contrastProblems.isEmpty else { return false }
        var theme = theme
        theme.name = theme.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if theme.name.isEmpty { theme.name = "My Theme" }
        change { doc in
            if let index = doc.themes.firstIndex(where: { $0.id == theme.id }) { doc.themes[index] = theme }
            else { doc.themes.append(theme) }
        }
        return true
    }

    /// Deletes a custom theme. The house and profiles that chose it go back to the next level; dashboards
    /// that name it do the same when shown (a missing theme passes the choice down).
    public func delete(_ id: String) {
        guard !BuiltInThemes.ids.contains(id) else { return }
        change { doc in
            doc.themes.removeAll { $0.id == id }
            if doc.houseDefault == id { doc.houseDefault = nil }
            if doc.houseNight == id { doc.houseNight = nil }
            doc.profiles = doc.profiles.filter { $0.value != id }
            doc.profileNights = doc.profileNights.filter { $0.value != id }
        }
    }

    /// A name not yet used: "Wall Panel Copy", "Wall Panel Copy 2".
    public func unusedName(_ base: String) -> String {
        let names = Set(allThemes.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    private func change(_ work: (inout ThemeDocument) -> Void) {
        var doc = document
        work(&doc)
        guard doc != document else { return }
        document = doc
        write()
        edits += 1
        dirty = true
        gate.clear()
        if !demo { UserDefaults.standard.set(true, forKey: "themesDirty") }
        reconcile()
    }

    private func write() {
        guard started else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? document.encoded().write(to: url, options: .atomic)
    }

    private var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(demo ? "Themes Demo" : "Themes", isDirectory: true).appendingPathComponent("themes.json")
    }

    // MARK: Sharing (as HouseNames)

    public var hasUnsent: Bool { dirty && !demo && !gate.isRefused }

    public var refusal: String? { refusalShown }
    @ObservationIgnored private var gate = ShareGate() {
        didSet { if refusalShown != gate.refusal { refusalShown = gate.refusal } }
    }
    private var refusalShown: String?

    public func reconcile() {
        guard let plugin, !demo, plugin.isAvailable, inflight == nil else { return }
        let theirs = plugin.status?.versions["doc.themes.all"] ?? 0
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

    /// "Discard My Change": drops the refused change and takes the shared copy again.
    public func discardUnsent() {
        guard !demo else { return }
        gate.clear()
        problem = nil
        guard plugin != nil else {
            settle(syncedVersion)
            problem = ShareGate.noSharedCopyText(what: "themes")
            return
        }
        settle(0)
        let round = generation
        Task {
            await inflight?.value
            guard round == generation, await fetch(round), round == generation else { return }
            if syncedVersion == 0 { problem = ShareGate.noSharedCopyText(what: "themes") }
        }
    }

    private func fetch(_ round: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let doc = try await plugin.doc(kind: "themes", id: "all")
            guard round == generation, !Task.isCancelled else { return false }
            guard edits == before else { return true }
            if !doc.json.isEmpty { take(doc.json) }
            settle(doc.version)
            if !gate.isRefused { problem = nil }
            return true
        } catch {
            guard round == generation else { return false }
            problem = Self.failure(error)
            return false
        }
    }

    private func send(_ round: Int, theirs: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let json = String(decoding: try document.encoded(), as: UTF8.self)
            let result = try await plugin.saveDoc(kind: "themes", id: "all", json: json, baseVersion: syncedVersion)
            guard round == generation, !Task.isCancelled else { return false }
            gate.clear()
            switch result {
            case .saved(let version):
                problem = nil
                settle(version, stillDirty: edits != before)
            case .conflict(let version, let theirJSON):
                take(theirJSON)
                settle(version)
                problem = "Themes were changed on another device at the same time. Theirs were kept; check yours."
            case .kept(let version, let theirJSON, let reason):
                take(theirJSON)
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
                    if await fetch(round) { problem = ShareGate.replacedText(message, what: "themes") }
                } else {
                    problem = ShareGate.refusedText(message, what: "themes")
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

    private func take(_ json: String) {
        guard let doc = ThemeDocument(data: Data(json.utf8)) else { return }
        document = doc
        write()
    }

    private func settle(_ version: Int, stillDirty: Bool = false) {
        syncedVersion = version
        dirty = stillDirty
        guard !demo else { return }
        UserDefaults.standard.set(version, forKey: "themesSyncedVersion")
        UserDefaults.standard.set(stillDirty, forKey: "themesDirty")
    }
}
