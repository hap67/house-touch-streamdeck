import Foundation
import CoreGraphics
import Observation

/// What was found in the picture to trace, while a person checks it: a copy of the plan's drawing with the found things on
/// it, where the picture lies (`editor`, with its own Undo). It replaces the drawing as one step, or not at all. What isn't
/// sure is marked until it has been looked at. What the plan had before can be seen and added to, but not changed
/// (`DrawnPlanEditor.isKept`): tidying up what was found can't take any of it away.
@MainActor
@Observable
public final class PlanCheck {
    public let editor: DrawnPlanEditor
    /// What to know about the whole, in sentences.
    public let remarks: [String]
    /// What the sizes written in the picture say about the scale.
    public let scaleHint: PlanScaleHint?

    /// The plan's drawing as these go into it: an empty one has taken the picture's guessed scale, and the picture lies
    /// straight.
    let base: DrawnPlanEditor.State
    /// The picture turned straight, where it had to be, for the file `base.trace` names.
    let straight: Data?
    private let start: DrawnPlan
    private let notes: [Int: FoundPlan.Note]
    /// Looked at and right.
    private var settled: Set<Int> = []

    enum Problem: LocalizedError {
        case pictureChanged
        /// Why each thing found was left out, in sentences.
        case nothingNew([String])
        var errorDescription: String? {
            switch self {
            case .pictureChanged: return "The picture to trace was changed while the Indigo Mac was reading it. Choose Find Walls again."
            case .nothingNew(let why): return (["Nothing new was found."] + why).joined(separator: " ")
            }
        }
    }

    /// `drawing`: the plan's, with the picture to trace on it.
    init(_ found: FoundPlan, words: [PlanWord], on drawing: DrawnPlanEditor.State, straight: (data: Data, file: UUID)?) throws {
        guard var trace = drawing.trace else { throw Problem.pictureChanged }
        var base = drawing
        if let straight { trace = trace.with(file: straight.file) }
        base.trace = trace
        // An empty drawing has no scale yet: the guess is better than none. One with walls keeps its own.
        if drawing.plan.isEmpty, !drawing.plan.measured, let scaled = drawing.plan.emptyPaper(times: found.plan.paper.width / trace.width) {
            base.plan = scaled
            base.trace?.follow(from: drawing.plan.frame, to: scaled.frame)
        }
        let lies = base.trace ?? trace
        func place(_ share: CGPoint) -> CGPoint { CGPoint(x: lies.x + share.x * lies.width, y: lies.y + share.y * lies.height) }
        let by = lies.width / found.plan.paper.width
        func move(_ point: CGPoint) -> CGPoint { place(CGPoint(x: point.x / found.plan.paper.width, y: point.y / found.plan.paper.height)) }

        // Beside what is drawn, under numbers of their own.
        var plan = base.plan, notes: [Int: FoundPlan.Note] = [:]
        let before = plan.nextID - 1
        var offPaper = 0, there = 0, partly = 0, openingsThere = 0, overlapping = 0, noRoom = 0, full = false
        var walls: [Int: (wall: DrawnPlan.Wall, isThere: Bool)] = [:]
        for wall in found.plan.walls {
            let moved = DrawnPlan.Wall(id: before + wall.id, a: move(wall.a), b: move(wall.b),
                                       thickness: min(max(wall.thickness * by, DrawnPlan.thicknesses.lowerBound), DrawnPlan.thicknesses.upperBound))
            if let missing = base.plan.missing(of: moved) {
                if missing > 0.3 { partly += 1 } else { there += 1 }
                walls[wall.id] = (moved, true)
            } else if plan.walls.count >= DrawnPlan.mostWalls {
                full = true
            } else if plan.take(moved) {
                walls[wall.id] = (moved, false)
                notes[moved.id] = found.notes[wall.id]
            } else {
                offPaper += 1
            }
        }
        for opening in found.plan.openings {
            guard let on = walls[opening.wall] else { continue }
            guard plan.openings.count < DrawnPlan.mostOpenings else { full = true; break }
            var moved = DrawnPlan.Opening(id: before + opening.id, kind: opening.kind, wall: on.wall.id, at: opening.at * by,
                                          width: min(opening.width * by, on.wall.length), hinge: opening.hinge, opensRight: opening.opensRight)
            if on.isThere {
                // The wall is drawn already, perhaps the other way round or in pieces. What lies whole on one is offered there.
                guard let same = base.plan.move(moved, from: on.wall) else { noRoom += 1; continue }
                moved = same
                let drawn = base.plan.openings(on: same.wall).filter { $0.from < same.to && $0.to > same.from }
                // Another kind there, or one that only reaches into it, is something to look at.
                if drawn.contains(where: { $0.kind == same.kind && min($0.to, same.to) - max($0.from, same.from) >= min($0.width, same.width) / 2 }) {
                    openingsThere += 1
                    continue
                }
                if !drawn.isEmpty { overlapping += 1; continue }
            }
            if plan.take(moved) { notes[moved.id] = found.notes[opening.id] } else { noRoom += 1 }
        }
        // Names only where a room can be: walls on three sides or more, and nothing drawn there has one yet.
        for name in PlanWord.names(in: words) where plan.rooms.count < DrawnPlan.mostRooms {
            let at = place(name.middle), room = plan.room(around: at)
            guard [room.left, room.right, room.up, room.down].compactMap({ $0 }).count >= 3,
                  !base.plan.rooms.contains(where: { hypot($0.at.x - at.x, $0.at.y - at.y) < 0.6 }),
                  let id = try? plan.addRoom(name.text, at: at) else { continue }
            notes[id] = .init(sure: name.sure, why: [], part: 1)
        }
        var remarks: [String] = []
        let same = [there == 0 ? nil : there == 1 ? "1 wall" : "\(there) walls", openingsThere == 0 ? nil : Self.openings(openingsThere)].compactMap { $0 }
        if !same.isEmpty {
            remarks.append("\(same.joined(separator: " and "))\(openingsThere == 0 ? " that" : "") \(there + openingsThere == 1 ? "was found is" : "were found are") "
                + "on the plan already and left out.")
        }
        if partly > 0 {
            remarks.append("\(partly == 1 ? "1 wall that was found is" : "\(partly) walls that were found are") only partly on the plan. "
                + "The rest isn\u{2019}t offered: compare \(partly == 1 ? "it" : "them") with the picture.")
        }
        if overlapping > 0 {
            remarks.append("\(Self.openings(overlapping)) \(overlapping == 1 ? "was found overlaps" : "were found overlap") something different on the plan "
                + "and \(overlapping == 1 ? "is" : "are") left out: compare \(overlapping == 1 ? "it" : "them") with the picture.")
        }
        if noRoom > 0 { remarks.append("\(Self.openings(noRoom)) \(noRoom == 1 ? "was found has" : "were found have") no room on the walls here and \(noRoom == 1 ? "is" : "are") left out.") }
        if full, !found.warnings.contains("tooMany") { remarks.append(FoundPlan.tooMany) }
        if offPaper > 0 { remarks.append("\(offPaper == 1 ? "1 wall" : "\(offPaper) walls") beside the paper or too short to draw \(offPaper == 1 ? "is" : "are") left out.") }
        guard !plan.hasSameParts(as: base.plan) else { throw there + partly > 0 ? Problem.nothingNew(remarks) : FoundPlan.Problem.nothing("noWalls") }
        self.remarks = found.remarks + remarks
        self.notes = notes
        self.base = base
        self.straight = straight?.data
        scaleHint = base.plan.measured ? nil : PlanScaleHint.read(words, on: plan, at: place)
        start = plan
        // As they are now: adding something puts everything on whole millimeters.
        var own = plan
        own.walls.removeAll { !base.plan.has(.wall($0.id)) }
        own.openings.removeAll { !base.plan.has(.opening($0.id)) }
        own.rooms.removeAll { !base.plan.has(.room($0.id)) }
        editor = DrawnPlanEditor(plan: plan, trace: base.trace, keeping: own)
    }

    /// "2 doors, windows or openings that", for a sentence that goes on.
    private nonisolated static func openings(_ count: Int) -> String {
        count == 1 ? "1 door, window or opening that" : "\(count) doors, windows or openings that"
    }

    // MARK: What is unsure

    /// Whether adding this would leave the drawing as it is: everything found has been left out.
    public var addsNothing: Bool { parts(new: true).isEmpty }

    /// Found, or drawn while checking; not what the plan had already.
    public func isNew(_ part: PlanPart) -> Bool { !editor.isKept(part) }

    /// What is new, or what the plan had already: walls, then doors, windows and openings, then names.
    public func parts(new: Bool) -> [PlanPart] { editor.plan.parts.filter { isNew($0) == new } }

    /// What there is to say of something here: why it is unsure, or that it isn't new.
    public func says(_ part: PlanPart) -> String? { isNew(part) ? doubt(part) : DrawnPlanEditor.keptWhy }

    public var hasChanges: Bool { editor.settled != start || !settled.isEmpty }

    /// Not sure, and nobody has said it is right yet. Changing what a door or window is says so too. Compared with what was
    /// found, because the number of something deleted can be given to something drawn here.
    public func isUnsure(_ part: PlanPart) -> Bool {
        let id = part.id
        guard notes[id] != nil, !settled.contains(id) else { return false }
        switch part {
        case .wall:
            guard let now = editor.plan.wall(id), let then = start.wall(id) else { return false }
            return FoundPlan.isUnsure(notes[id], nil) && now.thickness == then.thickness
        case .room:
            guard let now = editor.plan.room(id), let then = start.room(id) else { return false }
            return (notes[id]?.sure ?? 0) < 0.5 && now.name == then.name
        case .opening:
            guard let now = editor.plan.opening(id), let then = start.opening(id) else { return false }
            return FoundPlan.isUnsure(notes[id], then.kind) && now.kind == then.kind && now.wall == then.wall && now.hinge == then.hinge
                && now.opensRight == then.opensRight && now.width == then.width
        }
    }

    public var unsure: [PlanPart] {
        editor.plan.parts.filter(isUnsure)
    }

    /// Why something is unsure, as a sentence.
    public func doubt(_ part: PlanPart) -> String? {
        guard isUnsure(part) else { return nil }
        if case .room = part { return "Unsure: it was hard to read." }
        let why = FoundPlan.doubts(notes[part.id]?.why ?? [])
        return why.isEmpty ? "Unsure." : "Unsure: \(why.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."
    }

    public func isRight(_ part: PlanPart) { settled.insert(part.id) }

    /// Selects the next unsure thing after the one selected.
    public func selectNextUnsure() {
        let unsure = unsure
        guard let first = unsure.first else { return }
        let now = editor.selection.flatMap { unsure.firstIndex(of: $0) }
        editor.tool = .select
        editor.selection = now.map { unsure[($0 + 1) % unsure.count] } ?? first
    }

    // MARK: Leaving out

    /// The separate drawings in the picture that still have something here, with how many walls.
    public var drawings: [(part: Int, walls: Int)] {
        let walls = Dictionary(grouping: editor.plan.walls.compactMap { start.wall($0.id) == nil ? nil : notes[$0.id]?.part }, by: { $0 })
        return walls.map { ($0.key, $0.value.count) }.sorted { $0.part < $1.part }
    }

    public func leaveOut(drawing part: Int) {
        leaveOut(editor.plan.walls.map { PlanPart.wall($0.id) }.filter { notes[$0.id]?.part == part })
    }

    public func leaveOutUnsure() { leaveOut(unsure) }

    private func leaveOut(_ parts: [PlanPart]) {
        editor.change { plan in
            for part in parts {
                switch part {
                case .wall(let id): try plan.removeWall(id)
                // Gone with its wall, perhaps.
                case .opening(let id): if plan.opening(id) != nil { try plan.removeOpening(id) }
                case .room(let id): try plan.removeRoom(id)
                }
            }
        }
    }

    /// What is new: "14 walls, 6 doors, 8 windows and 3 room names". Empty when nothing is (`addsNothing`).
    public var summary: String {
        let plan = editor.plan
        func count(_ number: Int, _ one: String) -> String? { number == 0 ? nil : "\(number) \(one)\(number == 1 ? "" : "s")" }
        let all = [count(plan.walls.filter { isNew(.wall($0.id)) }.count, "wall")] + DrawnPlan.Opening.Kind.allCases.map { kind in count(plan.openings.filter { $0.kind == kind && isNew(.opening($0.id)) }.count, kind.rawValue) }
            + [count(plan.rooms.filter { isNew(.room($0.id)) }.count, "room name")]
        return all.compactMap { $0 }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
}

extension PlanPart {
    var id: Int {
        switch self {
        case .wall(let id), .opening(let id), .room(let id): return id
        }
    }
}

extension PlanTrace {
    func with(file: UUID) -> PlanTrace {
        var copy = PlanTrace(shape: shape, on: CGSize(width: 1, height: 1), file: file)
        (copy.x, copy.y, copy.width, copy.strength) = (x, y, width, strength)
        return copy
    }
}

extension DrawnPlan {
    /// An empty drawing at another scale, as `setScale` would leave it; nil where the paper would be too small or large.
    func emptyPaper(times by: Double) -> DrawnPlan? {
        guard walls.isEmpty, by.isFinite, by > 0 else { return nil }
        var plan = self
        plan.paper = CGSize(width: PlanLength.rounded(paper.width * by), height: PlanLength.rounded(paper.height * by))
        plan.frame.origin = CGPoint(x: frame.origin.x * by, y: frame.origin.y * by)
        plan.frame.scale *= by
        return (try? plan.check()) == nil ? nil : plan
    }

    var parts: [PlanPart] { walls.map { .wall($0.id) } + openings.map { .opening($0.id) } + rooms.map { .room($0.id) } }

    func has(_ part: PlanPart) -> Bool {
        switch part {
        case .wall(let id): return wall(id) != nil
        case .opening(let id): return opening(id) != nil
        case .room(let id): return room(id) != nil
        }
    }

    /// Whether everything on `other` is on this plan too, unchanged.
    func hasAll(of other: DrawnPlan) -> Bool {
        other.walls.allSatisfy { wall($0.id) == $0 } && other.openings.allSatisfy { opening($0.id) == $0 } && other.rooms.allSatisfy { room($0.id) == $0 }
    }

    func hasSameParts(as other: DrawnPlan) -> Bool { walls == other.walls && openings == other.openings && rooms == other.rooms }

    /// Something on `wall`, which isn't on this plan, as it would be on the wall that is drawn in the same place: on the
    /// paper it stays where it was. Nil when there is none it lies on whole.
    func move(_ opening: Opening, from wall: Wall) -> Opening? {
        let middle = wall.point(at: opening.at)
        func fits(_ other: Wall) -> (at: Double, distance: Double)? {
            guard abs(Self.cosine(other, wall)) > 0.98 else { return nil }
            let near = other.nearest(to: middle)
            return near.distance <= max(other.thickness, wall.thickness) / 2 + 0.1 && near.at >= opening.width / 2 && near.at + opening.width / 2 <= other.length ? near : nil
        }
        let on = walls.compactMap { wall in fits(wall).map { (wall: wall, at: $0.at, distance: $0.distance) } }
        guard let best = on.min(by: { $0.distance < $1.distance }) else { return nil }
        let along = Self.cosine(best.wall, wall) > 0
        return Opening(id: opening.id, kind: opening.kind, wall: best.wall.id, at: best.at, width: opening.width,
                       hinge: along ? opening.hinge : opening.hinge.other, opensRight: along == opening.opensRight)
    }

    /// How many meters of a wall aren't on this plan, where walls lie for most of its length. Nil where they don't: it is new.
    func missing(of new: Wall) -> Double? {
        let alike = walls.filter { abs(Self.cosine($0, new)) > 0.98 }
        guard !alike.isEmpty else { return nil }
        let steps = min(max(Int(new.length / 0.05), 20), 400)
        let bare = (0..<steps).filter { step in
            let spot = new.point(at: (Double(step) + 0.5) / Double(steps) * new.length)
            return !alike.contains { $0.nearest(to: spot).distance <= max($0.thickness, new.thickness) / 2 + 0.1 }
        }
        let share = Double(bare.count) / Double(steps)
        return share <= 0.3 ? share * new.length : nil
    }
}
