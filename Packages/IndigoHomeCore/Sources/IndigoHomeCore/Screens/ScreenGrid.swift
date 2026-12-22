import SwiftUI

/// Whole cells on a grid.
public struct GridRect: Equatable, Hashable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public var maxX: Int { x + w }
    public var maxY: Int { y + h }

    public func contains(_ other: GridRect) -> Bool {
        other.x >= x && other.maxX <= maxX && other.y >= y && other.maxY <= maxY
    }

    public func overlaps(_ other: GridRect) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }

    public init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

/// The grid's measurements for one canvas width. Everything comes from the measured width, never from
/// a device name, so an iPhone, a Split View window and a 13-inch iPad all follow the same rule.
public struct GridMetrics: Equatable {
    public static let gutter: CGFloat = 10
    public static let margin: CGFloat = 16
    public static let minimumCell: CGFloat = 76
    /// Cells are square up to this height; on very wide windows they grow wider but no taller.
    public static let maximumRow: CGFloat = 128
    public static let steps = [12, 8, 6, 4]
    /// The steps for a dashboard designed on a width divisible by 3 but not by 4 (9, 15): thirds stay
    /// thirds, so a D-pad keeps its center line.
    public static let thirdSteps = [9, 6, 3]
    /// A dashboard that keeps its layout scales its cells down to this before it gives in and reflows.
    public static let smallestKeptCell: CGFloat = 44

    public let columns: Int
    public let cell: CGFloat
    public let row: CGFloat

    /// The one reflow rule: the most columns of 12 / 8 / 6 / 4 (never more than the screen was
    /// designed on) that keeps cells at least 76 points wide.
    ///
    /// A dashboard set to keep its layout is drawn on the columns it was designed with whenever the
    /// cells still come out at least 44 points wide, so turning an iPad or showing the sidebar scales
    /// the buttons but never moves them; only a much narrower window (a phone) reflows it.
    ///
    /// `smallest` raises the smallest cell, for the accessibility text sizes (accessibility review 2,
    /// 27 November 2026): there the widgets' words are up to 1.6 times larger in cells of the same size and
    /// readings were cut off, so a phone goes down to 3 or 2 columns of larger cells instead.
    public init(width: CGFloat, authored: Int = ScreenDocument.defaultColumns, keep: Bool = false,
                smallest: CGFloat = GridMetrics.minimumCell) {
        if keep {
            let fit = Self.cell(width: width, columns: authored)
            if fit >= Self.smallestKeptCell {
                self.init(columns: authored, cell: fit)
                return
            }
        }
        let steps = authored % 3 == 0 && authored % 4 != 0 ? Self.thirdSteps : Self.steps
        var candidates = steps.filter { $0 <= authored }
        if !candidates.contains(authored) { candidates.insert(authored, at: 0) }
        if smallest > Self.minimumCell { candidates += [3, 2].filter { $0 < (candidates.last ?? 4) } }
        let chosen = candidates.first { Self.cell(width: width, columns: $0) >= smallest }
            ?? candidates.last ?? 4
        self.init(columns: chosen, cell: max(Self.cell(width: width, columns: chosen), 40))
    }

    public init(columns: Int, cell: CGFloat) {
        self.init(columns: columns, cell: cell, row: min(cell, Self.maximumRow))
    }

    public init(columns: Int, cell: CGFloat, row: CGFloat) {
        self.columns = columns
        self.cell = cell
        self.row = row
    }

    /// For a dashboard in use. One that keeps its layout is fitted whole into the window, like a
    /// picture: square cells sized by whichever of the window's width and height is the tighter, so
    /// nothing is stretched and nothing is pushed off screen when the window is widened (the owner,
    /// 15 November 2026). Cells never go under 44 points: a dashboard with too many rows for that
    /// scrolls down instead, and one with too many columns for that reflows.
    public init(size: CGSize, authored: Int, rows: Int, keep: Bool, smallest: CGFloat = GridMetrics.minimumCell) {
        if keep {
            let wide = Self.cell(width: size.width, columns: authored)
            if wide >= Self.smallestKeptCell {
                let count = CGFloat(max(rows, 1))
                let tall = ((size.height - 2 * Self.margin - (count - 1) * Self.gutter) / count).rounded(.down)
                let cell = min(wide, max(tall, Self.smallestKeptCell))
                self.init(columns: authored, cell: cell, row: cell)
                return
            }
        }
        self.init(width: size.width, authored: authored, smallest: smallest)
    }

    public static func cell(width: CGFloat, columns: Int) -> CGFloat {
        ((width - 2 * margin - CGFloat(columns - 1) * gutter) / CGFloat(columns)).rounded(.down)
    }

    public var contentWidth: CGFloat { 2 * Self.margin + CGFloat(columns) * cell + CGFloat(columns - 1) * Self.gutter }

    public func height(rows: Int) -> CGFloat {
        2 * Self.margin + CGFloat(rows) * row + CGFloat(max(rows - 1, 0)) * Self.gutter
    }

    public func frame(_ rect: GridRect) -> CGRect {
        CGRect(x: Self.margin + CGFloat(rect.x) * (cell + Self.gutter),
               y: Self.margin + CGFloat(rect.y) * (row + Self.gutter),
               width: CGFloat(rect.w) * cell + CGFloat(rect.w - 1) * Self.gutter,
               height: CGFloat(rect.h) * row + CGFloat(rect.h - 1) * Self.gutter)
    }
}

/// Where each widget goes on a grid of a given number of columns.
public enum GridReflow {
    /// On the authored column count widgets stay where they were put. On fewer columns they flow in
    /// authored order (by row, then column) into the first free slot, keeping their size and never
    /// wider than the grid. A widget is one block: it moves whole and is never split. A widget designed
    /// to fill the grid's whole width is a break: later widgets are never placed above it.
    ///
    /// Filling gaps (`fillGaps`, polish audit 2.5, 17 November 2026): on fewer columns than designed, a
    /// widget placed with only 1 or 2 free columns between it and the grid's right edge would leave a hole
    /// (on a phone's 4 columns a 3-wide clock left a 1-column strip, a 2-wide thermostat a 2-column one).
    /// Then one of the next few widgets (up to `lookahead`, never past a full-width heading) that fits in
    /// the gap is pulled up beside it; failing that, a widget that is alone in its rows (it starts at the
    /// left edge) stretches to the full width. Groups are never stretched or pulled (they move as one
    /// block, with their widgets), and a widget inside a group is left where the group puts it. Off for
    /// dashboards that keep their layout, and for the editor's own change of column count.
    public static func place(_ widgets: [ScreenWidget], authored: Int, columns: Int, fillGaps: Bool = true) -> [String: GridRect] {
        if columns == authored, isTidy(widgets, columns: columns) {
            return Dictionary(widgets.map { ($0.id, $0.rect) }, uniquingKeysWith: { first, _ in first })
        }
        // A group and the widgets lying wholly on it move as one block, so they stay together.
        var claimed = Set<String>()
        var members: [String: [ScreenWidget]] = [:]
        for group in widgets where group.isGroup {
            let inside = widgets.filter { !$0.isGroup && !claimed.contains($0.id) && group.rect.contains($0.rect) }
            inside.forEach { claimed.insert($0.id) }
            members[group.id] = inside.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        }
        var queue = widgets.filter { !claimed.contains($0.id) }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        var packer = Packer(columns: columns)
        var result: [String: GridRect] = [:]
        let filling = fillGaps && columns < authored
        while !queue.isEmpty {
            let widget = queue.removeFirst()
            guard widget.isGroup else {
                var rect = packer.add(w: widget.w, h: widget.h, startsBand: widget.w >= authored)
                if filling {
                    var gap = packer.freeToEdge(after: rect)
                    // Pull up the next small widgets that fit beside it, while the gap is 1 or 2 columns.
                    while (1...2).contains(gap) {
                        guard let index = Self.candidate(in: queue, gap: gap, authored: authored),
                              let spot = packer.place(GridRect(x: columns - gap, y: rect.y, w: queue[index].w, h: queue[index].h))
                        else { break }
                        result[queue[index].id] = spot
                        queue.remove(at: index)
                        gap = packer.freeToEdge(after: spot)
                    }
                    // Nothing to pull up: a widget alone in its rows takes the full width.
                    if (1...2).contains(gap), rect.x == 0 { packer.widen(&rect, to: columns) }
                }
                result[widget.id] = rect
                continue
            }
            let inside = members[widget.id] ?? []
            if widget.w <= columns {
                // It fits: the group keeps its shape and its widgets keep their places on it.
                let rect = packer.add(w: widget.w, h: widget.h, startsBand: widget.w >= authored)
                result[widget.id] = rect
                for member in inside {
                    result[member.id] = GridRect(x: member.x - widget.x + rect.x, y: member.y - widget.y + rect.y,
                                                 w: member.w, h: member.h)
                }
            } else {
                // Too wide for this grid: the group takes the full width and its widgets flow inside it,
                // under the rows left free at the top for the title.
                let titleRows = max((inside.map(\.y).min() ?? widget.maxYOnGrid) - widget.y, 0)
                var inner = Packer(columns: columns,
                                   occupied: titleRows > 0 ? [GridRect(x: 0, y: 0, w: columns, h: titleRows)] : [])
                var placed: [(String, GridRect)] = []
                for member in inside { placed.append((member.id, inner.add(w: member.w, h: member.h))) }
                let height = max(placed.map { $0.1.maxY }.max() ?? 0, titleRows, 1)
                let rect = packer.add(w: columns, h: height, startsBand: true)
                result[widget.id] = rect
                for (id, spot) in placed {
                    result[id] = GridRect(x: spot.x, y: spot.y + rect.y, w: spot.w, h: spot.h)
                }
            }
        }
        return result
    }

    /// How far ahead `place` looks for a widget to pull up into a gap.
    public static let lookahead = 3

    /// The first of the next few widgets waiting to be placed that fits a gap `gap` columns wide: an
    /// ordinary widget no wider than the gap. Stops at a group or a full-width heading, so nothing is pulled
    /// up past one.
    private static func candidate(in queue: [ScreenWidget], gap: Int, authored: Int) -> Int? {
        for (index, widget) in queue.prefix(lookahead).enumerated() {
            if widget.isGroup || widget.w >= authored { return nil }
            if widget.w <= gap { return index }
        }
        return nil
    }

    /// Two widgets that may not share cells: any two ordinary widgets, or two groups. An ordinary widget
    /// may lie on a group.
    public static func clash(_ a: ScreenWidget, _ b: ScreenWidget) -> Bool {
        a.isGroup == b.isGroup && a.rect.overlaps(b.rect)
    }

    /// No overlaps and nothing hanging off the grid.
    public static func isTidy(_ widgets: [ScreenWidget], columns: Int) -> Bool {
        for (index, widget) in widgets.enumerated() {
            if widget.maxXOnGrid > columns { return false }
            for other in widgets[(index + 1)...] where clash(widget, other) { return false }
        }
        return true
    }

    /// First-fit packing from the top left.
    public struct Packer {
        public let columns: Int
        private var taken: [[Bool]] = []
        private var floor = 0

        public init(columns: Int, occupied: [GridRect] = []) {
            self.columns = columns
            for rect in occupied { mark(rect) }
        }

        public mutating func add(w: Int, h: Int, startsBand: Bool = false) -> GridRect {
            let width = min(max(w, 1), columns)
            var y = floor
            while true {
                for x in 0...(columns - width) {
                    let rect = GridRect(x: x, y: y, w: width, h: max(h, 1))
                    if isFree(rect) {
                        mark(rect)
                        // A widget designed as wide as the whole grid (a heading, say) starts a new
                        // band: nothing after it is tucked into a gap above it, so groups stay under
                        // their heading.
                        if startsBand { floor = rect.maxY }
                        return rect
                    }
                }
                y += 1
            }
        }

        /// Columns free between `rect` and the grid's right edge, all the way down its rows (0 when any
        /// cell between them is taken).
        public func freeToEdge(after rect: GridRect) -> Int {
            guard rect.maxX < columns else { return 0 }
            return isFree(GridRect(x: rect.maxX, y: rect.y, w: columns - rect.maxX, h: rect.h)) ? columns - rect.maxX : 0
        }

        /// Takes exactly `rect` if it is free and on the grid; nil otherwise.
        public mutating func place(_ rect: GridRect) -> GridRect? {
            guard rect.x >= 0, rect.w > 0, rect.h > 0, rect.maxX <= columns, rect.y >= 0, isFree(rect)
            else { return nil }
            mark(rect)
            return rect
        }

        /// Widens a rect already taken to `width` columns, when the cells to its right are free.
        @discardableResult public mutating func widen(_ rect: inout GridRect, to width: Int) -> Bool {
            let extra = GridRect(x: rect.maxX, y: rect.y, w: width - rect.w, h: rect.h)
            guard width > rect.w, rect.x + width <= columns, isFree(extra) else { return false }
            mark(extra)
            rect.w = width
            return true
        }

        private func isFree(_ rect: GridRect) -> Bool {
            for y in rect.y..<rect.maxY where y < taken.count {
                for x in rect.x..<rect.maxX where taken[y][x] { return false }
            }
            return true
        }

        private mutating func mark(_ rect: GridRect) {
            guard rect.x < columns, rect.w > 0, rect.h > 0 else { return }
            while taken.count < rect.maxY { taken.append(Array(repeating: false, count: columns)) }
            for y in rect.y..<rect.maxY {
                for x in max(rect.x, 0)..<min(rect.maxX, columns) { taken[y][x] = true }
            }
        }
    }
}

extension ScreenWidget {
    public var maxXOnGrid: Int { x + w }
    public var maxYOnGrid: Int { y + h }
}

extension ScreenWidget {
    /// A group sits behind the other widgets, so they may overlap it (but groups never overlap each other).
    /// "group" is `GroupWidget.type`.
    public var isGroup: Bool { type == "group" }
}
