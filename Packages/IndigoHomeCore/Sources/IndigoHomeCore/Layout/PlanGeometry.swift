import Foundation
import CoreGraphics

/// The plan editor's arithmetic, apart from the view so it can be tested. "Unit" points are stored positions
/// (0 to 1 on the flat plan); "plan points" are where they are drawn on the plan at zoom 1, tilted or not.
/// The zoom never comes into it: drags are measured in the plan's own coordinate space, inside the zoom.
public enum PlanGeometry {
    /// Where a stored position is drawn.
    public static func shown(_ unit: CGPoint, in size: CGSize, tilt: TiltTransform?) -> CGPoint {
        let spot = tilt?.apply(unit) ?? unit
        return CGPoint(x: spot.x * size.width, y: spot.y * size.height)
    }

    /// The position to store for a point on the drawn plan, held to the plan.
    public static func unit(_ point: CGPoint, in size: CGSize, tilt: TiltTransform?) -> CGPoint {
        var spot = CGPoint(x: point.x / max(size.width, 1), y: point.y / max(size.height, 1))
        if let tilt { spot = tilt.inverted.apply(spot) }
        return CGPoint(x: Double(spot.x).unitClamped(), y: Double(spot.y).unitClamped())
    }

    public static func clamp(_ point: CGPoint, to size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }

    /// Moves a whole item, stopping the lot at the plan's edge. Holding each point to the edge by itself
    /// squashed a line pushed against it, for good once it was let go there.
    public static func shift(_ points: [CGPoint], by delta: CGSize, within size: CGSize) -> [CGPoint] {
        guard let first = points.first else { return points }
        var low = first, high = first
        for point in points {
            low = CGPoint(x: min(low.x, point.x), y: min(low.y, point.y))
            high = CGPoint(x: max(high.x, point.x), y: max(high.y, point.y))
        }
        // Something already past an edge may stay there, or come back, but not go further.
        let dx = min(max(delta.width, min(-low.x, 0)), max(size.width - high.x, 0))
        let dy = min(max(delta.height, min(-low.y, 0)), max(size.height - high.y, 0))
        return points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    /// The nearest of some points within `reach`, for dropping one item on another.
    public static func nearest<ID>(to point: CGPoint, among spots: [(id: ID, at: CGPoint)], reach: CGFloat) -> ID? {
        spots.map { (id: $0.id, distance: hypot($0.at.x - point.x, $0.at.y - point.y)) }
            .filter { $0.distance <= reach }
            .min { $0.distance < $1.distance }?.id
    }

    /// Where on a line a new bend goes for a click near it: the closest spot on the line, and the index it
    /// takes among the line's points.
    public static func bend(near point: CGPoint, on line: [CGPoint]) -> (index: Int, at: CGPoint)? {
        var best: (index: Int, at: CGPoint, distance: CGFloat)?
        for (index, pair) in zip(line, line.dropFirst()).enumerated() {
            let (a, b) = pair
            let along = CGPoint(x: b.x - a.x, y: b.y - a.y)
            let square = along.x * along.x + along.y * along.y
            let t = square > 0 ? min(max(((point.x - a.x) * along.x + (point.y - a.y) * along.y) / square, 0), 1) : 0
            let spot = CGPoint(x: a.x + along.x * t, y: a.y + along.y * t)
            let distance = hypot(spot.x - point.x, spot.y - point.y)
            if best == nil || distance < best!.distance { best = (index + 1, spot, distance) }
        }
        return best.map { ($0.index, $0.at) }
    }

    /// The index of the one point `new` has that `old` hasn't; nil when it isn't just one more.
    public static func added(_ old: [CGPoint], _ new: [CGPoint]) -> Int? {
        guard new.count == old.count + 1 else { return nil }
        let index = zip(old, new).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? old.count
        guard Array(old[index...]) == Array(new[(index + 1)...]) else { return nil }
        return index
    }

    // MARK: The pane the plan sits in (zoomed about its middle, then moved by `pan`)

    /// A spot in the pane as a plan point.
    public static func planPoint(_ spot: CGPoint, pane: CGSize, plan: CGSize, zoom: CGFloat, pan: CGSize) -> CGPoint {
        let zoom = max(zoom, 0.01)
        return CGPoint(x: (spot.x - pane.width / 2 - pan.width) / zoom + plan.width / 2,
                       y: (spot.y - pane.height / 2 - pan.height) / zoom + plan.height / 2)
    }

    /// `pan` after a scroll. A way the zoomed plan fits the pane it doesn't scroll; otherwise it stops a little
    /// past the plan's edge, so a flick can't lose the plan. A plan dragged further out than that
    /// stays where it is until scrolled back.
    public static func scrolled(_ pan: CGSize, by delta: CGSize, pane: CGSize, plan: CGSize, zoom: CGFloat,
                                margin: CGFloat = 40) -> CGSize {
        func along(_ now: CGFloat, _ by: CGFloat, _ pane: CGFloat, _ plan: CGFloat) -> CGFloat {
            let hidden = (plan * zoom - pane) / 2
            let limit = hidden > 0 ? hidden + margin : 0
            return min(max(now + by, min(now, -limit)), max(now, limit))
        }
        return CGSize(width: along(pan.width, delta.width, pane.width, plan.width),
                      height: along(pan.height, delta.height, pane.height, plan.height))
    }
}

/// One drag in the plan editor: a marker (one point), a string of lights (its two ends) or a shade group
/// (every point of its line), moved whole or by one point.
public struct PlanDrag: Equatable {
    /// Where the pointer (or finger) went down, in plan points.
    public let start: CGPoint
    /// The item's points before the drag.
    public let origin: [CGPoint]
    /// The one point being moved; nil for the whole item.
    public let moving: Int?
    /// The item's points now.
    public private(set) var points: [CGPoint]
    /// Escape was pressed: the item is back where it was, and stays there for the rest of the drag.
    public private(set) var isCancelled = false

    public init(start: CGPoint, origin: [CGPoint], moving: Int? = nil) {
        self.start = start
        self.origin = origin
        self.moving = moving
        points = origin
    }

    /// Whether this is the drag that began there, and not one left over that the system cut short.
    public func began(at location: CGPoint, moving index: Int?) -> Bool {
        moving == index && hypot(location.x - start.x, location.y - start.y) < 0.5
    }

    /// Moves by how far the pointer has gone, so nothing jumps to put its middle under it.
    public mutating func move(to location: CGPoint, in size: CGSize) {
        guard !isCancelled else { return }
        let delta = CGSize(width: location.x - start.x, height: location.y - start.y)
        guard let moving else {
            points = PlanGeometry.shift(origin, by: delta, within: size)
            return
        }
        guard origin.indices.contains(moving) else { return }
        points = origin
        points[moving] = PlanGeometry.clamp(CGPoint(x: origin[moving].x + delta.width, y: origin[moving].y + delta.height),
                                            to: size)
    }

    public mutating func cancel() {
        isCancelled = true
        points = origin
    }

    /// Whether there is anything to save.
    public var hasMoved: Bool { !isCancelled && points != origin }

    /// The positions to store: the dragged points turned back into plan fractions, and the rest exactly as
    /// `stored`, so dragging one handle on a tilted plan can't shift the others by a rounding. Nil when the
    /// item has another number of points by now (changed meanwhile): the drag then belongs to nothing.
    public func units(replacing stored: [CGPoint], in size: CGSize, tilt: TiltTransform?) -> [CGPoint]? {
        guard stored.count == points.count else { return nil }
        return points.indices.map { index in
            moving == nil || moving == index ? PlanGeometry.unit(points[index], in: size, tilt: tilt) : stored[index]
        }
    }
}

// MARK: - A shade group's line

extension Placement {
    /// Stores the line of a shade group, whose first point is also the item's own position.
    public mutating func setRun(_ points: [CGPoint]) {
        path = points.map { [Double($0.x), Double($0.y)] }
        if let first = points.first {
            x = Double(first.x)
            y = Double(first.y)
        }
    }

    /// Adds a bend at `index` among the line's points, or with nothing given in the middle of the last stretch.
    public mutating func addBend(at index: Int? = nil, _ unit: CGPoint? = nil) {
        var points = runPoints
        if let index, let unit, index > 0, index < points.count {
            points.insert(unit, at: index)
        } else {
            let a = points[points.count - 2], b = points[points.count - 1]
            points.insert(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), at: points.count - 1)
        }
        path = points.map { [Double($0.x), Double($0.y)] }
    }

    /// Takes out a bend (the last one, with nothing given); an end of the line is never taken out.
    public mutating func removeBend(at index: Int? = nil) {
        var points = runPoints
        let index = index ?? points.count - 2
        guard index > 0, index < points.count - 1 else { return }
        points.remove(at: index)
        path = points.map { [Double($0.x), Double($0.y)] }
    }
}
