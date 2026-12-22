import Foundation
import CoreGraphics

/// Where a point that is being placed on a drawn plan goes: exactly onto a wall's end or onto a wall when it is near
/// one, so walls join without aiming; else straight across or up and down from where its wall starts, in line with the
/// ends of other walls, and to a whole inch.
public struct PlanSnap: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case end, wall, free }
    public let point: CGPoint
    public let kind: Kind
    /// Guides to show: the points it was lined up with.
    public let linedUpWith: [CGPoint]

    /// - `start`: the other end of the wall being drawn or stretched.
    /// - `without`: ends that are moving along, which are nothing to join.
    /// - `reach`: how near counts, in meters: a finger's width on screen, whatever the zoom.
    public static func of(_ point: CGPoint, on plan: DrawnPlan, from start: CGPoint? = nil, without moving: Set<WallEnd> = [],
                          reach: Double) -> PlanSnap {
        let reach = reach.isFinite ? max(reach, 0) : 0
        let point = CGPoint(x: point.x.isFinite ? min(max(point.x, 0), plan.paper.width) : 0,
                            y: point.y.isFinite ? min(max(point.y, 0), plan.paper.height) : 0)
        func far(_ other: CGPoint) -> Double { hypot(other.x - point.x, other.y - point.y) }
        func usable(_ spot: CGPoint) -> Bool { start.map { hypot($0.x - spot.x, $0.y - spot.y) >= DrawnPlan.leastWall } ?? true }

        let ends = plan.walls.flatMap { wall in
            DrawnPlan.End.allCases.filter { !moving.contains(WallEnd(wall.id, $0)) }.map { wall.end($0) }
        }.filter(usable)
        if let nearest = ends.min(by: { far($0) < far($1) }), far(nearest) <= reach {
            return PlanSnap(point: nearest, kind: .end, linedUpWith: [])
        }

        // Straight across or up and down, when nearly so.
        var across = false, upright = false
        if let start {
            let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
            across = dy <= max(reach, dx * 0.07) && dx >= dy
            upright = dx <= max(reach, dy * 0.07) && dy > dx
        }

        // Onto a wall: where the straight line meets it, or else its nearest spot.
        let hosts = plan.walls.filter { wall in !DrawnPlan.End.allCases.contains { moving.contains(WallEnd(wall.id, $0)) } }
        if let host = hosts.min(by: { $0.nearest(to: point).distance < $1.nearest(to: point).distance }),
           host.nearest(to: point).distance <= reach {
            var spot = host.point(at: host.nearest(to: point).at)
            if let start, across || upright, let meets = crossing(host, through: start, across: across),
               hypot(meets.x - point.x, meets.y - point.y) <= reach * 2 { spot = meets }
            if usable(spot) {
                return PlanSnap(point: CGPoint(x: PlanLength.rounded(spot.x), y: PlanLength.rounded(spot.y)), kind: .wall, linedUpWith: [])
            }
        }

        var x = point.x, y = point.y
        var guides: [CGPoint] = []
        if across, let start { y = start.y } else if let line = ends.min(by: { abs($0.y - y) < abs($1.y - y) }), abs(line.y - y) <= reach / 2 {
            y = line.y
            guides.append(line)
        } else { y = inch(y) }
        if upright, let start { x = start.x } else if let line = ends.min(by: { abs($0.x - x) < abs($1.x - x) }), abs(line.x - x) <= reach / 2 {
            x = line.x
            guides.append(line)
        } else { x = inch(x) }
        // A whole inch long, along a straight line.
        if let start, guides.isEmpty {
            if across { x = start.x + inch(x - start.x) }
            if upright { y = start.y + inch(y - start.y) }
        }
        return PlanSnap(point: CGPoint(x: PlanLength.rounded(min(max(x, 0), plan.paper.width)),
                                       y: PlanLength.rounded(min(max(y, 0), plan.paper.height))), kind: .free, linedUpWith: guides)
    }

    private static func inch(_ value: Double) -> Double { (value / PlanLength.inch).rounded() * PlanLength.inch }

    /// Where a line straight across (or up and down) through a point meets a wall.
    private static func crossing(_ wall: DrawnPlan.Wall, through point: CGPoint, across: Bool) -> CGPoint? {
        let along = across ? wall.b.y - wall.a.y : wall.b.x - wall.a.x
        guard abs(along) > 1e-6 else { return nil }
        let t = (across ? point.y - wall.a.y : point.x - wall.a.x) / along
        guard (0...1).contains(t) else { return nil }
        return CGPoint(x: wall.a.x + (wall.b.x - wall.a.x) * t, y: wall.a.y + (wall.b.y - wall.a.y) * t)
    }
}

// MARK: - What is under a finger or the pointer

/// Something on a drawn plan that can be selected.
public enum PlanPart: Hashable, Sendable {
    case wall(Int), opening(Int), room(Int)
}

extension DrawnPlan {
    /// What a tap at a point is on: a room's name or a door before the wall it is in, within `reach` meters.
    public func part(at point: CGPoint, reach: Double) -> PlanPart? {
        let name = nameSize
        if let room = rooms.last(where: {
            abs($0.at.x - point.x) <= max(reach, Double($0.name.count) * name * 0.3) && abs($0.at.y - point.y) <= max(reach, name * 0.7)
        }), nearestWall(to: point).map({ $0.distance > reach / 2 }) ?? true { return .room(room.id) }
        let near = openings.compactMap { opening -> (Int, Double)? in
            guard let wall = wall(opening.wall) else { return nil }
            let spot = wall.nearest(to: point)
            let beside = max(opening.from - spot.at, spot.at - opening.to, 0)
            let far = hypot(spot.distance, beside)
            return far <= max(reach, wall.thickness / 2) ? (opening.id, far + beside) : nil
        }
        if let opening = near.min(by: { $0.1 < $1.1 }), nearestWall(to: point).map({ opening.1 <= $0.distance + reach / 2 }) ?? true {
            return .opening(opening.0)
        }
        return nearestWall(to: point).flatMap { $0.distance <= max(reach, (wall($0.id)?.thickness ?? 0) / 2) ? .wall($0.id) : nil }
    }

    public func nearestWall(to point: CGPoint) -> (id: Int, at: Double, distance: Double)? {
        walls.map { wall in
            let spot = wall.nearest(to: point)
            return (id: wall.id, at: spot.at, distance: spot.distance)
        }.min { $0.distance < $1.distance }
    }

    /// How tall a room's name is drawn, in meters: the same share of the picture on every plan.
    public var nameSize: Double { max(paper.width, paper.height) * 0.02 }
}
