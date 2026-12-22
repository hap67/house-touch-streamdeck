import Foundation
import CoreGraphics
import CryptoKit

/// A drawn plan as it is stored, inside its area of the shared layout (`Area.storedDrawing`).
///
///     {"format": 1, "paper": [18.288, 13.716], "frame": [0, 0, 1], "measured": true,
///      "walls":    [{"id": 1, "a": [1.2, 1.2], "b": [7.3, 1.2], "thickness": 0.1143}],
///      "openings": [{"id": 2, "kind": "door", "wall": 1, "at": 3.05, "width": 0.8128, "hinge": "a", "opensRight": true}],
///      "rooms":    [{"id": 3, "name": "Den", "at": [4.2, 3.1]}],
///      "picture":  "Drawn plan 1A2B3C4D 0123456789ab.png"}
///
/// - **`format`** only moves for a change an older build would get wrong. A higher one, or a kind of opening this
///   build doesn't know, or anything outside the limits, is refused as a whole: the plan is then shown from its
///   picture and can't be changed here, so nothing of it is lost. New fields that can be ignored don't move it;
///   they are kept, on the plan and on each of its parts, and written back.
/// - **`picture`** is the drawing's picture on the Indigo Mac, for apps that can't draw it themselves. The area's own
///   `serverImage` names the same one; where it doesn't, someone has given the plan another image since, and the
///   drawing is out of use (`Area.drawing`).
public enum DrawnPlanFile {
    public static let format = 1

    public enum Unreadable: Error, Equatable {
        /// Made by a newer version of the app.
        case newer
        case damaged
    }

    public static func read(_ json: JSONValue) throws -> DrawnPlan {
        guard let file = json.object else { throw Unreadable.damaged }
        guard let format = number(file["format"]), format >= 1 else { throw Unreadable.damaged }
        guard format <= Double(Self.format) else { throw Unreadable.newer }
        // Counted before anything is read, so a hostile file costs nothing.
        let walls = try list(file["walls"], DrawnPlan.mostWalls), openings = try list(file["openings"], DrawnPlan.mostOpenings)
        let rooms = try list(file["rooms"], DrawnPlan.mostRooms)
        guard let paper = point(file["paper"]) else { throw Unreadable.damaged }
        var plan = DrawnPlan(paper: CGSize(width: paper.x, height: paper.y), measured: file["measured"]?.bool ?? false)
        if let frame = file["frame"] {
            guard let parts = frame.array?.map(number), parts.count == 3, let x = parts[0], let y = parts[1], let scale = parts[2] else {
                throw Unreadable.damaged
            }
            plan.frame.origin = CGPoint(x: x, y: y)
            plan.frame.scale = scale
        }
        plan.walls = try walls.map { item in
            guard let id = id(item["id"]), let a = point(item["a"]), let b = point(item["b"]),
                  let thickness = number(item["thickness"]) else { throw Unreadable.damaged }
            var wall = DrawnPlan.Wall(id: id, a: a, b: b, thickness: thickness)
            wall.extra = item.filter { !["id", "a", "b", "thickness"].contains($0.key) }
            return wall
        }
        plan.openings = try openings.map { item in
            guard let id = id(item["id"]), let name = item["kind"]?.string, let wall = self.id(item["wall"]),
                  let at = number(item["at"]), let width = number(item["width"]) else { throw Unreadable.damaged }
            guard let kind = DrawnPlan.Opening.Kind(rawValue: name) else { throw Unreadable.newer }
            var opening = DrawnPlan.Opening(id: id, kind: kind, wall: wall, at: at, width: width,
                                            hinge: item["hinge"]?.string.flatMap(DrawnPlan.End.init) ?? .a,
                                            opensRight: item["opensRight"]?.bool ?? true)
            opening.extra = item.filter { !["id", "kind", "wall", "at", "width", "hinge", "opensRight"].contains($0.key) }
            return opening
        }
        plan.rooms = try rooms.map { item in
            guard let id = id(item["id"]), let name = item["name"]?.string, let at = point(item["at"]) else { throw Unreadable.damaged }
            var room = DrawnPlan.Room(id: id, name: name, at: at)
            room.extra = item.filter { !["id", "name", "at"].contains($0.key) }
            return room
        }
        plan.extra = file.filter { !["format", "paper", "frame", "measured", "walls", "openings", "rooms", "picture"].contains($0.key) }
        do { try plan.check() } catch { throw Unreadable.damaged }
        return plan
    }

    public static func write(_ plan: DrawnPlan, picture: String?) -> JSONValue {
        func pair(_ x: Double, _ y: Double) -> JSONValue { .array([.number(PlanLength.rounded(x)), .number(PlanLength.rounded(y))]) }
        func meters(_ value: Double) -> JSONValue { .number(PlanLength.rounded(value)) }
        func whole(_ value: Int) -> JSONValue { .number(Double(value)) }
        var file = plan.extra
        file["format"] = whole(format)
        file["paper"] = pair(plan.paper.width, plan.paper.height)
        file["frame"] = .array([plan.frame.origin.x, plan.frame.origin.y, plan.frame.scale].map(JSONValue.number))
        file["measured"] = .bool(plan.measured)
        file["walls"] = .array(plan.walls.map { wall in
            var item = wall.extra
            item["id"] = whole(wall.id)
            item["a"] = pair(wall.a.x, wall.a.y)
            item["b"] = pair(wall.b.x, wall.b.y)
            item["thickness"] = meters(wall.thickness)
            return .object(item)
        })
        file["openings"] = .array(plan.openings.map { opening in
            var item = opening.extra
            item["id"] = whole(opening.id)
            item["kind"] = .string(opening.kind.rawValue)
            item["wall"] = whole(opening.wall)
            item["at"] = meters(opening.at)
            item["width"] = meters(opening.width)
            item["hinge"] = .string(opening.hinge.rawValue)
            item["opensRight"] = .bool(opening.opensRight)
            return .object(item)
        })
        file["rooms"] = .array(plan.rooms.map { room in
            var item = room.extra
            item["id"] = whole(room.id)
            item["name"] = .string(room.name)
            item["at"] = pair(room.at.x, room.at.y)
            return .object(item)
        })
        file["picture"] = picture.map(JSONValue.string)
        return .object(file)
    }

    /// The drawing's picture on the Indigo Mac, as the stored plan names it, also one this build can't read.
    public static func picture(_ json: JSONValue) -> String? {
        json["picture"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether two stored drawings are the same one, whatever picture of it each names: the picture of a drawing can come
    /// later (`DrawnPlanUpkeep`).
    static func same(_ one: JSONValue?, _ other: JSONValue?) -> Bool {
        func bare(_ json: JSONValue?) -> JSONValue? {
            guard var file = json?.object else { return json }
            file["picture"] = nil
            return .object(file)
        }
        return one == other || bare(one) == bare(other)
    }

    // MARK: Parts. Only real numbers count: `JSONValue.double` also takes one written as words.

    static func number(_ value: JSONValue?) -> Double? {
        if case .number(let number)? = value, number.isFinite { return number }
        return nil
    }

    private static func id(_ value: JSONValue?) -> Int? {
        guard let number = number(value), number == number.rounded(), abs(number) < 1e9 else { return nil }
        return Int(number)
    }

    private static func point(_ value: JSONValue?) -> CGPoint? {
        guard let pair = value?.array, pair.count == 2, let x = number(pair[0]), let y = number(pair[1]) else { return nil }
        return CGPoint(x: x, y: y)
    }

    private static func list(_ value: JSONValue?, _ most: Int) throws -> [[String: JSONValue]] {
        guard let items = value?.array, items.count <= most else { throw Unreadable.damaged }
        return try items.map {
            guard let item = $0.object else { throw Unreadable.damaged }
            return item
        }
    }
}

// MARK: - The name of a drawing's picture

extension DrawnPlan {
    /// Moves when the picture is drawn differently, so every drawing's picture is made again at its next Done.
    static let pictureRevision = 1

    /// Twelve letters that change with anything the picture shows, and with nothing else.
    public var pictureMark: String {
        var shown = DrawnPlan(paper: paper, measured: false)
        shown.walls = walls.map { Wall(id: $0.id, a: $0.a, b: $0.b, thickness: $0.thickness) }
        shown.openings = openings.map {
            Opening(id: $0.id, kind: $0.kind, wall: $0.wall, at: $0.at, width: $0.width, hinge: $0.hinge, opensRight: $0.opensRight)
        }
        shown.rooms = rooms.map { Room(id: $0.id, name: $0.name, at: $0.at) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(DrawnPlanFile.write(shown, picture: "\(Self.pictureRevision)"))) ?? Data()
        return SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// What every picture of an area's drawing is called before its mark.
    public static func picturePrefix(_ area: UUID) -> String { "Drawn plan \(area.uuidString.prefix(8)) " }

    /// Each drawing gets a picture of its own name, never written over: an app showing the plan as it was before,
    /// or a save that loses a clash, still finds the picture it names.
    public func pictureName(_ area: UUID) -> String { Self.picturePrefix(area) + pictureMark + ".png" }
}

// MARK: - A drawing in its area

extension Area {
    static let drawingKey = "drawn"

    /// The drawing as stored. Kept among the fields older builds don't know, which they write back untouched
    /// (`Area.extra`, every build since 73), so none of them can lose or damage it.
    public var storedDrawing: JSONValue? {
        get { extra[Self.drawingKey] }
        set { extra[Self.drawingKey] = newValue }
    }

    /// The drawing, where the plan is one: it has a stored drawing, and no other image has been chosen for the plan
    /// since, on a device that doesn't know about drawings.
    public var drawing: JSONValue? {
        guard let stored = storedDrawing, (imageName ?? "").isEmpty, (imageURL ?? "").isEmpty,
              (serverImage ?? "") == (DrawnPlanFile.picture(stored) ?? "") else { return nil }
        return stored
    }
}
