import Foundation
import CoreGraphics
import Observation

/// The drawing screen's workings, apart from the view so they can be tested: the tools, what is selected, drags, and
/// undo. Points are meters on the paper; `reach` is how near a finger or the pointer has to be, in meters at the zoom of
/// the moment.
@MainActor
@Observable
public final class DrawnPlanEditor {
    public enum Tool: String, CaseIterable, Identifiable, Sendable {
        case select, wall, door, window, opening, room
        public var id: String { rawValue }
        public var label: String { self == .select ? "Select" : rawValue.capitalized }
        public var kind: DrawnPlan.Opening.Kind? { DrawnPlan.Opening.Kind(rawValue: rawValue) }
    }

    /// One state of the drawing, as undo keeps it.
    struct State: Equatable {
        var plan: DrawnPlan
        var trace: PlanTrace?
    }

    /// What can't be changed here: while what was found in a picture is checked, everything the plan had before.
    private let kept: DrawnPlan?
    public static let keptWhy = "On the plan already. Change it after Add."
    private static let movesKept = "Something on the plan already would change with it. Detach it first, or change it after Add."

    private var state: State
    private var done: [State] = []
    private var undone: [State] = []
    static let mostSteps = 200

    /// Moves with every change that counts, for keeping the draft.
    public private(set) var revision = 0

    public var tool = Tool.select {
        didSet { if tool != oldValue { stopWall(); selection = nil } }
    }
    public var selection: PlanPart?
    /// Why the last thing couldn't be done; nil when it could.
    public var problem: String? {
        didSet { if problem != nil { refusals += 1 } }
    }
    /// Moves with every problem, also one with the same words as the last, so each is spoken.
    public private(set) var refusals = 0

    /// The wall being drawn: where it starts, and where it would end now.
    public private(set) var wallFrom: CGPoint?
    public private(set) var wallTo: CGPoint?
    public private(set) var guides: [CGPoint] = []

    private enum Moving {
        case wall(Int), end(WallEnd), opening(Int), room(Int), drawing, trace
        /// Something that stays where it is.
        case kept
    }
    private var moving: Moving?
    private var movingFrom = CGPoint.zero
    /// The drawing with the drag so far in it.
    private var preview: State?

    public init(plan: DrawnPlan, trace: PlanTrace? = nil) {
        state = State(plan: plan, trace: trace)
        kept = nil
    }

    /// Everything in `kept` is in `plan` too, and stays as it is.
    init(plan: DrawnPlan, trace: PlanTrace?, keeping kept: DrawnPlan) {
        state = State(plan: plan, trace: trace)
        self.kept = kept
    }

    public func isKept(_ part: PlanPart) -> Bool { kept?.has(part) ?? false }

    /// The drawing as it shows now, a drag included.
    public var plan: DrawnPlan { (preview ?? state).plan }
    /// The drawing without a drag still going on.
    public var settled: DrawnPlan { state.plan }
    public var trace: PlanTrace? { (preview ?? state).trace }
    public var isDragging: Bool { moving != nil }

    // MARK: Changing

    /// Makes one change as one step. False, with `problem` saying why, when it can't be made. The picture to trace goes
    /// along with the paper and the scale: it lies where it lay under the drawing.
    @discardableResult
    public func change(_ body: (inout DrawnPlan) throws -> Void) -> Bool {
        changeState { state in
            let before = state.plan.frame
            try body(&state.plan)
            state.trace?.follow(from: before, to: state.plan.frame)
        }
    }

    /// Whether a change would do anything. One that is refused counts: trying it says why.
    public func changes(_ body: (inout DrawnPlan) throws -> Void) -> Bool {
        var plan = state.plan
        do { try body(&plan) } catch { return true }
        return plan != state.plan
    }

    /// "This wall is 14 feet".
    @discardableResult
    public func setScale(_ wall: Int, is length: Double) -> Bool {
        change { try $0.setScale(wall, is: length) }
    }

    @discardableResult
    public func changeTrace(_ body: (inout PlanTrace?) -> Void) -> Bool {
        changeState { state in
            body(&state.trace)
            if state.trace?.isUsable == false { throw PlanProblem.paperSize }
        }
    }

    func changeStateForTrace(_ body: (inout DrawnPlan, inout PlanTrace?) -> Void) {
        changeState { state in
            body(&state.plan, &state.trace)
            try state.plan.check()
        }
    }

    /// The drawing and its picture, without a drag still going on.
    var settledState: State { state }

    @discardableResult
    func changeState(_ body: (inout State) throws -> Void) -> Bool {
        cancelDrag()
        var next = state
        do { try body(&next) } catch {
            problem = error.localizedDescription
            return false
        }
        guard keepsAll(next.plan) else {
            problem = Self.movesKept
            return false
        }
        problem = nil
        commit(next)
        return true
    }

    /// The one place every change passes, a drag's steps too.
    private func keepsAll(_ plan: DrawnPlan) -> Bool { kept.map(plan.hasAll(of:)) ?? true }

    private func commit(_ next: State) {
        guard next != state else { return }
        done.append(state)
        if done.count > Self.mostSteps { done.removeFirst() }
        undone = []
        state = next
        revision += 1
        dropLostSelection()
    }

    private func dropLostSelection() {
        switch selection {
        case .wall(let id)?: if state.plan.wall(id) == nil { selection = nil }
        case .opening(let id)?: if state.plan.opening(id) == nil { selection = nil }
        case .room(let id)?: if state.plan.room(id) == nil { selection = nil }
        case nil: break
        }
    }

    // MARK: Undo

    public var canUndo: Bool { !done.isEmpty }
    public var canRedo: Bool { !undone.isEmpty }

    public func undo() { step(&done, &undone) }
    public func redo() { step(&undone, &done) }

    private func step(_ from: inout [State], _ to: inout [State]) {
        cancelDrag()
        guard let next = from.popLast() else { return }
        to.append(state)
        state = next
        problem = nil
        wallFrom = nil
        wallTo = nil
        guides = []
        revision += 1
        dropLostSelection()
    }

    // MARK: Taps

    /// A tap, or a click, with the tool in hand.
    public func tap(_ point: CGPoint, reach: Double) {
        cancelDrag()
        problem = nil
        switch tool {
        case .select:
            selection = plan.part(at: point, reach: reach)
        case .wall:
            tapWall(point, reach: reach)
        case .door, .window, .opening:
            guard let kind = tool.kind, let near = plan.nearestWall(to: point), near.distance <= reach * 1.5 else {
                problem = "Tap a wall: doors, windows and openings belong to one."
                return
            }
            add(kind, on: near.id, at: near.at)
        case .room:
            addRoom("Room", at: point)
        }
    }

    /// Adds one to a wall and selects it.
    public func add(_ kind: DrawnPlan.Opening.Kind, on wall: Int, at distance: Double? = nil) {
        var id = 0
        let middle = (state.plan.wall(wall)?.length ?? 0) / 2
        if change({ id = try $0.addOpening(kind, on: wall, at: distance ?? middle) }) { selection = .opening(id) }
    }

    /// Adds a room's name and selects it, to be named.
    public func addRoom(_ name: String, at point: CGPoint) {
        var id = 0
        if change({ id = try $0.addRoom(name, at: point) }) { selection = .room(id) }
    }

    /// The first tap starts a wall; each one after ends it and starts the next there, until one ends on a wall that was
    /// there already.
    private func tapWall(_ point: CGPoint, reach: Double) {
        let snap = PlanSnap.of(point, on: plan, from: wallFrom, reach: reach)
        guard let from = wallFrom else {
            wallFrom = snap.point
            return
        }
        // The same spot again: that was the end of it.
        guard hypot(point.x - from.x, point.y - from.y) > reach / 2, snap.point != from else { return stopWall() }
        guard change({ try $0.addWall(from: from, to: snap.point) }) else { return }
        wallFrom = snap.kind == .free ? snap.point : nil
        wallTo = nil
        guides = []
    }

    /// Where the pointer is, between two taps.
    public func hover(_ point: CGPoint, reach: Double) {
        guard tool == .wall, moving == nil, let from = wallFrom else { return }
        let snap = PlanSnap.of(point, on: plan, from: from, reach: reach)
        wallTo = snap.point
        guides = snap.linedUpWith
    }

    /// Stops the wall that was started.
    public func stopWall() {
        wallFrom = nil
        wallTo = nil
        guides = []
    }

    /// Escape: puts back what is being dragged, else stops the wall, else clears the selection, else goes back to Select.
    /// False when there was nothing to do.
    @discardableResult
    public func escape() -> Bool {
        if moving != nil { cancelDrag(); return true }
        if wallFrom != nil { stopWall(); return true }
        if selection != nil { selection = nil; return true }
        if tool != .select { tool = .select; return true }
        return false
    }

    public func removeSelection() {
        guard let selection, mayChange(selection) else { return }
        change { plan in
            switch selection {
            case .wall(let id): try plan.removeWall(id)
            case .opening(let id): try plan.removeOpening(id)
            case .room(let id): try plan.removeRoom(id)
            }
        }
    }

    /// Moves what is selected a little: the arrow keys, and the arrows in its settings. A door only goes along its wall.
    public func nudge(_ dx: Double, _ dy: Double) {
        guard let selection else { return }
        nudge(selection, dx, dy)
    }

    public func nudge(_ part: PlanPart, _ dx: Double, _ dy: Double) {
        guard mayChange(part) else { return }
        change { try $0.nudge(part, dx, dy) }
    }

    /// False, with the reason said, for what stays as it is here.
    private func mayChange(_ part: PlanPart) -> Bool {
        guard isKept(part) else { return true }
        problem = Self.keptWhy
        return false
    }

    // MARK: Drags

    /// The tracing picture is being moved instead of the drawing.
    public var movingTrace = false

    /// A drag began. False when there is nothing there to drag: the paper moves instead.
    public func beginDrag(at point: CGPoint, reach: Double) -> Bool {
        cancelDrag()
        problem = nil
        movingFrom = point
        if movingTrace, trace != nil {
            moving = .trace
        } else if tool == .wall {
            wallFrom = PlanSnap.of(point, on: plan, reach: reach).point
            moving = .drawing
        } else if tool == .select {
            // The round handles of the selected wall come before anything they lie on.
            if case .wall(let id)? = selection, !isKept(.wall(id)), let wall = plan.wall(id),
               let end = DrawnPlan.End.allCases.min(by: { Self.far(wall.end($0), point) < Self.far(wall.end($1), point) }),
               Self.far(wall.end(end), point) <= reach {
                moving = .end(WallEnd(id, end))
            } else if let part = plan.part(at: point, reach: reach) {
                selection = part
                guard mayChange(part) else {
                    moving = .kept
                    return true
                }
                switch part {
                case .wall(let id): moving = .wall(id)
                case .opening(let id): moving = .opening(id)
                case .room(let id): moving = .room(id)
                }
            }
        }
        return moving != nil
    }

    /// The drag has got to a point. Where the drawing can't follow, it stays as it last could.
    public func drag(to point: CGPoint, reach: Double) {
        guard let moving else { return }
        let by = CGSize(width: point.x - movingFrom.x, height: point.y - movingFrom.y)
        var next = state
        do {
            switch moving {
            case .kept: return
            case .trace:
                next.trace?.x += by.width
                next.trace?.y += by.height
                guard next.trace?.isUsable == true else { return }
            case .drawing:
                let snap = PlanSnap.of(point, on: state.plan, from: wallFrom, reach: reach)
                wallTo = snap.point
                guides = snap.linedUpWith
                return
            case .wall(let id):
                // To whole inches, so what was straight to the inch stays so.
                try next.plan.moveWall(id, by: CGSize(width: Self.inches(by.width), height: Self.inches(by.height)))
            case .end(let end):
                guard let wall = state.plan.wall(end.wall) else { return }
                let here = wall.end(end.end)
                let snap = PlanSnap.of(CGPoint(x: here.x + by.width, y: here.y + by.height), on: state.plan,
                                       from: wall.end(end.end.other), without: Set(state.plan.ends(at: here)), reach: reach)
                guides = snap.linedUpWith
                try next.plan.moveEnd(end, to: snap.point)
            case .opening(let id):
                guard let opening = state.plan.opening(id), let wall = state.plan.wall(opening.wall) else { return }
                let along = (by.width * (wall.b.x - wall.a.x) + by.height * (wall.b.y - wall.a.y)) / wall.length
                try next.plan.slideOpening(id, to: opening.at + Self.inches(along))
            case .room(let id):
                guard let room = state.plan.room(id) else { return }
                try next.plan.moveRoom(id, to: CGPoint(x: min(max(room.at.x + by.width, 0), state.plan.paper.width),
                                                       y: min(max(room.at.y + by.height, 0), state.plan.paper.height)))
            }
            guard keepsAll(next.plan) else {
                if problem != Self.movesKept { problem = Self.movesKept }
                return
            }
            if problem != nil { problem = nil }
            preview = next
        } catch {
            // Once, not again at every step of the same drag.
            if problem != error.localizedDescription { problem = error.localizedDescription }
        }
    }

    /// The drag ended: what it did is one step.
    public func endDrag() {
        guard let moving else { return }
        self.moving = nil
        guides = []
        if case .drawing = moving {
            if let from = wallFrom, let to = wallTo { change { try $0.addWall(from: from, to: to) } }
            stopWall()
            return
        }
        if let preview { commit(preview) }
        preview = nil
    }

    /// Puts back what was being dragged.
    public func cancelDrag() {
        guard let moving else { return }
        self.moving = nil
        preview = nil
        guides = []
        if case .drawing = moving { stopWall() }
    }

    private static func far(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
    private static func inches(_ value: Double) -> Double { (value / PlanLength.inch).rounded() * PlanLength.inch }
}

extension DrawnPlan {
    /// Moves a part a little. A door only goes along its wall, and a wall joined to others only to its sides.
    public mutating func nudge(_ part: PlanPart, _ dx: Double, _ dy: Double) throws {
        switch part {
        case .wall(let id): try moveWall(id, by: CGSize(width: dx, height: dy))
        case .room(let id):
            guard let at = room(id)?.at else { throw PlanProblem.damaged }
            try moveRoom(id, to: CGPoint(x: at.x + dx, y: at.y + dy))
        case .opening(let id):
            guard let opening = opening(id), let wall = wall(opening.wall) else { throw PlanProblem.damaged }
            let along = (dx * (wall.b.x - wall.a.x) + dy * (wall.b.y - wall.a.y)) / wall.length
            try slideOpening(id, to: opening.at + along)
        }
    }

    /// Moves a wall's end a little, with what is joined to it.
    public mutating func nudge(_ end: WallEnd, _ dx: Double, _ dy: Double) throws {
        guard let at = wall(end.wall)?.end(end.end) else { throw PlanProblem.damaged }
        try moveEnd(end, to: CGPoint(x: at.x + dx, y: at.y + dy))
    }
}

// MARK: - The plan in words

/// What a wall, door or room is called where there is no picture to point at: in the list of everything on the plan, its
/// settings, and for VoiceOver.
extension DrawnPlan {
    public func name(of part: PlanPart) -> String {
        switch part {
        case .wall(let id):
            return "Wall \((walls.firstIndex { $0.id == id } ?? 0) + 1)"
        case .opening(let id):
            guard let opening = opening(id) else { return "" }
            return "\(opening.kind.label) on \(name(of: .wall(opening.wall)))"
        case .room(let id):
            return room(id)?.name ?? ""
        }
    }

    /// "14 feet, across, at the top".
    public func detail(of part: PlanPart, spoken: Bool = false) -> String {
        let length = spoken ? PlanLength.spoken : PlanLength.words
        switch part {
        case .wall(let id):
            guard let wall = wall(id) else { return "" }
            let way = way(of: wall)
            return "\(length(wall.length)), \(way), \(place(of: wall.point(at: wall.length / 2)))"
        case .opening(let id):
            guard let opening = opening(id), let wall = wall(opening.wall) else { return "" }
            return "\(length(opening.width)) wide, \(length(opening.from)) from the \(endName(.a, of: wall)) end"
        case .room(let id):
            return room(id).map { place(of: $0.at) } ?? ""
        }
    }

    private func way(of wall: Wall) -> String {
        let dx = abs(wall.b.x - wall.a.x), dy = abs(wall.b.y - wall.a.y)
        if dy <= dx * 0.02 { return "across" }
        if dx <= dy * 0.02 { return "up and down" }
        return "slanted"
    }

    /// "left", "right", "top" or "bottom": which end of a wall that is.
    public func endName(_ end: End, of wall: Wall) -> String {
        let here = wall.end(end), other = wall.end(end.other)
        if abs(here.x - other.x) >= abs(here.y - other.y) { return here.x < other.x ? "left" : "right" }
        return here.y < other.y ? "top" : "bottom"
    }

    /// Where on the drawing (not the paper) a point is, in nine parts.
    private func place(of point: CGPoint) -> String {
        let points = walls.flatMap { [$0.a, $0.b] } + rooms.map(\.at)
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(), let top = points.map(\.y).min(),
              let bottom = points.map(\.y).max() else { return "in the middle" }
        func third(_ value: Double, _ low: Double, _ high: Double) -> Int { high - low < 0.5 ? 1 : value < low + (high - low) / 3 ? 0 : value > high - (high - low) / 3 ? 2 : 1 }
        switch (third(point.x, left, right), third(point.y, top, bottom)) {
        case (1, 1): return "in the middle"
        case (1, 0): return "at the top"
        case (1, _): return "at the bottom"
        case (0, 1): return "at the left"
        case (_, 1): return "at the right"
        case (0, 0): return "at the top left"
        case (_, 0): return "at the top right"
        case (0, _): return "at the bottom left"
        default: return "at the bottom right"
        }
    }
}
