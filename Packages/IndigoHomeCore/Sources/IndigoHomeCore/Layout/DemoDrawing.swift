import Foundation
import CoreGraphics

extension DrawnPlan {
    /// A made-up cottage, 34 by 26 feet, for the demo house and the tests.
    public static let sample: DrawnPlan = {
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: (x + 2) * PlanLength.foot, y: (y + 2) * PlanLength.foot) }
        func ft(_ feet: Double) -> Double { feet * PlanLength.foot }
        let outside = 6.5 * PlanLength.inch
        var plan = DrawnPlan(paper: CGSize(width: ft(38), height: ft(34)), measured: true)
        do {
            let north = try plan.addWall(from: at(0, 0), to: at(34, 0), thickness: outside)
            let east = try plan.addWall(from: at(34, 0), to: at(34, 26), thickness: outside)
            // The south side has a bay.
            let southEast = try plan.addWall(from: at(34, 26), to: at(14, 26), thickness: outside)
            try plan.addWall(from: at(14, 26), to: at(11, 29), thickness: outside)
            let bay = try plan.addWall(from: at(11, 29), to: at(5, 29), thickness: outside)
            try plan.addWall(from: at(5, 29), to: at(2, 26), thickness: outside)
            try plan.addWall(from: at(2, 26), to: at(0, 26), thickness: outside)
            let west = try plan.addWall(from: at(0, 26), to: at(0, 0), thickness: outside)
            let middle = try plan.addWall(from: at(18, 0), to: at(18, 26))
            let across = try plan.addWall(from: at(18, 14), to: at(34, 14))
            let bath = try plan.addWall(from: at(26, 14), to: at(26, 26))
            let kitchen = try plan.addWall(from: at(0, 11), to: at(18, 11))

            try plan.addOpening(.window, on: north, at: ft(6))
            try plan.addOpening(.window, on: north, at: ft(12))
            try plan.addOpening(.window, on: north, at: ft(26))
            try plan.addOpening(.window, on: east, at: ft(7))
            try plan.addOpening(.window, on: east, at: ft(20))
            try plan.addOpening(.window, on: southEast, at: ft(12))
            let wide = try plan.addOpening(.window, on: bay, at: ft(3))
            try plan.changeOpening(wide) { $0.width = ft(5) }
            let front = try plan.addOpening(.door, on: west, at: ft(5))
            try plan.changeOpening(front) { $0.width = ft(3) }
            let bedroom = try plan.addOpening(.door, on: middle, at: ft(9))
            try plan.changeOpening(bedroom) { $0.opensRight = false }
            try plan.addOpening(.door, on: middle, at: ft(17))
            try plan.addOpening(.door, on: bath, at: ft(3))
            _ = across
            let arch = try plan.addOpening(.opening, on: kitchen, at: ft(9))
            try plan.changeOpening(arch) { $0.width = ft(6) }

            try plan.addRoom("Kitchen", at: at(9, 5.5))
            try plan.addRoom("Sitting Room", at: at(9, 19))
            try plan.addRoom("Bedroom", at: at(26, 7))
            try plan.addRoom("Laundry", at: at(22, 20))
            try plan.addRoom("Bath", at: at(30, 20))
        } catch {
            assertionFailure("\(error)")
        }
        return plan
    }()
}

/// The demo house's drawn plan, only while the feature in testing is on: something to look at and change.
@MainActor
enum DemoDrawing {
    static let area = UUID(uuidString: "5A3D1E00-0000-4000-8000-00000000D4A1")!

    static func install(_ layout: LayoutStore, on: Bool) {
        guard layout.isDemo else { return }
        let there = layout.area(area) != nil
        if on, !there {
            var cottage = Area(id: area, name: "Sample Cottage", darkMode: .invert)
            cottage.storedDrawing = DrawnPlanFile.write(.sample, picture: nil)
            layout.layout.areas.append(cottage)
        } else if !on, there {
            layout.deleteArea(area)
        }
    }
}
