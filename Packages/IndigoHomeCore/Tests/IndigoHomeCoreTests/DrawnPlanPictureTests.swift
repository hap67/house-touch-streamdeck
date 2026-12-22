import XCTest
@testable import IndigoHomeCore

/// The picture of a drawn plan: where things are on it, how it looks, and when it is made again.
/// `DRAWN_PICTURES=<folder>` keeps pictures.
@MainActor
final class DrawnPlanPictureTests: XCTestCase {
    private let ft = PlanLength.foot

    /// What is drawn at a spot: its alpha, from 0 (clear paper) to 1.
    private func ink(_ image: CGImage, _ plan: DrawnPlan, _ spot: CGPoint) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let x = spot.x / plan.paper.width * Double(image.width), y = spot.y / plan.paper.height * Double(image.height)
        context.draw(image, in: CGRect(x: -x.rounded(.down), y: -(Double(image.height) - 1 - y.rounded(.down)),
                                       width: Double(image.width), height: Double(image.height)))
        return Double(pixel[3]) / 255
    }

    func testEverythingIsWhereItBelongs() throws {
        var plan = DrawnPlan()
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * ft, y: y * ft) }
        let top = try plan.addWall(from: at(10, 10), to: at(40, 10), thickness: 0.2)
        try plan.addWall(from: at(40, 10), to: at(40, 30), thickness: 0.2)
        try plan.addOpening(.opening, on: top, at: 10 * ft)
        let door = try plan.addOpening(.door, on: top, at: 20 * ft)
        let image = try XCTUnwrap(DrawnPlanPicture.image(plan))
        XCTAssertEqual(image.width, 2400)
        XCTAssertEqual(image.height, 1800)
        XCTAssertEqual(ink(image, plan, at(15, 10)), 1, accuracy: 0.01)             // the wall
        XCTAssertEqual(ink(image, plan, at(40, 10)), 1, accuracy: 0.01)             // the corner, filled to its point
        XCTAssertEqual(ink(image, plan, CGPoint(x: 40 * ft + 0.09, y: 10 * ft - 0.09)), 1, accuracy: 0.01)
        XCTAssertEqual(ink(image, plan, at(20, 10)), 0, accuracy: 0.01)             // the gap
        XCTAssertEqual(ink(image, plan, at(25, 20)), 0, accuracy: 0.01)             // clear paper
        // The door opens to the right of its wall (down, here), from the hinge at its left.
        let leaf = CGPoint(x: 10 * ft + plan.opening(door)!.from, y: 10 * ft + 0.5)
        XCTAssertEqual(ink(image, plan, leaf), 1, accuracy: 0.01)
        try plan.changeOpening(door) { $0.opensRight = false }
        let other = try XCTUnwrap(DrawnPlanPicture.image(plan))
        XCTAssertEqual(ink(other, plan, leaf), 0, accuracy: 0.01)
        XCTAssertEqual(ink(other, plan, CGPoint(x: leaf.x, y: 10 * ft - 0.5)), 1, accuracy: 0.01)
    }

    func testAPictureForAnyPlanThatCanBeStored() throws {
        XCTAssertNotNil(DrawnPlanPicture.image(DrawnPlan()))
        let narrow = try XCTUnwrap(DrawnPlanPicture.image(DrawnPlan(paper: CGSize(width: 300, height: 1))))
        XCTAssertEqual(narrow.width, 2400)
        XCTAssertEqual(narrow.height, 8)
        XCTAssertNil(DrawnPlanPicture.image(DrawnPlan(paper: CGSize(width: 1e9, height: 1))))
        XCTAssertNil(DrawnPlanPicture.image(DrawnPlan(paper: CGSize(width: Double.nan, height: 1))))
    }

    /// The name moves with what the picture shows, and only with that.
    func testThePicturesName() throws {
        let area = UUID()
        var plan = DrawnPlan()
        let wall = try plan.addWall(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 5, y: 1))
        let name = plan.pictureName(area)
        XCTAssertNotNil(name.range(of: "^Drawn plan [0-9A-F]{8} [0-9a-f]{12}\\.png$", options: .regularExpression), name)
        plan.extra["later"] = .bool(true)
        plan.measured = true
        XCTAssertEqual(plan.pictureName(area), name)
        XCTAssertEqual(try DrawnPlanFile.read(DrawnPlanFile.write(plan, picture: nil)).pictureName(area), name)
        try plan.setThickness(wall, 0.2)
        XCTAssertNotEqual(plan.pictureName(area), name)
        XCTAssertNotEqual(plan.pictureName(area), plan.pictureName(UUID()))
    }

    func testOnlyWithTheFeatureOn() async throws {
        TestingFeatures.shared.start(demo: false, mayChange: { true }, willSwitchOff: { _ in })
        defer { TestingFeatures.shared.reset() }
        let drawn = DrawnPlans()
        var area = Area(name: "Cottage", serverImage: "Drawn plan 1 2.png")
        area.storedDrawing = DrawnPlanFile.write(DrawnPlan(), picture: "Drawn plan 1 2.png")
        await drawn.load(area)
        XCTAssertNil(drawn.image(of: area))
        XCTAssertNil(drawn.plan(of: area))
        XCTAssertEqual(drawn.mark(of: area), "")
        TestingFeatures.shared.set(.drawnPlans, true)
        XCTAssertNotNil(drawn.plan(of: area))
        await drawn.load(area)
        XCTAssertNotNil(drawn.image(of: area))
        // Given another image on a device that knows nothing of drawings: that image it is.
        var other = area
        other.serverImage = "Cottage.png"
        XCTAssertNil(drawn.plan(of: other))
        XCTAssertNil(drawn.image(of: other))
        // Made by a newer app: shown from its picture, and not to be changed here.
        var newer = area
        newer.storedDrawing?["format"] = .number(7)
        XCTAssertNil(drawn.plan(of: newer))
        XCTAssertEqual(drawn.problem(of: newer), .newer)
        XCTAssertNil(drawn.image(of: newer))
    }

    func testPicture() throws {
        guard let folder = ProcessInfo.processInfo.environment["DRAWN_PICTURES"] else { return }
        let plan = DrawnPlan.sample
        try XCTUnwrap(DrawnPlanPicture.png(plan)).write(to: URL(fileURLWithPath: folder).appending(path: "picture.png"))
    }
}
