import Foundation

/// How the sidebar groups its items (owner, 27 November 2026). By category is the sidebar as it was
/// (Dashboards, Plans, Folders, A/V); by Indigo folders puts each dashboard, plan and remote under the
/// Indigo folder it is filed in; by tags under each tag of one type ("Room"); freeform is one list in the
/// order the person drags it into. Alerts stays at the top and Browse at the bottom in every grouping.
public enum SidebarGrouping: String, CaseIterable, Identifiable, Sendable {
    case category, folders, tags, freeform

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .category: "Category"
        case .folders: "Indigo Folders"
        case .tags: "Tags"
        case .freeform: "Freeform"
        }
    }
}

/// Whether a sidebar item shows: always, only while the sidebar's "…" is on, or only in Edit Sidebar.
public enum SidebarVisibility: String, CaseIterable, Identifiable, Sendable {
    case visible, transient, hidden

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .visible: "Visible"
        case .transient: "Transient"
        case .hidden: "Hidden"
        }
    }

    /// Edit Sidebar's box steps through them in this order.
    public var next: SidebarVisibility {
        switch self {
        case .visible: .transient
        case .transient: .hidden
        case .hidden: .visible
        }
    }

    /// Different shapes, not only colors (the owner is color-blind).
    public var symbol: String {
        switch self {
        case .visible: "checkmark.square.fill"
        case .transient: "ellipsis.rectangle"
        case .hidden: "square"
        }
    }
}

/// One heading of the regrouped sidebar and the items under it.
public struct SidebarGroup: Identifiable, Equatable {
    public let id: String
    public let title: String
    public var items: [Place]

    public init(id: String, title: String, items: [Place]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

public enum SidebarGroups {
    /// The overview pages ("All Dashboards", "All Plans", "Folders", "A/V"), which belong to no folder or tag.
    public static func isOverview(_ place: Place) -> Bool {
        switch place {
        case .screens, .plans, .rooms, .av: true
        default: false
        }
    }

    /// The heading the overview pages go under in the folder and tag groupings, after everything else.
    public static let everythingTitle = "Everything"

    /// By Indigo folders: one group per folder that has something in it, in `folders`' order (a folder's
    /// own page first in its group), then "Other" for what is filed nowhere, then the overview pages.
    public static func byFolder(_ items: [Place], folderOf: (Place) -> Int?,
                                folders: [(id: Int, name: String)]) -> [SidebarGroup] {
        var filed: [Int: [Place]] = [:], other: [Place] = [], overviews: [Place] = []
        for item in items {
            if isOverview(item) { overviews.append(item); continue }
            if let folder = folderOf(item), folders.contains(where: { $0.id == folder }) {
                filed[folder, default: []].append(item)
            } else {
                other.append(item)
            }
        }
        var groups: [SidebarGroup] = folders.compactMap { folder in
            guard var list = filed[folder.id], !list.isEmpty else { return nil }
            if let own = list.firstIndex(of: .room(folder.id)) { list.insert(list.remove(at: own), at: 0) }
            return SidebarGroup(id: "folder:\(folder.id)", title: folder.name, items: list)
        }
        if !other.isEmpty { groups.append(SidebarGroup(id: "other", title: "Other", items: other)) }
        if !overviews.isEmpty { groups.append(SidebarGroup(id: "everything", title: everythingTitle, items: overviews)) }
        return groups
    }

    /// By tags: one group per tag (in the order given) that something carries; a thing with two of them
    /// shows under both. "Other" for what carries none, then the overview pages.
    public static func byTag(_ items: [Place], tags: [(key: String, name: String)],
                             carried: (Place) -> Set<String>) -> [SidebarGroup] {
        var groups: [SidebarGroup] = [], tagged = Set<Place>()
        let things = items.filter { !isOverview($0) }
        for tag in tags {
            let members = things.filter { carried($0).contains(tag.key) }
            guard !members.isEmpty else { continue }
            tagged.formUnion(members)
            groups.append(SidebarGroup(id: "tag:\(tag.key)", title: tag.name, items: members))
        }
        let other = things.filter { !tagged.contains($0) }
        if !other.isEmpty { groups.append(SidebarGroup(id: "other", title: "Other", items: other)) }
        let overviews = items.filter(isOverview)
        if !overviews.isEmpty { groups.append(SidebarGroup(id: "everything", title: everythingTitle, items: overviews)) }
        return groups
    }

    /// Freeform: the saved order first (stored Places no longer there are skipped), then anything new in
    /// the usual order.
    public static func freeform(_ items: [Place], order: [String]) -> [Place] {
        let byKey = Dictionary(items.map { ($0.stored, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>(), result: [Place] = []
        for key in order { if let place = byKey[key], seen.insert(key).inserted { result.append(place) } }
        return result + items.filter { !seen.contains($0.stored) }
    }

    /// The new freeform order after dragging rows of `shown` (the rows on screen, some items may be hidden)
    /// from `source` to `destination`: positions among the shown rows are turned into positions in the
    /// whole list first, so the right item moves when some are left out.
    public static func moved(_ shown: [Place], from source: IndexSet, to destination: Int, all: [Place]) -> [String] {
        reordered(shown, from: source, to: destination, all: all).map(\.stored)
    }

    /// The same for anything: the whole list after moving rows of `shown`, a part of `all`, as `List`'s `onMove` says.
    public static func reordered<T: Equatable>(_ shown: [T], from source: IndexSet, to destination: Int, all: [T]) -> [T] {
        var whole = all
        let moving = source.map { shown[$0] }
        // The first row at or after the drop point that isn't itself moving: the moved rows go before it.
        let anchor = shown.indices.first { $0 >= destination && !moving.contains(shown[$0]) }.map { shown[$0] }
        whole.removeAll { moving.contains($0) }
        var at: Int
        if let anchor, let index = whole.firstIndex(of: anchor) {
            at = index
        } else if let last = shown.last(where: { !moving.contains($0) }), let index = whole.firstIndex(of: last) {
            // Dropped after every other shown row: straight after the last of them.
            at = index + 1
        } else {
            at = whole.count
        }
        at = min(at, whole.count)
        whole.insert(contentsOf: moving, at: at)
        return whole
    }
}

/// Move Up, Move Down and Move to Top in Edit Sidebar (owner, 17 December 2026: for VoiceOver and the keyboard, and
/// on the Mac where a drag can't cross groups): the same move as a drag of one row, within its group.
public enum SidebarStep: String, CaseIterable, Identifiable, Sendable {
    case up, down, top
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .up: "Move Up"
        case .down: "Move Down"
        case .top: "Move to Top"
        }
    }

    public var symbol: String {
        switch self {
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .top: "arrow.up.to.line"
        }
    }

    /// The row and destination to give an `onMove`, or nil where the row can't go that way.
    public func move(at index: Int, count: Int) -> (source: IndexSet, destination: Int)? {
        guard (0..<count).contains(index) else { return nil }
        switch self {
        case .up, .top: return index == 0 ? nil : (IndexSet(integer: index), self == .top ? 0 : index - 1)
        case .down: return index == count - 1 ? nil : (IndexSet(integer: index), index + 2)
        }
    }
}
