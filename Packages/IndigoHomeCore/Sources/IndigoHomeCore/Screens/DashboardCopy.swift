import Foundation

/// Duplicating a dashboard (owner, 17 December 2026: "As admin, I also need the ability to copy a Dashboard from one
/// profile to another"). "Who sees it" shares one dashboard, so an edit shows everywhere it is shown; a duplicate is
/// a dashboard of its own from then on.
extension ScreenDocument {
    /// The name a copy starts with: "Office Copy", "Office Copy 2"… none of `taken`.
    public static func copyName(_ name: String, taken: Set<String>) -> String {
        let wanted = "\(name) Copy"
        if !taken.contains(wanted) { return wanted }
        var n = 2
        while taken.contains("\(wanted) \(n)") { n += 1 }
        return "\(wanted) \(n)"
    }

    /// A copy under a new id: its widgets (linked groups stay linked: a copy keeps only the link, as stored), look,
    /// theme and everything this build doesn't know, shown to `profiles` (nil: everyone). Its version starts again, so
    /// it is shared as a new dashboard.
    public func duplicate(named name: String, profiles: [UUID]?) -> ScreenDocument {
        var copy = self
        copy.id = UUID()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.name = trimmed.isEmpty ? Self.copyName(self.name, taken: []) : trimmed
        copy.version = 0
        copy.profiles = profiles
        return copy
    }
}

extension ProfileLayout {
    /// This layout with a dashboard in its sidebar: added to the end of its list of dashboards where it keeps one
    /// (nil shows them all already), and neither hidden nor transient.
    public func showing(dashboard id: UUID, key: String) -> ProfileLayout {
        var layout = self
        if let list = layout.dashboards, !list.contains(id) { layout.dashboards = list + [id] }
        if let hidden = layout.hiddenItems, hidden.contains(key) {
            let left = hidden.filter { $0 != key }
            layout.hiddenItems = left.isEmpty ? nil : left
        }
        if let transient = layout.transientItems, transient.contains(key) {
            let left = transient.filter { $0 != key }
            layout.transientItems = left.isEmpty ? nil : left
        }
        return layout
    }
}
