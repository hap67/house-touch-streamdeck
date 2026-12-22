import Foundation
import CoreGraphics
import CoreText
import Observation

/// Draws a drawn plan as the app's plain plans look: dark blue lines on clear paper, walls solid, windows as a gap with
/// panes, doors as a leaf and its swing. The one drawing for the plan's page, the picture other apps show and the
/// drawing screen, so they can't differ. Dark mode is the page's, as for any plain plan (`Area.darkMode`).
public enum DrawnPlanPicture {
    public struct Look: Sendable {
        public let ink: CGColor
        public let fine: CGColor
        public let words: CGColor
        /// What it is drawn on, for the inside of hollow walls.
        public let paper: CGColor

        public init(ink: UInt32, fine: UInt32, words: UInt32, paper: UInt32) {
            self.ink = PlatformColor.hex(ink).cgColor
            self.fine = PlatformColor.hex(fine).cgColor
            self.words = PlatformColor.hex(words).cgColor
            self.paper = PlatformColor.hex(paper).cgColor
        }

        /// On white paper.
        public static let light = Look(ink: 0x24335F, fine: 0x24335F, words: 0x4A5577, paper: 0xFFFFFF)
        /// On the dark paper of the drawing screen.
        public static let dark = Look(ink: 0xA9BBEE, fine: 0xA9BBEE, words: 0xC3CCE6, paper: 0x212121)
    }

    /// The picture's longer side, in pixels.
    public static let longest = 2400

    /// The plan's picture on clear paper, the paper's shape.
    public static func image(_ plan: DrawnPlan, look: Look = .light, longest: Int = longest) -> CGImage? {
        guard (try? plan.check()) != nil, longest > 0, longest <= 8000 else { return nil }
        let scale = Double(longest) / max(plan.paper.width, plan.paper.height)
        let width = max(Int((plan.paper.width * scale).rounded()), 1), height = max(Int((plan.paper.height * scale).rounded()), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(plan, in: context, scale: scale, look: look)
        return context.makeImage()
    }

    public static func png(_ plan: DrawnPlan) -> Data? {
        image(plan).flatMap { FloorplanImageLoader.encode($0, type: "public.png") }
    }

    /// Draws into a context that runs down from the top left, `scale` points to a meter. What `isOld` says yes to is drawn
    /// under the rest: its walls hollow, and all of it faint.
    public static func draw(_ plan: DrawnPlan, in context: CGContext, scale: Double, look: Look, isOld: (PlanPart) -> Bool = { _ in false }) {
        guard scale.isFinite, scale > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        func place(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * scale, y: point.y * scale) }
        // Never thinner than this, on a plan of a very large building.
        let hair = max(plan.paper.width, plan.paper.height) * scale * 0.0011

        /// `rim`: so much narrower and shorter on every side.
        func draw(_ walls: [DrawnPlan.Wall], color: CGColor, rim: Double = 0) {
            context.setStrokeColor(color)
            context.setFillColor(color)
            context.setLineCap(.butt)
            for wall in walls {
                let full = max(wall.thickness * scale, hair * 2.5), rim = min(rim, full * 0.3), thick = full - rim * 2
                context.setLineWidth(thick)
                for piece in plan.solid(wall) {
                    let from = piece.lowerBound - corner(plan, wall, .a, piece.lowerBound <= DrawnPlan.touching) + rim / scale,
                        to = piece.upperBound + corner(plan, wall, .b, piece.upperBound >= wall.length - DrawnPlan.touching) - rim / scale
                    guard to > from else { continue }
                    context.move(to: place(wall.point(at: from)))
                    context.addLine(to: place(wall.point(at: to)))
                    context.strokePath()
                }
                // Where walls meet at a slant, a round corner fills the notch.
                for end in DrawnPlan.End.allCases where plan.meetsAtASlant(wall, end) {
                    let at = place(wall.end(end))
                    context.fillEllipse(in: CGRect(x: at.x - thick / 2, y: at.y - thick / 2, width: thick, height: thick))
                }
            }
        }
        func drawRest(old: Bool) {
            context.setStrokeColor(look.fine)
            for opening in plan.openings where isOld(.opening(opening.id)) == old {
                guard let wall = plan.wall(opening.wall) else { continue }
                Self.draw(opening, on: wall, in: context, scale: scale, hair: hair, place: place)
            }
            for room in plan.rooms where isOld(.room(room.id)) == old {
                Self.draw(room, size: plan.nameSize * scale, color: look.words, in: context, place: place)
            }
        }
        if plan.parts.contains(where: isOld) {
            let old = plan.walls.filter { isOld(.wall($0.id)) }
            context.saveGState()
            context.setAlpha(0.75)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(old, color: look.ink)
            context.saveGState()
            // The inside takes the place of the solid wall, so where walls meet no line is left across. It is the paper's,
            // or the walls in the picture to trace would fill it.
            context.setBlendMode(.copy)
            draw(old, color: look.paper, rim: max(hair, 1.5))
            context.restoreGState()
            drawRest(old: true)
            context.endTransparencyLayer()
            context.restoreGState()
        }
        draw(plan.walls.filter { !isOld(.wall($0.id)) }, color: look.ink)
        drawRest(old: false)
    }

    /// How far a wall runs on past its end to fill a square corner: half the other wall's thickness.
    private static func corner(_ plan: DrawnPlan, _ wall: DrawnPlan.Wall, _ end: DrawnPlan.End, _ reachesEnd: Bool) -> Double {
        guard reachesEnd else { return 0 }
        return plan.walls.filter { other in
            other.id != wall.id && (DrawnPlan.same(other.a, wall.end(end)) || DrawnPlan.same(other.b, wall.end(end)))
                && abs(DrawnPlan.cosine(wall, other)) < 0.02
        }.map { $0.thickness / 2 }.max() ?? 0
    }

    private static func draw(_ opening: DrawnPlan.Opening, on wall: DrawnPlan.Wall, in context: CGContext, scale: Double,
                             hair: Double, place: (CGPoint) -> CGPoint) {
        let along = CGVector(dx: (wall.b.x - wall.a.x) / wall.length, dy: (wall.b.y - wall.a.y) / wall.length)
        // To the right of the wall, seen from its first end.
        let right = CGVector(dx: -along.dy, dy: along.dx)
        let half = wall.thickness / 2
        func spot(_ at: Double, _ aside: Double) -> CGPoint {
            let on = wall.point(at: at)
            return place(CGPoint(x: on.x + right.dx * aside, y: on.y + right.dy * aside))
        }
        func line(_ points: CGPoint...) {
            context.addLines(between: points)
            context.strokePath()
        }
        context.setLineWidth(max(hair, 0.012 * scale))
        context.setLineDash(phase: 0, lengths: [])
        switch opening.kind {
        case .window:
            for aside in [-half, 0, half] { line(spot(opening.from, aside), spot(opening.to, aside)) }
            for at in [opening.from, opening.to] { line(spot(at, -half), spot(at, half)) }
        case .door:
            let swing = swing(of: opening, on: wall).map(place)
            context.addLines(between: swing)
            context.strokePath()
            context.setLineWidth(max(hair * 2, 0.03 * scale))
            line(spot(opening.hinge == .a ? opening.from : opening.to, (opening.opensRight ? 1 : -1) * half), swing[swing.count - 1])
        case .opening:
            context.setLineDash(phase: 0, lengths: [max(hair * 4, 0.08 * scale), max(hair * 4, 0.08 * scale)])
            for aside in [-half, half] { line(spot(opening.from, aside), spot(opening.to, aside)) }
            context.setLineDash(phase: 0, lengths: [])
        }
    }

    /// The path of a door's edge as it opens, in meters: a quarter of a circle in short lines, so it comes out the same
    /// whichever way the wall runs. Ends at the open door's edge.
    static func swing(of door: DrawnPlan.Opening, on wall: DrawnPlan.Wall) -> [CGPoint] {
        let side = door.opensRight ? 1.0 : -1.0
        let hinge = door.hinge == .a ? door.from : door.to, latch = door.hinge == .a ? door.to : door.from
        let right = CGVector(dx: -(wall.b.y - wall.a.y) / wall.length, dy: (wall.b.x - wall.a.x) / wall.length)
        return (0...16).map { step in
            let angle = Double(step) / 16 * .pi / 2
            let on = wall.point(at: hinge + (latch - hinge) * cos(angle)), aside = side * (wall.thickness / 2 + door.width * sin(angle))
            return CGPoint(x: on.x + right.dx * aside, y: on.y + right.dy * aside)
        }
    }

    private static func line(_ name: String, _ size: Double, _ color: CGColor?) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var look: [CFString: Any] = [kCTFontAttributeName: font]
        look[kCTForegroundColorAttributeName] = color
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, name as CFString, look as CFDictionary)!)
    }

    /// How large a room's name is drawn, in the unit of `size`. Measured at a size fonts are made for, not in meters.
    static func size(of name: String, _ size: Double) -> CGSize {
        let bounds = CTLineGetBoundsWithOptions(line(name, 100, nil), .useOpticalBounds)
        return CGSize(width: bounds.width * size / 100 * 1.05, height: bounds.height * size / 100)
    }

    private static func draw(_ room: DrawnPlan.Room, size: Double, color: CGColor, in context: CGContext, place: (CGPoint) -> CGPoint) {
        let line = line(room.name, size, color)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let middle = place(room.at)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: middle.x - bounds.midX, y: middle.y + bounds.midY)
        CTLineDraw(line, context)
    }
}

extension DrawnPlan {
    /// The stretches of a wall between its doors, windows and openings.
    func solid(_ wall: Wall) -> [ClosedRange<Double>] {
        var pieces: [ClosedRange<Double>] = [], from = 0.0
        for opening in openings(on: wall.id) {
            if opening.from > from + Self.touching { pieces.append(from...opening.from) }
            from = max(from, opening.to)
        }
        if wall.length > from + Self.touching { pieces.append(from...wall.length) }
        return pieces
    }

    /// Between the directions of two walls: 1 or -1 when they run the same way, 0 when they are square.
    static func cosine(_ one: Wall, _ other: Wall) -> Double {
        ((one.b.x - one.a.x) * (other.b.x - other.a.x) + (one.b.y - one.a.y) * (other.b.y - other.a.y)) / (one.length * other.length)
    }

    func meetsAtASlant(_ wall: Wall, _ end: End) -> Bool {
        walls.contains { other in
            guard other.id != wall.id, Self.same(other.a, wall.end(end)) || Self.same(other.b, wall.end(end)) else { return false }
            return (0.02...0.9998).contains(abs(Self.cosine(wall, other)))
        }
    }

    /// The plan in a sentence, for VoiceOver where only its picture shows.
    public var summary: String {
        let names = rooms.map(\.name)
        guard !names.isEmpty else { return "Floorplan" }
        return "Floorplan with " + names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
}

// MARK: - The plans on this device

/// Reads and draws the drawn plans for the plan's page, while the feature in testing is on. Off, or where a drawing
/// can't be read, the plan shows its picture from the Indigo Mac like any other image, as older apps do.
@MainActor
@Observable
public final class DrawnPlans {
    public static let shared = DrawnPlans()

    private struct Read {
        let json: JSONValue
        let plan: Result<DrawnPlan, DrawnPlanFile.Unreadable>
        /// Names its picture.
        let mark: String
    }
    @ObservationIgnored private var read: [UUID: Read] = [:]
    @ObservationIgnored private var pictures: [(mark: String, image: PlatformImage)] = []
    private var generation = 0

    public init() {}

    public static var isOn: Bool { TestingFeatures.shared.isOn(.drawnPlans) }

    private func reading(_ area: Area) -> Read? {
        guard let json = area.drawing else { return nil }
        if let known = read[area.id], known.json == json { return known }
        let plan = Result { try DrawnPlanFile.read(json) }.mapError { $0 as? DrawnPlanFile.Unreadable ?? .damaged }
        let new = Read(json: json, plan: plan, mark: (try? plan.get().pictureMark) ?? "")
        read[area.id] = new
        return new
    }

    /// The area's drawing, or nil: not a drawn plan, not one this build can read, or the feature is off.
    public func plan(of area: Area) -> DrawnPlan? {
        guard Self.isOn else { return nil }
        return try? reading(area)?.plan.get()
    }

    /// Why a drawn plan can't be drawn or changed here.
    public func problem(of area: Area) -> DrawnPlanFile.Unreadable? {
        guard Self.isOn, case .failure(let problem)? = reading(area)?.plan else { return nil }
        return problem
    }

    /// Changes with the drawing, for what is remembered about its picture. Empty where there is none to show.
    public func mark(of area: Area) -> String {
        guard Self.isOn else { return "" }
        return reading(area)?.mark ?? ""
    }

    /// The drawing's picture, once `load` has drawn it.
    public func image(of area: Area) -> PlatformImage? {
        _ = generation
        let mark = mark(of: area)
        guard !mark.isEmpty else { return nil }
        return pictures.first { $0.mark == mark }?.image
    }

    public func load(_ area: Area) async {
        let mark = mark(of: area)
        guard let plan = plan(of: area), image(of: area) == nil else { return }
        guard let drawn = await Task.detached(priority: .userInitiated, operation: { DrawnPlanPicture.image(plan) }).value else { return }
        pictures.removeAll { $0.mark == mark }
        pictures = pictures.suffix(3) + [(mark, FloorplanImageLoader.platformImage(drawn))]
        generation &+= 1
    }

    /// Reset This Device's Connection.
    func forgetHouse() {
        read = [:]
        pictures = []
        generation &+= 1
    }
}
