import Foundation
import Observation

/// A widget taken to be duplicated or pasted (owner, 17 December 2026): the widget, and for a Group the widgets lying on
/// it, with positions relative to the widget's own top left. Kept in this app's memory only (`WidgetClipboard`), never on
/// the system pasteboard, so nothing about the house leaves the app.
public struct WidgetCopy: Equatable {
    /// The widget first, at 0, 0; then a Group's widgets, where they lie on it.
    public private(set) var widgets: [ScreenWidget]

    public var main: ScreenWidget { widgets[0] }
    /// A copy of a linked group stays linked: its widgets come from the link, and an edit changes every copy.
    public var isLinked: Bool { LinkedGroups.linkedID(main) != nil }

    /// The widget of this id and, for a Group, the widgets wholly on it; nil when there is none.
    public init?(_ id: String, in screen: ScreenDocument) {
        guard let widget = screen.widget(id) else { return nil }
        var riders: [ScreenWidget] = []
        if widget.isGroup {
            riders = screen.widgets.filter { other in
                guard other.id != id, !other.isGroup else { return false }
                // A linked group's own widgets are those shown from it; a plain group's, those lying on it.
                if LinkedGroups.linkedID(widget) != nil { return LinkedGroups.linkedIn(other) == id }
                return widget.rect.contains(other.rect) && LinkedGroups.linkedIn(other) == nil
            }
        }
        widgets = ([widget] + riders).map { one in
            var moved = one
            moved.x -= widget.x
            moved.y -= widget.y
            return moved
        }
    }

    public init(widgets: [ScreenWidget]) {
        precondition(!widgets.isEmpty)
        self.widgets = widgets
    }

    /// The same widget made for another target (another device, action group or variable): the rest of its settings
    /// kept. `stillShown` says whether a setting's value still makes sense for the new target; one that doesn't goes
    /// back to Automatic (removed), and its key is returned so it can be said.
    public func retargeted(_ target: JSONValue, keep stillShown: (String, JSONValue) -> Bool) -> (copy: WidgetCopy, reset: [String]) {
        var copy = self
        var widget = copy.widgets[0]
        widget.target = target
        var reset: [String] = []
        for (key, value) in widget.settings.sorted(by: { $0.key < $1.key }) where !stillShown(key, value) {
            widget.settings[key] = nil
            reset.append(key)
        }
        copy.widgets[0] = widget
        return (copy, reset)
    }

    /// The widgets as they go on a dashboard with the copy's top left at `x`, `y`: new ids, and a linked group's own
    /// widgets marked as shown from the new copy, so the copy stays linked.
    public func placed(at x: Int, _ y: Int) -> [ScreenWidget] {
        let newID = UUID().uuidString
        let oldID = main.id
        return widgets.enumerated().map { index, widget in
            var one = widget
            one.x += x
            one.y += y
            if index == 0 {
                one.id = newID
            } else if isLinked, LinkedGroups.linkedIn(widget) == oldID {
                // Shown from the link: the same member under the new copy (`LinkedGroups.expand`'s naming).
                let member = widget.id.components(separatedBy: "~").last ?? widget.id
                one.id = "\(newID)~\(member)"
                one.extra[LinkedGroups.marker] = .string(newID)
            } else {
                one.id = UUID().uuidString
            }
            return one
        }
    }

    /// Whether the copy can lie with its top left at `x`, `y`: on the grid, never over another widget. Widgets may lie
    /// on a Group (as a new widget lands); two Groups may not overlap, and a Group's widgets need their room too.
    public func fits(at x: Int, _ y: Int, in screen: ScreenDocument) -> Bool {
        guard x >= 0, y >= 0, x + main.w <= screen.columns else { return false }
        for widget in widgets {
            let spot = GridRect(x: widget.x + x, y: widget.y + y, w: widget.w, h: widget.h)
            if spot.maxX > screen.columns { return false }
            if screen.widgets.contains(where: { $0.isGroup == widget.isGroup && $0.rect.overlaps(spot) }) { return false }
        }
        return true
    }

    /// The free spot nearest `beside` (the original's place), for Duplicate: first straight to its right, then below,
    /// then anywhere by distance; never overlapping. Rows below the last widget are always free, so there is one.
    public func spot(beside original: GridRect, in screen: ScreenDocument) -> (x: Int, y: Int) {
        let last = max(screen.rowCount, original.maxY) + main.h
        var best: (x: Int, y: Int, score: Int)?
        for y in 0...last {
            for x in 0...max(screen.columns - main.w, 0) where fits(at: x, y, in: screen) {
                let dx = x - original.x, dy = y - original.y
                // Distance, then: the same row to the right, the same column below, then the rest.
                var score = (abs(dx) + abs(dy)) * 4
                if dy == 0 && dx > 0 { score -= 3 } else if dx == 0 && dy > 0 { score -= 2 } else if dy == 0 { score -= 1 }
                if best == nil || score < best!.score { best = (x, y, score) }
            }
        }
        return best.map { ($0.x, $0.y) } ?? (0, last + 1)
    }

    /// The first free spot from the top left, for Paste (as a new widget lands).
    public func firstSpot(in screen: ScreenDocument) -> (x: Int, y: Int) {
        let last = screen.rowCount + main.h
        for y in 0...last {
            for x in 0...max(screen.columns - main.w, 0) where fits(at: x, y, in: screen) { return (x, y) }
        }
        return (0, last + 1)
    }

    /// Why the copy can't go on this dashboard, in plain words; nil when it can.
    public func refusal(into screen: ScreenDocument) -> String? {
        if screen.isNewer { return ScreenDocument.newerMessage }
        if main.w > screen.columns { return "This widget is wider than this dashboard\u{2019}s grid." }
        return nil
    }
}

/// The widget copied last (Copy, Command-C), for Paste on this or another dashboard: in this app's memory only.
@MainActor
@Observable
public final class WidgetClipboard {
    public static let shared = WidgetClipboard()
    public var copy: WidgetCopy?
    private init() {}
}
