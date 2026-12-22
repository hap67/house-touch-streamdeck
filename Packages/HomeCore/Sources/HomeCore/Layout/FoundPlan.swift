import Foundation
import CoreGraphics

/// What the Indigo Mac found in a picture of a floorplan ("Find Walls"; the plugin's `plan_finder/find_plan.py`). Only
/// ever suggestions, which a person checks (`PlanCheck`): nothing of it is on a plan before that.
///
/// The plan in it is read like any stored one (`DrawnPlanFile`), so an answer the drawing screen couldn't work with is
/// refused as a whole.
public struct FoundPlan: Sendable {
    /// How sure the finder is of a wall, door, window or opening, from 0 to 1, and what speaks for and against it.
    struct Note: Equatable, Sendable {
        var sure: Double
        var why: [String]
        /// Which drawing it belongs to, where the picture shows several that don't touch.
        var part: Int
    }

    /// The picture as it was read, in pixels.
    var size: CGSize
    /// How far the picture has to be turned about its middle to be straight, in degrees, clockwise. The plan lies on the
    /// picture turned so.
    var turned: Double
    /// Its paper is the picture. The scale is a guess.
    var plan: DrawnPlan
    var notes: [Int: Note]
    var parts: Int
    var warnings: [String]

    public enum Problem: Error, Equatable, LocalizedError {
        /// The finder looked and could make nothing of it. The code says why.
        case nothing(String)
        case unreadable

        public var errorDescription: String? {
            switch self {
            case .nothing("tooSmall"): return "The picture is too small to find walls in. Use a larger one."
            case .nothing("tooLarge"), .nothing("damaged"), .unreadable: return "The Indigo Mac couldn\u{2019}t read that picture."
            case .nothing:
                return "No walls were found. It works best with one plan that fills the picture, taken straight on: crop away "
                    + "photos, text and other drawings, and try again. Or draw over the picture by hand."
            }
        }
    }

    static func read(_ json: JSONValue) throws -> FoundPlan {
        // A later finder that answers in another way would need a later plugin to be asked differently.
        guard let file = json.object, DrawnPlanFile.number(file["format"]) == 1 else { throw Problem.unreadable }
        if let nothing = file["nothing"]?.string { throw Problem.nothing(nothing) }
        guard let picture = file["picture"]?.object, let width = DrawnPlanFile.number(picture["width"]),
              let height = DrawnPlanFile.number(picture["height"]), width >= 1, height >= 1, width <= 100_000, height <= 100_000,
              let turned = DrawnPlanFile.number(picture["turned"]), abs(turned) <= 45,
              let drawing = file["plan"], let plan = try? DrawnPlanFile.read(drawing) else { throw Problem.unreadable }
        guard !plan.walls.isEmpty else { throw Problem.nothing("noWalls") }
        var notes: [Int: Note] = [:]
        for (id, note) in file["found"]?.object ?? [:] {
            guard let id = Int(id), let note = note.object else { continue }
            notes[id] = Note(sure: min(max(DrawnPlanFile.number(note["sure"]) ?? 0, 0), 1),
                             why: (note["why"]?.array ?? []).prefix(10).compactMap(\.string),
                             part: Int(min(max(DrawnPlanFile.number(note["part"]) ?? 1, 1), 1000)))
        }
        return FoundPlan(size: CGSize(width: width, height: height), turned: turned, plan: plan, notes: notes,
                         parts: Set(notes.values.map(\.part)).count,
                         warnings: (file["warnings"]?.array ?? []).prefix(20).compactMap(\.string))
    }

    // MARK: How sure is sure

    /// Where to draw the line between "found" and "unsure", from the pictures in `Docs/Drawn Plans Test Pictures.md`. On
    /// the 11 held back from tuning, of what is at or above it 174 of 184 walls were right (95%), 77 of 84 windows (92%)
    /// but only 26 of 37 doors (70%); of what is below, 92 of 156 (59%). For doors no higher line did better there (21 of
    /// 28 at 0.84, 11 of 16 at 0.9), so it was left. A thing the finder says nothing about is unsure.
    static func isUnsure(_ note: Note?, _ kind: DrawnPlan.Opening.Kind?) -> Bool {
        (note?.sure ?? 0) < (kind == .door ? 0.8 : 0.7)
    }

    /// Why something is unsure, in words. Codes this build doesn't know are left out.
    static func doubts(_ why: [String]) -> [String] {
        why.compactMap { code in
            switch code {
            case "loose": return "it doesn\u{2019}t meet another wall"
            case "joinedOne": return "only one end meets another wall"
            case "oddThickness": return "it isn\u{2019}t as thick as the others"
            case "short": return "it is short"
            case "slanted": return "it runs at a slant"
            case "leaf": return "a door\u{2019}s edge is drawn, but no swing"
            case "arc": return "its swing is hard to make out"
            case "lines", "line": return "only one line runs through the gap"
            case "filled": return "it is only a darker stretch of the wall"
            case "weakReading": return "the picture as a whole was hard to read"
            case "secondDrawing": return "it belongs to another drawing in the picture"
            case "gap": return "nothing is drawn in the gap"
            default: return nil
            }
        }
    }

    static let tooMany = "There was more than a plan can hold; the rest was left out."

    /// What a person should know about the whole, in sentences.
    var remarks: [String] {
        var said: [String] = []
        if warnings.contains("unsure") { said.append("Not much here fits together like a floorplan: look closely, or crop the picture to just the plan and try again.") }
        if warnings.contains("lowResolution") { said.append("The picture is small, so more of this may be wrong.") }
        if parts > 1 { said.append("The picture shows \(parts) drawings.") }
        if warnings.contains("tooMany") { said.append(Self.tooMany) }
        return said
    }
}
