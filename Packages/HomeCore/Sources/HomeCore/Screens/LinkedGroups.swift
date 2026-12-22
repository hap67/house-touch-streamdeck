import Foundation
import Observation

/// A reusable group (owner, 27 November 2026): a Group widget and the widgets on it, kept once and placed on
/// any number of dashboards. The copies are linked: an edit to one (its widgets, its size, its look) changes
/// them all. A copy can be unlinked, and from then on it is that dashboard's own.
///
/// A dashboard stores only the Group widget, with `settings.linked` naming the linked group; the widgets on
/// it come from here when the dashboard is shown or edited (`LinkedGroups.expand`) and go back here when an
/// edit is saved (`LinkedGroups.collapse`). Positions here are relative to the group's top left.
public struct LinkedGroup: Identifiable, Equatable {
    public var id = UUID().uuidString
    /// The Group widget itself (its title, style and color), at 0, 0 with the group's size.
    public var panel: ScreenWidget
    public var widgets: [ScreenWidget] = []
    public var extra: [String: JSONValue] = [:]

    /// The format mark of a linked group's sizes (see `ScreenDocument.schema`): 1 when it isn't written. A newer one
    /// is never replaced from this build (`LinkedGroupStore.save`), nor laid into a dashboard (`expand`).
    public var schema: Int { extra["schema"]?.int ?? 1 }
    public var isNewer: Bool { schema > ScreenDocument.currentSchema }

    public var name: String {
        let title = panel.label?.trimmingCharacters(in: .whitespaces) ?? ""
        return title.isEmpty ? "Group" : title
    }

    public init(panel: ScreenWidget, widgets: [ScreenWidget]) {
        self.panel = panel
        self.widgets = widgets
    }

    init?(json: JSONValue) {
        guard let fields = json.object, let id = fields["id"]?.string,
              let panel = fields["panel"].flatMap(ScreenWidget.init(json:)) else { return nil }
        self.id = id
        self.panel = panel
        widgets = (fields["widgets"]?.array ?? []).compactMap(ScreenWidget.init(json:))
        extra = fields.filter { !["id", "panel", "widgets"].contains($0.key) }
    }

    var json: JSONValue {
        var fields = extra
        fields["id"] = .string(id)
        fields["panel"] = panel.json
        fields["widgets"] = .array(widgets.map(\.json))
        return .object(fields)
    }
}

/// Every linked group in the house: one shared document (kind `groups`, id `all`).
public struct LinkedGroupDocument: Equatable {
    public var groups: [LinkedGroup] = []
    public var extra: [String: JSONValue] = [:]

    public init(groups: [LinkedGroup] = []) { self.groups = groups }

    public init?(data: Data) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), let fields = value.object else { return nil }
        groups = (fields["groups"]?.array ?? []).compactMap(LinkedGroup.init(json:))
        extra = fields.filter { $0.key != "groups" }
    }

    public func encoded() throws -> Data {
        var fields = extra
        fields["groups"] = .array(groups.map(\.json))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(JSONValue.object(fields))
    }

    public func group(_ id: String) -> LinkedGroup? { groups.first { $0.id == id } }
}

/// The rules for linked groups on a dashboard, kept free of any store so they can be tested.
public enum LinkedGroups {
    /// The Group widget's setting naming its linked group.
    public static let setting = "linked"
    /// The field marking a widget as shown from a linked group: the id of the Group widget it sits on.
    static let marker = "linkedIn"

    public static func linkedID(_ widget: ScreenWidget) -> String? {
        guard widget.isGroup, let id = widget.settings[setting]?.string, !id.isEmpty else { return nil }
        return id
    }

    /// The Group widget a widget is shown from, when it comes from a linked group.
    public static func linkedIn(_ widget: ScreenWidget) -> String? { widget.extra[marker]?.string }

    /// The dashboard with its linked groups filled in: each Group widget takes the linked group's size and
    /// look (keeping its place), and the linked group's widgets are added on it. A Group whose linked group
    /// no longer exists is left as it is.
    /// Whether a dashboard places a linked group in a newer format than this build knows: it is read-only then.
    public static func placesNewer(_ screen: ScreenDocument, groups: LinkedGroupDocument) -> Bool {
        screen.widgets.contains { widget in linkedID(widget).flatMap(groups.group).map(\.isNewer) ?? false }
    }

    public static func expand(_ screen: ScreenDocument, groups: LinkedGroupDocument) -> ScreenDocument {
        var out = screen
        out.widgets = []
        for widget in screen.widgets where linkedIn(widget) == nil {
            // A group in a newer format would be laid in with the wrong sizes: it stays a plain Group here.
            guard let id = linkedID(widget), let linked = groups.group(id), !linked.isNewer else { out.widgets.append(widget); continue }
            var panel = linked.panel
            panel.id = widget.id
            panel.x = widget.x
            panel.y = widget.y
            panel.settings[setting] = .string(id)
            out.widgets.append(panel)
            for member in linked.widgets {
                var copy = member
                copy.id = "\(widget.id)~\(member.id)"
                copy.x += widget.x
                copy.y += widget.y
                copy.extra[marker] = .string(widget.id)
                out.widgets.append(copy)
            }
        }
        return out
    }

    /// An edited dashboard split into what the dashboard keeps and the linked groups it changed.
    ///
    /// A linked group's widgets are those shown from it that still lie wholly on its Group, plus widgets
    /// added or moved onto it during this edit (compared with `original`, the dashboard as editing began).
    /// A widget of the dashboard's own that was already lying there (a copy that grew elsewhere now covers
    /// it) is not taken into the linked group: that would put it on every dashboard. A widget dragged off
    /// its linked Group, or left behind when the Group was deleted, becomes the dashboard's own.
    public static func collapse(_ screen: ScreenDocument, original: ScreenDocument,
                                groups: LinkedGroupDocument) -> (screen: ScreenDocument, changed: [LinkedGroup]) {
        let before = Dictionary(original.widgets.map { ($0.id, $0.rect) }, uniquingKeysWith: { first, _ in first })
        let linkedPanels = screen.widgets.filter { linkedID($0) != nil }
        let panelIDs = Set(linkedPanels.map(\.id))
        var taken = Set<String>()
        var changed: [LinkedGroup] = []
        for panel in linkedPanels {
            guard let id = linkedID(panel) else { continue }
            let members = screen.widgets.filter { widget in
                guard !widget.isGroup, !taken.contains(widget.id), panel.rect.contains(widget.rect) else { return false }
                if let home = linkedIn(widget) { return home == panel.id }
                // The dashboard's own: only when it was added or moved here in this edit.
                return before[widget.id] != widget.rect
            }
            taken.formUnion(members.map(\.id))
            var template = panel
            template.id = id            // the same in every copy, whatever each copy's own id
            template.x = 0
            template.y = 0
            template.settings[setting] = nil
            let relative = members.map { widget -> ScreenWidget in
                var copy = widget
                copy.x -= panel.x
                copy.y -= panel.y
                copy.extra[marker] = nil
                let prefix = "\(panel.id)~"
                if copy.id.hasPrefix(prefix) { copy.id = String(copy.id.dropFirst(prefix.count)) }
                return copy
            }
            var linked = groups.group(id) ?? LinkedGroup(panel: template, widgets: [])
            linked.id = id
            if linked.panel != template || linked.widgets != relative {
                linked.panel = template
                linked.widgets = relative
                if let index = changed.firstIndex(where: { $0.id == id }) { changed[index] = linked } else { changed.append(linked) }
            }
        }
        var out = screen
        out.widgets = screen.widgets.compactMap { widget in
            if taken.contains(widget.id) { return nil }
            guard let home = linkedIn(widget) else { return widget }
            // Off its Group, or its Group gone: the dashboard's own from now on.
            var own = widget
            own.extra[marker] = nil
            if own.id.hasPrefix("\(home)~") || !panelIDs.contains(home) { own.id = UUID().uuidString }
            return own
        }
        return (out, changed)
    }

    /// Makes a Group on an expanded dashboard reusable: a new linked group from the widgets on it.
    public static func makeReusable(_ screen: ScreenDocument, group groupID: String,
                                    groups: LinkedGroupDocument) -> (screen: ScreenDocument, linked: LinkedGroup)? {
        guard let index = screen.widgets.firstIndex(where: { $0.id == groupID && $0.isGroup && linkedID($0) == nil }) else { return nil }
        var marked = screen
        let id = UUID().uuidString
        marked.widgets[index].settings[setting] = .string(id)
        let panel = marked.widgets[index]
        // Everything lying on it joins, as if it had just been put there.
        for i in marked.widgets.indices where !marked.widgets[i].isGroup && linkedIn(marked.widgets[i]) == nil
            && panel.rect.contains(marked.widgets[i].rect) {
            marked.widgets[i].extra[marker] = .string(panel.id)
        }
        let result = collapse(marked, original: marked, groups: groups)
        guard let linked = result.changed.first(where: { $0.id == id }) else { return nil }
        var all = groups
        all.groups.append(linked)
        return (expand(result.screen, groups: all), linked)
    }

    /// Unlinks one copy on an expanded dashboard: its Group and widgets become the dashboard's own.
    public static func unlink(_ screen: ScreenDocument, group groupID: String) -> ScreenDocument {
        var out = screen
        for index in out.widgets.indices {
            if out.widgets[index].id == groupID { out.widgets[index].settings[setting] = nil }
            if linkedIn(out.widgets[index]) == groupID {
                out.widgets[index].extra[marker] = nil
                out.widgets[index].id = UUID().uuidString
            }
        }
        return out
    }

    /// Whether an expanded dashboard needs tidying: a linked group that grew elsewhere now runs past the
    /// grid's edge, onto another group, or onto widgets of this dashboard's own.
    public static func needsTidying(_ screen: ScreenDocument) -> Bool {
        for panel in screen.widgets where linkedID(panel) != nil {
            if panel.rect.maxX > screen.columns { return true }
            for other in screen.widgets where other.id != panel.id && other.rect.overlaps(panel.rect) {
                if other.isGroup || linkedIn(other) != panel.id { return true }
            }
        }
        return false
    }

    /// The dashboards a linked group is placed on.
    public static func uses(_ id: String, in screens: [ScreenDocument]) -> [ScreenDocument] {
        screens.filter { screen in screen.widgets.contains { linkedID($0) == id } }
    }
}

/// The house's linked groups: one small file on the device, shared through the plugin as document kind
/// `groups` (id `all`), as `ThemeStore` shares themes. Without the plugin they stay on this device; the demo
/// house keeps its own and never shares.
@MainActor
@Observable
public final class LinkedGroupStore {
    public static let shared = LinkedGroupStore()

    public private(set) var document = LinkedGroupDocument()
    public private(set) var problem: String?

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
        syncedVersion = demo ? 0 : defaults.integer(forKey: "groupsSyncedVersion")
        dirty = demo ? false : defaults.bool(forKey: "groupsDirty")
        if let data = try? Data(contentsOf: url), let doc = LinkedGroupDocument(data: data) {
            document = doc
        } else {
            document = LinkedGroupDocument()
            syncedVersion = 0
            dirty = false
        }
    }

    /// "Reset This Device's Connection": the old house's linked groups are forgotten here.
    public func forgetHouse() {
        guard !demo, let plugin else { return }
        try? FileManager.default.removeItem(at: url)
        UserDefaults.standard.removeObject(forKey: "groupsSyncedVersion")
        UserDefaults.standard.removeObject(forKey: "groupsDirty")
        start(plugin: plugin, demo: false)
    }

    public var groups: [LinkedGroup] { document.groups }
    public func group(_ id: String) -> LinkedGroup? { document.group(id) }

    /// A dashboard as shown and edited: its linked groups filled in.
    public func expand(_ screen: ScreenDocument) -> ScreenDocument { LinkedGroups.expand(screen, groups: document) }
    /// A dashboard this build may not edit: in a newer format, or placing a linked group in one.
    public func isReadOnly(_ screen: ScreenDocument) -> Bool {
        screen.isNewer || LinkedGroups.placesNewer(screen, groups: document)
    }

    /// An edited dashboard as stored: the linked groups it changed are saved here (and so on every dashboard
    /// they are placed on); what the dashboard keeps is returned.
    public func collapse(_ screen: ScreenDocument, original: ScreenDocument) -> ScreenDocument {
        let result = LinkedGroups.collapse(screen, original: original, groups: document)
        if !result.changed.isEmpty { save(result.changed) }
        return result.screen
    }

    /// Adds or replaces linked groups.
    public func save(_ changed: [LinkedGroup]) {
        change { doc in
            for group in changed where !group.isNewer {
                if let index = doc.groups.firstIndex(where: { $0.id == group.id }) {
                    guard !doc.groups[index].isNewer else { continue }
                    doc.groups[index] = group
                }
                else { doc.groups.append(group) }
            }
        }
    }

    /// Deletes a linked group. Copies still placed somewhere are left as plain, empty Groups.
    public func delete(_ id: String) {
        change { $0.groups.removeAll { $0.id == id } }
    }

    private func change(_ work: (inout LinkedGroupDocument) -> Void) {
        var doc = document
        work(&doc)
        guard doc != document else { return }
        document = doc
        write()
        edits += 1
        dirty = true
        gate.clear()
        if !demo { UserDefaults.standard.set(true, forKey: "groupsDirty") }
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
        return base.appendingPathComponent(demo ? "Linked Groups Demo" : "Linked Groups", isDirectory: true)
            .appendingPathComponent("groups.json")
    }

    // MARK: Sharing (as ThemeStore)

    public var hasUnsent: Bool { dirty && !demo && !gate.isRefused }

    @ObservationIgnored private var gate = ShareGate()

    public func reconcile() {
        guard let plugin, !demo, plugin.isAvailable, inflight == nil else { return }
        let theirs = plugin.status?.versions["doc.groups.all"] ?? 0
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

    private func fetch(_ round: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let doc = try await plugin.doc(kind: "groups", id: "all")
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
            let result = try await plugin.saveDoc(kind: "groups", id: "all", json: json, baseVersion: syncedVersion)
            guard round == generation, !Task.isCancelled else { return false }
            gate.clear()
            switch result {
            case .saved(let version):
                problem = nil
                settle(version, stillDirty: edits != before)
            case .conflict(let version, let theirJSON):
                take(theirJSON)
                settle(version)
                problem = "Linked groups were changed on another device at the same time. Theirs were kept; check yours."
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
                    if await fetch(round) { problem = ShareGate.replacedText(message, what: "linked groups") }
                } else {
                    problem = ShareGate.refusedText(message, what: "linked groups")
                }
            } else {
                problem = Self.failure(error)
            }
            return false
        }
    }

    private static func failure(_ error: Error) -> String {
        "Linked groups aren\u{2019}t shared with your other devices yet (\(error.localizedDescription)). House Touch tries again every 30 seconds."
    }

    private func take(_ json: String) {
        guard let doc = LinkedGroupDocument(data: Data(json.utf8)) else { return }
        document = doc
        write()
    }

    private func settle(_ version: Int, stillDirty: Bool = false) {
        syncedVersion = version
        dirty = stillDirty
        guard !demo else { return }
        UserDefaults.standard.set(version, forKey: "groupsSyncedVersion")
        UserDefaults.standard.set(stillDirty, forKey: "groupsDirty")
    }
}
