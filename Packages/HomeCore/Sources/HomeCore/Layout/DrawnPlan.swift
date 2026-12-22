import Foundation
import CoreGraphics

/// A floorplan as what it is made of, rather than as a picture: walls (straight lines with a thickness), the doors,
/// windows and openings in them, room names, and a real scale. Drawn by hand today; an image or a LiDAR scan is to
/// end in the same model (BACKLOG.md, "Building floorplans from a LiDAR scan").
///
/// - **Units:** meters, from the top left of the paper, x to the right and y down, kept to a tenth of a millimeter.
///   Meters because that is what RoomPlan gives, and it leaves one unit in the file; a tenth of a millimeter holds
///   every whole and half inch exactly, so a person, who only ever sees feet and inches (`PlanLength`), loses nothing.
/// - **The paper** (`paper`) is what the plan's picture shows. Items placed on the plan are fractions of it, exactly
///   as on a plan that is an image, so it never changes size without them (`PaperMove`). `frame` tells any two copies
///   of one plan's drawing apart in that: what lay where on one paper lies where on the other.
/// - **Two walls are joined** where an end of one is exactly an end of the other, or lies on it. Nothing else is
///   stored about it: moving a wall takes what is joined to it along (`DrawnPlanEdits.swift`).
/// - **Doors, windows and openings live on a wall:** `at` is how far their middle is from the wall's first end.
///
/// Every change leaves a plan that `check()` accepts, or changes nothing. What is read is held to the same rules: a
/// stored plan this build can't read as a whole isn't shown or changed by halves (`DrawnPlanFile`).
public struct DrawnPlan: Equatable, Sendable {
    public struct Wall: Equatable, Identifiable, Sendable {
        public let id: Int
        public var a: CGPoint
        public var b: CGPoint
        public var thickness: Double
        public var extra: [String: JSONValue] = [:]

        public init(id: Int, a: CGPoint, b: CGPoint, thickness: Double = DrawnPlan.usualThickness) {
            self.id = id
            self.a = a
            self.b = b
            self.thickness = thickness
        }

        public var length: Double { hypot(b.x - a.x, b.y - a.y) }

        /// The spot `distance` meters from the first end.
        public func point(at distance: Double) -> CGPoint {
            let t = length > 0 ? distance / length : 0
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        /// How far from the first end the spot on the wall nearest a point is, and how far that point is from it.
        public func nearest(to point: CGPoint) -> (at: Double, distance: Double) {
            let length = length
            guard length > 0 else { return (0, hypot(point.x - a.x, point.y - a.y)) }
            let along = ((point.x - a.x) * (b.x - a.x) + (point.y - a.y) * (b.y - a.y)) / length
            let at = min(max(along, 0), length)
            let spot = self.point(at: at)
            return (at, hypot(point.x - spot.x, point.y - spot.y))
        }

        public func end(_ end: End) -> CGPoint { end == .a ? a : b }
    }

    /// Which end of a wall.
    public enum End: String, CaseIterable, Sendable {
        case a, b
        public var other: End { self == .a ? .b : .a }
    }

    public struct Opening: Equatable, Identifiable, Sendable {
        public enum Kind: String, CaseIterable, Identifiable, Sendable {
            case door, window, opening
            public var id: String { rawValue }
            public var label: String {
                switch self {
                case .door: return "Door"
                case .window: return "Window"
                case .opening: return "Opening"
                }
            }
            /// The width a new one gets.
            public var usualWidth: Double {
                switch self {
                case .door: return 32 * PlanLength.inch
                case .window, .opening: return 36 * PlanLength.inch
                }
            }
        }

        public let id: Int
        public var kind: Kind
        public var wall: Int
        /// How far the middle is from the wall's first end.
        public var at: Double
        public var width: Double
        /// Doors: the end of the wall the hinges are nearer, and whether it opens to the right of the wall, looking
        /// from its first end to its second.
        public var hinge: End
        public var opensRight: Bool
        public var extra: [String: JSONValue] = [:]

        public init(id: Int, kind: Kind, wall: Int, at: Double, width: Double, hinge: End = .a, opensRight: Bool = true) {
            self.id = id
            self.kind = kind
            self.wall = wall
            self.at = at
            self.width = width
            self.hinge = hinge
            self.opensRight = opensRight
        }

        public var from: Double { at - width / 2 }
        public var to: Double { at + width / 2 }
    }

    public struct Room: Equatable, Identifiable, Sendable {
        public let id: Int
        public var name: String
        /// The middle of the name.
        public var at: CGPoint
        public var extra: [String: JSONValue] = [:]

        public init(id: Int, name: String, at: CGPoint) {
            self.id = id
            self.name = name
            self.at = at
        }
    }

    /// Where the paper the plan began on lies now: where its top left corner is on this paper, in meters, and how much
    /// its drawing has been scaled since. Two copies of a plan's drawing, however each was changed, share that first
    /// paper, so a spot on one can be found on the other exactly. Never set anew for a plan that is stored.
    public struct Frame: Equatable, Sendable {
        public var origin = CGPoint.zero
        public var scale = 1.0

        public init() {}

        var isUsable: Bool {
            [origin.x, origin.y].allSatisfy { $0.isFinite && abs($0) < 1e7 } && scale.isFinite && (1e-6...1e6).contains(scale)
        }
    }

    public var paper: CGSize
    public var frame = Frame()
    /// A person has given a real length, so the feet and inches are real ones.
    public var measured: Bool
    public var walls: [Wall]
    public var openings: [Opening]
    public var rooms: [Room]
    /// Fields this build doesn't know, kept and written back, here and on each wall, opening and room.
    public var extra: [String: JSONValue] = [:]

    public init(paper: CGSize = DrawnPlan.usualPaper, measured: Bool = false, walls: [Wall] = [], openings: [Opening] = [],
                rooms: [Room] = []) {
        self.paper = paper
        self.measured = measured
        self.walls = walls
        self.openings = openings
        self.rooms = rooms
    }

    // MARK: Limits

    /// 60 by 45 feet: the shape of the grid a plan without a drawing shows.
    public static let usualPaper = CGSize(width: 18.288, height: 13.716)
    /// An inside wall of two-by-fours with its plaster, 4½ inches.
    public static let usualThickness = 0.1143
    public static let paperSides = 1.0...300.0
    public static let leastWall = 0.05
    public static let thicknesses = 0.02...1.0
    public static let leastOpening = 0.2
    public static let mostWalls = 300
    public static let mostOpenings = 200
    public static let mostRooms = 60
    public static let mostName = 40
    /// Two points this close are the same one, and a point this close to a wall is on it. More than the rounding can
    /// move either.
    static let touching = 0.001

    public func wall(_ id: Int) -> Wall? { walls.first { $0.id == id } }
    public func opening(_ id: Int) -> Opening? { openings.first { $0.id == id } }
    public func room(_ id: Int) -> Room? { rooms.first { $0.id == id } }
    public func openings(on wall: Int) -> [Opening] { openings.filter { $0.wall == wall }.sorted { $0.at < $1.at } }

    public var isEmpty: Bool { walls.isEmpty && rooms.isEmpty }

    /// The number the next thing added gets: never one used in this copy.
    var nextID: Int { (walls.map(\.id) + openings.map(\.id) + rooms.map(\.id)).reduce(0, max) + 1 }

    /// Why this isn't a plan the app can draw and edit, or nothing. Run after every change and every read.
    public func check() throws {
        func real(_ value: Double, _ range: ClosedRange<Double>) -> Bool { value.isFinite && range.contains(value) }
        guard real(paper.width, Self.paperSides), real(paper.height, Self.paperSides) else { throw PlanProblem.paperSize }
        guard frame.isUsable else { throw PlanProblem.scale }
        func onPaper(_ point: CGPoint) -> Bool {
            real(point.x, -Self.touching...paper.width + Self.touching) && real(point.y, -Self.touching...paper.height + Self.touching)
        }
        guard walls.count <= Self.mostWalls else { throw PlanProblem.tooMany("walls", Self.mostWalls) }
        guard openings.count <= Self.mostOpenings else { throw PlanProblem.tooMany("doors, windows and openings", Self.mostOpenings) }
        guard rooms.count <= Self.mostRooms else { throw PlanProblem.tooMany("rooms", Self.mostRooms) }
        var ids = Set<Int>()
        for id in walls.map(\.id) + openings.map(\.id) + rooms.map(\.id) {
            guard id > 0, id < 1_000_000_000, ids.insert(id).inserted else { throw PlanProblem.damaged }
        }
        var lengths: [Int: Double] = [:]
        for wall in walls {
            guard onPaper(wall.a), onPaper(wall.b) else { throw PlanProblem.offPaper }
            guard wall.length >= Self.leastWall - Self.touching else { throw PlanProblem.wallTooShort }
            guard real(wall.thickness, Self.thicknesses) else { throw PlanProblem.thickness }
            lengths[wall.id] = wall.length
        }
        for (index, wall) in walls.enumerated() where walls[..<index].contains(where: {
            Self.same($0.a, wall.a) && Self.same($0.b, wall.b) || Self.same($0.a, wall.b) && Self.same($0.b, wall.a)
        }) { throw PlanProblem.wallThere }
        for opening in openings {
            guard let length = lengths[opening.wall] else { throw PlanProblem.damaged }
            guard opening.at.isFinite, opening.width.isFinite, opening.width >= Self.leastOpening - Self.touching else {
                throw PlanProblem.openingWidth
            }
            guard opening.from >= -Self.touching, opening.to <= length + Self.touching else { throw PlanProblem.noRoomOnWall }
        }
        for (_, group) in Dictionary(grouping: openings, by: \.wall) {
            let sorted = group.sorted { $0.at < $1.at }
            for (one, next) in zip(sorted, sorted.dropFirst()) where one.to > next.from + Self.touching {
                throw PlanProblem.noRoomOnWall
            }
        }
        for room in rooms {
            guard onPaper(room.at) else { throw PlanProblem.offPaper }
            guard room.name == Self.cleanName(room.name), !room.name.isEmpty else { throw PlanProblem.name }
        }
    }

    /// A room's name on one line, without control characters or marks that turn writing round, at most `mostName` long.
    public static func cleanName(_ name: String) -> String {
        let kept = name.unicodeScalars.map { scalar -> String in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse: 
                // The joiner inside an emoji stays.
                return scalar == "\u{200D}" ? String(scalar) : " "
            default: return String(scalar)
            }
        }.joined()
        let words = kept.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // One letter can carry any number of accents: held by scalars too.
        let short = String(words.prefix(mostName)).trimmingCharacters(in: .whitespaces)
        return short.unicodeScalars.count <= mostName * 8 ? short : String(short.prefix(while: { $0.unicodeScalars.count <= 8 }))
    }
}

/// Why a change to a drawn plan wasn't made, in words for the person.
public enum PlanProblem: Error, Equatable, LocalizedError {
    case paperSize, offPaper, wallTooShort, wallThere, thickness, openingWidth, noRoomOnWall, name, scale, damaged
    case openingInTheWay
    case itemsOffPaper
    case tooMany(String, Int)

    public var errorDescription: String? {
        switch self {
        case .paperSize: return "The paper would be too small or too large: each side can be 4 to 980 feet."
        case .offPaper: return "That would go off the paper. Make the paper larger first."
        case .wallTooShort: return "The wall would be too short."
        case .wallThere: return "There is a wall there already."
        case .thickness: return "A wall can be 1 to 39 inches thick."
        case .openingWidth: return "It must be at least 8 inches wide."
        case .noRoomOnWall: return "There is no room for that on this wall, with its doors, windows and openings."
        case .name: return "Give the room a name."
        case .scale: return "That length doesn\u{2019}t work for this plan."
        case .damaged: return "That isn\u{2019}t on the plan any more."
        case .openingInTheWay: return "There is a door, window or opening there."
        case .itemsOffPaper: return "Items placed on the plan would be off the paper."
        case .tooMany(let what, let most): return "A plan can have up to \(most) \(what)."
        }
    }
}
