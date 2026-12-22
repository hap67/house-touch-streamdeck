import Foundation
import CoreGraphics

/// One end of one wall.
public struct WallEnd: Hashable, Sendable {
    public let wall: Int
    public let end: DrawnPlan.End

    public init(_ wall: Int, _ end: DrawnPlan.End) {
        self.wall = wall
        self.end = end
    }
}

/// How the items on a plan (fractions of the paper) move when the paper changes size: `x * scaleX + addX`, and the same
/// for y. Setting the scale changes nothing here: the paper grows with the drawing. Worked out from the two drawings
/// themselves (`DrawnPlan.Frame`), so it is as right for someone else's copy as for the one that was opened.
public struct PaperMove: Equatable, Sendable {
    public var scaleX = 1.0, addX = 0.0, scaleY = 1.0, addY = 0.0

    public init() {}

    /// From one copy of a plan's drawing to another: to the same spot of the ground (`DrawnPlan.Frame`).
    public init(from old: DrawnPlan, to new: DrawnPlan) {
        let by = new.frame.scale / old.frame.scale
        scaleX = old.paper.width * by / new.paper.width
        addX = (new.frame.origin.x - old.frame.origin.x * by) / new.paper.width
        scaleY = old.paper.height * by / new.paper.height
        addY = (new.frame.origin.y - old.frame.origin.y * by) / new.paper.height
    }

    /// Nothing but the rounding of the paper's size.
    public var isNothing: Bool {
        [scaleX - 1, addX, scaleY - 1, addY].allSatisfy { abs($0) < 1e-4 }
    }

    public func apply(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scaleX + addX, y: point.y * scaleY + addY)
    }
}

/// Every change to a drawn plan. Each one either gives a plan `check()` accepts, or throws a `PlanProblem` and
/// changes nothing.
extension DrawnPlan {
    private mutating func change(_ body: (inout DrawnPlan) throws -> Void) throws {
        var copy = self
        try body(&copy)
        copy.settle()
        try copy.check()
        self = copy
    }

    /// Rounds everything as it is stored, and holds what the rounding put a hair outside.
    private mutating func settle() {
        paper = CGSize(width: PlanLength.rounded(paper.width), height: PlanLength.rounded(paper.height))
        func settled(_ point: CGPoint) -> CGPoint {
            func side(_ value: Double, _ most: Double) -> Double {
                let value = PlanLength.rounded(value)
                return value < 0 && value > -Self.touching ? 0 : value > most && value < most + Self.touching ? most : value
            }
            return CGPoint(x: side(point.x, paper.width), y: side(point.y, paper.height))
        }
        for index in walls.indices {
            walls[index].a = settled(walls[index].a)
            walls[index].b = settled(walls[index].b)
            walls[index].thickness = PlanLength.rounded(walls[index].thickness)
        }
        for index in rooms.indices { rooms[index].at = settled(rooms[index].at) }
        for index in openings.indices {
            openings[index].width = PlanLength.rounded(openings[index].width)
            openings[index].at = PlanLength.rounded(openings[index].at)
        }
    }

    // MARK: What was found

    /// Takes one found wall, door, window or opening as it is. False where it can't be part of this plan.
    mutating func take(_ wall: Wall) -> Bool { (try? change { $0.walls.append(wall) }) != nil }
    mutating func take(_ opening: Opening) -> Bool { (try? change { $0.openings.append(opening) }) != nil }

    // MARK: Walls

    /// Adds a wall and returns its number.
    @discardableResult
    public mutating func addWall(from a: CGPoint, to b: CGPoint, thickness: Double = usualThickness) throws -> Int {
        let id = nextID
        try change { plan in
            plan.walls.append(Wall(id: id, a: a, b: b, thickness: thickness))
        }
        return id
    }

    /// Removes a wall with its doors, windows and openings. The walls that met it stay as they are.
    public mutating func removeWall(_ id: Int) throws {
        try change { plan in
            guard plan.wall(id) != nil else { throw PlanProblem.damaged }
            plan.walls.removeAll { $0.id == id }
            plan.openings.removeAll { $0.wall == id }
        }
    }

    /// Cuts a wall in two, `distance` meters from its first end. The first part keeps the number; returns the other's.
    /// Each door, window and opening goes with the part it is on; not through one.
    @discardableResult
    public mutating func splitWall(_ id: Int, at distance: Double) throws -> Int {
        let newID = nextID
        try change { plan in
            guard let index = plan.walls.firstIndex(where: { $0.id == id }) else { throw PlanProblem.damaged }
            let wall = plan.walls[index]
            guard distance.isFinite, distance >= Self.leastWall, wall.length - distance >= Self.leastWall else { throw PlanProblem.wallTooShort }
            guard !plan.openings.contains(where: { $0.wall == id && $0.from < distance - Self.touching && $0.to > distance + Self.touching })
            else { throw PlanProblem.openingInTheWay }
            let cut = wall.point(at: distance)
            var rest = Wall(id: newID, a: cut, b: wall.b, thickness: wall.thickness)
            rest.extra = wall.extra
            plan.walls[index].b = cut
            plan.walls.insert(rest, at: index + 1)
            for opening in plan.openings.indices where plan.openings[opening].wall == id && plan.openings[opening].at > distance {
                plan.openings[opening].wall = newID
                plan.openings[opening].at -= distance
            }
        }
        return newID
    }

    public mutating func setThickness(_ id: Int, _ thickness: Double) throws {
        try change { plan in
            guard let index = plan.walls.firstIndex(where: { $0.id == id }) else { throw PlanProblem.damaged }
            plan.walls[index].thickness = thickness
        }
    }

    /// Moves one end of a wall, and the ends of other walls exactly there with it (`alone`: not them).
    public mutating func moveEnd(_ end: WallEnd, to point: CGPoint, alone: Bool = false) throws {
        guard let wall = wall(end.wall) else { throw PlanProblem.damaged }
        let here = wall.end(end.end)
        try place(alone ? [end: point] : Dictionary(uniqueKeysWithValues: ends(at: here).map { ($0, point) }))
    }

    /// Takes one end of a wall off the walls it meets: back along its own line by 6 inches.
    public mutating func detach(_ end: WallEnd) throws {
        guard let wall = wall(end.wall) else { throw PlanProblem.damaged }
        let back = 6 * PlanLength.inch
        guard wall.length >= back + Self.leastWall else { throw PlanProblem.wallTooShort }
        try moveEnd(end, to: wall.point(at: end.end == .a ? back : wall.length - back), alone: true)
    }

    /// Whether an end of a wall meets another wall.
    public func isJoined(_ end: WallEnd) -> Bool {
        guard let here = wall(end.wall)?.end(end.end) else { return false }
        return walls.contains { $0.id != end.wall && $0.nearest(to: here).distance <= Self.touching }
    }

    /// Turns a wall round one of its ends. `degrees`: 0 runs right, 90 down, seen from its first end.
    public mutating func setDirection(_ id: Int, degrees: Double, keeping end: End = .a) throws {
        guard let wall = wall(id) else { throw PlanProblem.damaged }
        guard degrees.isFinite else { throw PlanProblem.offPaper }
        let angle = (degrees + (end == .a ? 0 : 180)) * .pi / 180, fixed = wall.end(end)
        try moveEnd(WallEnd(id, end.other), to: CGPoint(x: fixed.x + cos(angle) * wall.length, y: fixed.y + sin(angle) * wall.length))
    }

    /// Moves a whole wall, and what is joined to it. One that meets another wall only moves sideways: along its own
    /// line it would pull the walls it meets crooked.
    public mutating func moveWall(_ id: Int, by delta: CGSize) throws {
        guard let wall = wall(id) else { throw PlanProblem.damaged }
        var delta = delta
        if isJoined(id) {
            let across = CGVector(dx: -(wall.b.y - wall.a.y) / wall.length, dy: (wall.b.x - wall.a.x) / wall.length)
            let far = delta.width * across.dx + delta.height * across.dy
            delta = CGSize(width: across.dx * far, height: across.dy * far)
        }
        var moved: [WallEnd: CGPoint] = [:]
        for end in End.allCases {
            let here = wall.end(end)
            for each in ends(at: here) { moved[each] = CGPoint(x: here.x + delta.width, y: here.y + delta.height) }
        }
        try place(moved)
    }

    /// Makes one wall this long, keeping its direction: the end given stays, the other one moves with what is joined
    /// to it.
    public mutating func setLength(_ id: Int, _ length: Double, keeping end: End = .a) throws {
        guard let wall = wall(id) else { throw PlanProblem.damaged }
        guard length.isFinite, length >= Self.leastWall else { throw PlanProblem.wallTooShort }
        let fixed = wall.end(end), other = wall.end(end.other), by = length / wall.length
        try moveEnd(WallEnd(id, end.other), to: CGPoint(x: fixed.x + (other.x - fixed.x) * by, y: fixed.y + (other.y - fixed.y) * by))
    }

    /// Whether an end of the wall meets another wall, or another wall's end lies on it.
    public func isJoined(_ id: Int) -> Bool {
        guard let wall = wall(id) else { return false }
        return walls.contains { other in
            other.id != id && (End.allCases.contains { other.nearest(to: wall.end($0)).distance <= Self.touching }
                               || End.allCases.contains { wall.nearest(to: other.end($0)).distance <= Self.touching })
        }
    }

    static func same(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) <= touching }

    /// The wall ends at a point.
    func ends(at point: CGPoint) -> [WallEnd] {
        walls.flatMap { wall in End.allCases.filter { Self.same(wall.end($0), point) }.map { WallEnd(wall.id, $0) } }
    }

    /// Puts wall ends where they are told, and brings along what depends on them: an end lying on a wall that moved
    /// stays on it, as near as it can to where it was; a door keeps its distance from the end that didn't move.
    private mutating func place(_ target: [WallEnd: CGPoint]) throws {
        guard target.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { throw PlanProblem.offPaper }
        try change { plan in
            let old = plan
            for (end, point) in target { plan.put(end, at: point) }
            plan.lay(old.lying(except: Set(target.keys)))
            // Doors, windows and openings, on every wall whose length changed.
            for index in plan.openings.indices {
                guard let before = old.wall(plan.openings[index].wall), let now = plan.wall(plan.openings[index].wall),
                      abs(before.length - now.length) > 1e-9 || !Self.same(before.a, now.a) else { continue }
                let aStayed = Self.same(before.a, now.a), bStayed = Self.same(before.b, now.b)
                let at = plan.openings[index].at
                if bStayed && !aStayed {
                    plan.openings[index].at = now.length - (before.length - at)
                } else if !aStayed && !bStayed {
                    plan.openings[index].at = at / before.length * now.length
                }
            }
            for wall in plan.walls { try plan.fitOpenings(on: wall.id) }
        }
    }

    private mutating func put(_ end: WallEnd, at point: CGPoint) {
        guard let index = walls.firstIndex(where: { $0.id == end.wall }) else { return }
        if end.end == .a { walls[index].a = point } else { walls[index].b = point }
    }

    /// Wall ends that lie on the middle of another wall, with where that is.
    private struct Lying {
        let ends: [WallEnd]
        let on: Int
        var point: CGPoint
    }

    private func lying(except told: Set<WallEnd>) -> [Lying] {
        var found: [Lying] = []
        for wall in walls {
            for end in End.allCases where !told.contains(WallEnd(wall.id, end)) {
                let here = wall.end(end)
                guard !found.contains(where: { Self.same($0.point, here) }),
                      let host = walls.first(where: {
                          $0.id != wall.id && !Self.same($0.a, here) && !Self.same($0.b, here) && $0.nearest(to: here).distance <= Self.touching
                      }) else { continue }
                found.append(Lying(ends: ends(at: here).filter { !told.contains($0) }, on: host.id, point: here))
            }
        }
        return found
    }

    /// Puts ends that lay on a wall back on it. One moved wall can carry another that carries a third: again until
    /// nothing moves, within reason.
    private mutating func lay(_ lying: [Lying]) {
        for _ in 0..<8 {
            var still = true
            for each in lying {
                guard let host = wall(each.on) else { continue }
                let spot = host.point(at: host.nearest(to: each.point).at)
                for end in each.ends where wall(end.wall).map({ $0.end(end.end) != spot }) ?? false {
                    put(end, at: spot)
                    still = false
                }
            }
            if still { return }
        }
    }

    /// Pushes what hangs over an end of a shorter wall back onto it, in order, if it all still fits.
    private mutating func fitOpenings(on id: Int) throws {
        guard let length = wall(id)?.length else { return }
        let order = openings.indices.filter { openings[$0].wall == id }.sorted { openings[$0].at < openings[$1].at }
        guard !order.isEmpty else { return }
        var from = 0.0
        for index in order {
            openings[index].at = max(openings[index].at, from + openings[index].width / 2)
            from = openings[index].to
        }
        var to = length
        for index in order.reversed() {
            openings[index].at = min(openings[index].at, to - openings[index].width / 2)
            to = openings[index].from
        }
        guard to >= -Self.touching else { throw PlanProblem.noRoomOnWall }
    }

    // MARK: Doors, windows and openings

    /// Adds one as near as it can be to `distance` from the wall's first end, narrower where the wall has only that much
    /// room. Returns its number.
    @discardableResult
    public mutating func addOpening(_ kind: Opening.Kind, on wall: Int, at distance: Double) throws -> Int {
        let id = nextID
        try change { plan in
            guard plan.wall(wall) != nil else { throw PlanProblem.damaged }
            for width in [kind.usualWidth, 24 * PlanLength.inch, Self.leastOpening] where width <= kind.usualWidth {
                guard let at = plan.freeSpot(on: wall, width: width, near: distance) else { continue }
                plan.openings.append(Opening(id: id, kind: kind, wall: wall, at: at, width: width))
                return
            }
            throw PlanProblem.noRoomOnWall
        }
        return id
    }

    /// Changes one (its kind, hinge and side, width and place). A width or place the wall has no room for is refused.
    public mutating func changeOpening(_ id: Int, _ body: (inout Opening) -> Void) throws {
        try change { plan in
            guard let index = plan.openings.firstIndex(where: { $0.id == id }) else { throw PlanProblem.damaged }
            let wall = plan.openings[index].wall
            body(&plan.openings[index])
            plan.openings[index].wall = wall
        }
    }

    /// Slides one along its wall, to the free place nearest `distance`; past another one where that is nearer.
    public mutating func slideOpening(_ id: Int, to distance: Double) throws {
        try change { plan in
            guard let index = plan.openings.firstIndex(where: { $0.id == id }) else { throw PlanProblem.damaged }
            let opening = plan.openings[index]
            guard let at = plan.freeSpot(on: opening.wall, width: opening.width, near: distance, except: id) else { throw PlanProblem.noRoomOnWall }
            plan.openings[index].at = at
        }
    }

    public mutating func removeOpening(_ id: Int) throws {
        try change { plan in
            guard plan.opening(id) != nil else { throw PlanProblem.damaged }
            plan.openings.removeAll { $0.id == id }
        }
    }

    /// The middle of the free place on a wall nearest `distance` that takes this width, clear of the corners where there
    /// is room for that.
    func freeSpot(on id: Int, width: Double, near distance: Double, except: Int? = nil) -> Double? {
        guard let wall = wall(id), distance.isFinite, width.isFinite else { return nil }
        let others = openings(on: id).filter { $0.id != except }
        for corner in [min(wall.thickness / 2, 0.1), 0] {
            var from = corner
            var best: Double?
            for (start, end) in others.map({ ($0.from, $0.to) }) + [(wall.length - corner, wall.length)] {
                if start - from >= width - 1e-9 {
                    let at = min(max(distance, from + width / 2), start - width / 2)
                    if best == nil || abs(at - distance) < abs(best! - distance) { best = at }
                }
                from = max(from, end)
            }
            if let best { return best }
        }
        return nil
    }

    // MARK: Rooms

    @discardableResult
    public mutating func addRoom(_ name: String, at point: CGPoint) throws -> Int {
        let id = nextID
        try change { $0.rooms.append(Room(id: id, name: Self.cleanName(name), at: point)) }
        return id
    }

    public mutating func renameRoom(_ id: Int, _ name: String) throws {
        try change { plan in
            guard let index = plan.rooms.firstIndex(where: { $0.id == id }) else { throw PlanProblem.damaged }
            plan.rooms[index].name = Self.cleanName(name)
        }
    }

    public mutating func moveRoom(_ id: Int, to point: CGPoint) throws {
        try change { plan in
            guard let index = plan.rooms.firstIndex(where: { $0.id == id }) else { throw PlanProblem.damaged }
            plan.rooms[index].at = point
        }
    }

    public mutating func removeRoom(_ id: Int) throws {
        try change { plan in
            guard plan.room(id) != nil else { throw PlanProblem.damaged }
            plan.rooms.removeAll { $0.id == id }
        }
    }

    // MARK: Scale and paper

    /// "This wall is 14 feet": everything grows or shrinks with the wall, the paper too, so nothing moves on the
    /// picture. Walls keep their thickness, which is chosen as a real size. Returns what everything was multiplied by.
    @discardableResult
    public mutating func setScale(_ id: Int, is length: Double) throws -> Double {
        guard let wall = wall(id) else { throw PlanProblem.damaged }
        guard length.isFinite, length > 0 else { throw PlanProblem.scale }
        let by = length / wall.length
        do {
            try change { plan in
                let lying = plan.lying(except: [])
                func scaled(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * by, y: point.y * by) }
                plan.paper = CGSize(width: plan.paper.width * by, height: plan.paper.height * by)
                plan.frame.origin = scaled(plan.frame.origin)
                plan.frame.scale *= by
                for index in plan.walls.indices {
                    plan.walls[index].a = scaled(plan.walls[index].a)
                    plan.walls[index].b = scaled(plan.walls[index].b)
                }
                for index in plan.openings.indices {
                    plan.openings[index].at *= by
                    plan.openings[index].width *= by
                }
                for index in plan.rooms.indices { plan.rooms[index].at = scaled(plan.rooms[index].at) }
                // The rounding of a much smaller plan would grow with it.
                plan.lay(lying.map { Lying(ends: $0.ends, on: $0.on, point: scaled($0.point)) })
                plan.measured = true
            }
        } catch {
            throw PlanProblem.scale
        }
        return by
    }

    public enum Side: String, CaseIterable, Identifiable, Sendable {
        case left, right, top, bottom
        public var id: String { rawValue }
        public var label: String { rawValue.capitalized }
    }

    /// Adds paper on one side, or takes some away (`meters` below 0).
    public mutating func addPaper(_ side: Side, _ meters: Double) throws {
        guard meters.isFinite else { throw PlanProblem.paperSize }
        let across = side == .left || side == .right
        try setPaper(CGSize(width: paper.width + (across ? meters : 0), height: paper.height + (across ? 0 : meters)),
                     left: side == .left ? meters : 0, top: side == .top ? meters : 0)
    }

    /// Room left round a drawing when its paper is cut to it.
    public static let margin = 0.6096        // 2 feet

    /// Less is enough round a door that opens outward and a name that is wider than its room.
    static let slimMargin = 0.1524           // 6 inches

    /// Cuts the paper to the drawing: every wall with `margin` round it, every door's swing and name with `slimMargin`.
    public mutating func trimPaper() throws {
        guard !isEmpty else { return }
        var plan = self
        // Names are a share of the paper, so on new paper they have another size: again, until it fits.
        for _ in 0..<8 {
            let around = plan.drawn
            let size = CGSize(width: max(around.width, Self.paperSides.lowerBound), height: max(around.height, Self.paperSides.lowerBound))
            let left = (size.width - around.width) / 2 - around.minX, top = (size.height - around.height) / 2 - around.minY
            if [left, top, size.width - plan.paper.width, size.height - plan.paper.height].allSatisfy({ abs($0) < 0.002 }) { break }
            try plan.setPaper(size, left: left, top: top)
        }
        self = plan
    }

    /// What the drawing takes up, its margins included.
    private var drawn: CGRect {
        var low = CGPoint(x: Double.infinity, y: .infinity), high = CGPoint(x: -Double.infinity, y: -.infinity)
        func take(_ point: CGPoint, _ width: Double, _ height: Double) {
            low = CGPoint(x: min(low.x, point.x - width), y: min(low.y, point.y - height))
            high = CGPoint(x: max(high.x, point.x + width), y: max(high.y, point.y + height))
        }
        for wall in walls { for end in End.allCases { take(wall.end(end), Self.margin, Self.margin) } }
        for opening in openings where opening.kind == .door {
            guard let wall = wall(opening.wall) else { continue }
            for point in DrawnPlanPicture.swing(of: opening, on: wall) { take(point, Self.slimMargin, Self.slimMargin) }
        }
        for room in rooms {
            let size = DrawnPlanPicture.size(of: room.name, nameSize)
            take(room.at, size.width / 2 + Self.slimMargin, size.height / 2 + Self.slimMargin)
        }
        return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }

    /// New paper, with the drawing moved right by `left` and down by `top` on it.
    private mutating func setPaper(_ size: CGSize, left: Double, top: Double) throws {
        try change { plan in
            plan.paper = size
            func shift(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + left, y: point.y + top) }
            plan.frame.origin = shift(plan.frame.origin)
            for index in plan.walls.indices {
                plan.walls[index].a = shift(plan.walls[index].a)
                plan.walls[index].b = shift(plan.walls[index].b)
            }
            for index in plan.rooms.indices { plan.rooms[index].at = shift(plan.rooms[index].at) }
        }
    }
}
