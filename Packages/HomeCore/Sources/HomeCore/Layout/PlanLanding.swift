import Foundation
import CoreGraphics

/// What of the plan is on screen: its pane, the plan's drawn size, and how it is zoomed, moved and tilted.
public struct PlanView: Equatable {
    public var pane: CGSize
    public var plan: CGSize
    public var zoom: CGFloat
    public var pan: CGSize
    public var tilt: TiltTransform?

    public init(pane: CGSize, plan: CGSize, zoom: CGFloat = 1, pan: CGSize = .zero, tilt: TiltTransform? = nil) {
        self.pane = pane
        self.plan = plan
        self.zoom = zoom
        self.pan = pan
        self.tilt = tilt
    }

    /// The part of the drawn plan that shows, in plan points. With the plan moved right out of the pane, the
    /// edge or corner nearest to it (no width, no height or neither).
    var visible: CGRect {
        let a = PlanGeometry.planPoint(.zero, pane: pane, plan: plan, zoom: zoom, pan: pan)
        let b = PlanGeometry.planPoint(CGPoint(x: pane.width, y: pane.height), pane: pane, plan: plan, zoom: zoom, pan: pan)
        let low = PlanGeometry.clamp(a, to: plan), high = PlanGeometry.clamp(b, to: plan)
        return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }
}

/// Where a new item lands on a plan: in the middle of the part on screen, or where the plan was right-clicked,
/// and beside anything already there. Always inside the plan.
public struct PlanLanding: Equatable {
    /// Nil: the whole plan shows, flat.
    public var view: PlanView?
    /// Where the plan was clicked, in plan points.
    public var click: CGPoint?

    public init(view: PlanView? = nil, click: CGPoint? = nil) {
        self.view = view
        self.click = click
    }

    /// Nearly an icon's width on screen (a marker is 44 points): items this far apart can each be seen and taken.
    static let gap: CGFloat = 40

    private var shown: PlanView {
        // With no view to go by, the gap is 3% of the plan, as new items were spread before.
        guard let view, view.plan.width > 0, view.plan.height > 0 else {
            let side = Self.gap / 0.03
            return PlanView(pane: CGSize(width: side, height: side), plan: CGSize(width: side, height: side))
        }
        return view
    }

    /// The position to store for a new item, given where the others are (stored positions too).
    public func spot(avoiding taken: [CGPoint]) -> CGPoint {
        let view = shown
        return PlanGeometry.unit(place(avoiding: taken, in: view), in: view.plan, tilt: view.tilt)
    }

    /// The two ends to store for a new line (a shade group, string lights) lying across the spot. `length` is
    /// in widths of the plan; where less of the plan shows, the line is shorter, so both ends can be taken.
    public func line(length: Double, avoiding taken: [CGPoint]) -> (a: CGPoint, b: CGPoint) {
        let view = shown
        let middle = place(avoiding: taken, in: view)
        let visible = view.visible
        var width = length * view.plan.width
        if visible.width > 0 { width = min(width, visible.width * 0.6) }
        let ends = [CGPoint(x: middle.x - width / 2, y: middle.y), CGPoint(x: middle.x + width / 2, y: middle.y)]
        // Held to the plan as one, so it isn't squashed at an edge.
        let held = PlanGeometry.shift(ends, by: CGSize(width: max(-ends[0].x, 0) + min(view.plan.width - ends[1].x, 0), height: 0),
                                      within: view.plan)
            .map { PlanGeometry.unit($0, in: view.plan, tilt: view.tilt) }
        return (held[0], held[1])
    }

    /// The spot in plan points: the middle (or the click), or else the nearest free one round it, in rings.
    private func place(avoiding taken: [CGPoint], in view: PlanView) -> CGPoint {
        let visible = view.visible
        /// On the plan itself, which tilted fills only part of its drawing.
        func held(_ point: CGPoint) -> CGPoint {
            PlanGeometry.shown(PlanGeometry.unit(point, in: view.plan, tilt: view.tilt), in: view.plan, tilt: view.tilt)
        }
        let middle = held(PlanGeometry.clamp(click ?? CGPoint(x: visible.midX, y: visible.midY), to: view.plan))
        let gap = Self.gap / max(view.zoom, 0.01)
        let others = taken.map { PlanGeometry.shown($0, in: view.plan, tilt: view.tilt) }
        func free(_ spot: CGPoint, _ room: CGFloat) -> Bool {
            others.allSatisfy { hypot($0.x - spot.x, $0.y - spot.y) >= room }
        }
        /// Round the middle, starting to the right; on the plan, and where it can be seen.
        func around(_ rings: ClosedRange<Int>, within area: CGRect) -> [CGPoint] {
            rings.flatMap { ring in
                (0..<ring * 8).map { step in
                    let angle = Double(step) / Double(ring * 8) * 2 * .pi
                    return CGPoint(x: middle.x + cos(angle) * gap * CGFloat(ring), y: middle.y + sin(angle) * gap * CGFloat(ring))
                }
            }.filter { $0.x >= area.minX && $0.x <= area.maxX && $0.y >= area.minY && $0.y <= area.maxY }
                .filter { let on = held($0); return hypot(on.x - $0.x, on.y - $0.y) < 0.5 }
        }
        let room = gap * 0.75
        if free(middle, room) { return middle }
        if let spot = around(1...8, within: visible).first(where: { free($0, room) }) { return spot }
        // Crowded, or hardly any of the plan showing: wherever it is furthest from the others.
        let whole = CGRect(origin: .zero, size: view.plan)
        func nearest(_ spot: CGPoint) -> CGFloat { others.map { hypot($0.x - spot.x, $0.y - spot.y) }.min() ?? .infinity }
        let choices = around(1...8, within: visible) + around(1...8, within: whole)
        return choices.max { nearest($0) < nearest($1) } ?? middle
    }
}
