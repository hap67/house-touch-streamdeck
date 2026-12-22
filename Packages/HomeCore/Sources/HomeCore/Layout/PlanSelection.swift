import Foundation

/// The item selected with the mouse in the Mac's plan editor, and what a click or a key does with it.
public struct PlanSelection: Equatable {
    public private(set) var item: UUID?
    private var lastClick: Click?

    private struct Click: Equatable {
        /// nil: empty plan.
        let item: UUID?
        let at: TimeInterval
    }

    public init() {}

    /// A click on an item (or one of its handles) selects it. True for the second click of a double-click, which
    /// opens its settings. `interval`: the Mac's own double-click time.
    public mutating func click(_ id: UUID, at time: TimeInterval, interval: TimeInterval) -> Bool {
        let double = lastClick.map { $0.item == id && time - $0.at <= interval } ?? false
        item = id
        lastClick = double ? nil : Click(item: id, at: time)       // a third click starts again
        return double
    }

    /// A click on empty plan clears the selection at once. True for the second click of a double-click there, which
    /// shows the whole plan again.
    public mutating func clickEmpty(at time: TimeInterval, interval: TimeInterval) -> Bool {
        let double = lastClick.map { $0.item == nil && time - $0.at <= interval } ?? false
        item = nil
        lastClick = double ? nil : Click(item: nil, at: time)
        return double
    }

    /// Selected some other way: it was dragged, or just made. The click before doesn't count to a double-click.
    public mutating func select(_ id: UUID) {
        item = id
        lastClick = nil
    }

    /// Escape was pressed, or the edit ended.
    public mutating func clear() {
        item = nil
        lastClick = nil
    }

    // MARK: Keys

    public enum Key { case escape, delete }
    public enum Act: Equatable { case putBack, clear, remove }

    /// What a key does in the plan's window; nil: nothing here, it goes on to whatever else wants it.
    /// `typing`: a text field has the focus. `dragging`: an item is being dragged, the button down.
    /// `selected`: an item that can be edited is selected.
    public static func act(_ key: Key, typing: Bool, dragging: Bool, selected: Bool) -> Act? {
        switch key {
        case .escape:
            if dragging { return .putBack }
            return selected && !typing ? .clear : nil
        case .delete:
            return selected && !typing && !dragging ? .remove : nil
        }
    }
}
