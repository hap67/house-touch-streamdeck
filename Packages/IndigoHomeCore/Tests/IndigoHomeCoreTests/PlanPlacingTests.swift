import XCTest
@testable import IndigoHomeCore

/// Where new items land, and what selects an item with the mouse.
@MainActor
final class PlanPlacingTests: XCTestCase {
    private let plan = CGSize(width: 1000, height: 600)
    private let pane = CGSize(width: 1100, height: 700)
    private let tilt = TiltTransform([0.8, 0.1, 0.05, 0, 0.7, 0.2, 0, 0.2, 1])!

    private func view(_ zoom: CGFloat = 1, _ pan: CGSize = .zero, tilted: Bool = false) -> PlanView {
        PlanView(pane: pane, plan: plan, zoom: zoom, pan: pan, tilt: tilted ? tilt : nil)
    }

    private func onScreen(_ unit: CGPoint, _ view: PlanView) -> CGPoint {
        let point = PlanGeometry.shown(unit, in: view.plan, tilt: view.tilt)
        return CGPoint(x: (point.x - view.plan.width / 2) * view.zoom + view.pane.width / 2 + view.pan.width,
                       y: (point.y - view.plan.height / 2) * view.zoom + view.pane.height / 2 + view.pan.height)
    }

    func testTheMiddleOfAWholePlan() {
        let spot = PlanLanding(view: view()).spot(avoiding: [])
        XCTAssertEqual(spot.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(spot.y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(PlanLanding().spot(avoiding: []), CGPoint(x: 0.5, y: 0.5))
    }

    /// Zoomed, moved and tilted: in the middle of the pane, as long as that is on the plan.
    func testTheMiddleOfWhatShows() {
        for tilted in [false, true] {
            for (zoom, pan) in [(3, CGSize(width: 300, height: -200)), (6, CGSize(width: -900, height: 500)), (2, .zero)] as [(CGFloat, CGSize)] {
                let view = view(zoom, pan, tilted: tilted)
                let spot = PlanLanding(view: view).spot(avoiding: [])
                let seen = onScreen(spot, view)
                XCTAssertEqual(seen.x, pane.width / 2, accuracy: 0.01, "\(zoom) \(pan) \(tilted)")
                XCTAssertEqual(seen.y, pane.height / 2, accuracy: 0.01)
            }
        }
    }

    /// Half the plan pushed off the left: the middle of the part that is left, not of the pane.
    func testThePlanMovedAside() {
        let view = view(1, CGSize(width: -550, height: 0))
        let spot = PlanLanding(view: view).spot(avoiding: [])
        XCTAssertEqual(spot.x, 0.75, accuracy: 1e-9)
        XCTAssertEqual(spot.y, 0.5, accuracy: 1e-9)
    }

    func testAlwaysInsideThePlan() {
        for tilted in [false, true] {
            for pan in [CGSize(width: 5000, height: 0), CGSize(width: -5000, height: 5000), CGSize(width: 0, height: -5000)] {
                for click in [nil, CGPoint(x: -300, y: 5000)] {
                    let landing = PlanLanding(view: view(2, pan, tilted: tilted), click: click)
                    var taken: [CGPoint] = []
                    for _ in 0..<12 { taken.append(landing.spot(avoiding: taken)) }
                    let line = landing.line(length: 0.2, avoiding: taken)
                    for point in taken + [line.a, line.b] {
                        XCTAssertTrue((0...1).contains(point.x) && (0...1).contains(point.y), "\(point)")
                    }
                    XCTAssertEqual(Set(taken.map { "\($0)" }).count, taken.count)
                }
            }
        }
    }

    /// Where it was right-clicked, whatever the zoom.
    func testWhereItWasClicked() {
        for tilted in [false, true] {
            let view = view(3, CGSize(width: 100, height: 50), tilted: tilted)
            let click = PlanGeometry.planPoint(CGPoint(x: 200, y: 600), pane: pane, plan: plan, zoom: 3, pan: view.pan)
            let seen = onScreen(PlanLanding(view: view, click: click).spot(avoiding: []), view)
            XCTAssertEqual(seen.x, 200, accuracy: 0.01)
            XCTAssertEqual(seen.y, 600, accuracy: 0.01)
        }
    }

    /// Twenty added one after another: each can be seen and taken by itself, and stays on screen.
    func testSeveralDontLandOnEachOther() {
        for tilted in [false, true] {
            for zoom in [1, 4] as [CGFloat] {
                let view = view(zoom, tilted: tilted)
                var taken: [CGPoint] = []
                for _ in 0..<20 { taken.append(PlanLanding(view: view).spot(avoiding: taken)) }
                let seen = taken.map { onScreen($0, view) }
                for (i, a) in seen.enumerated() {
                    XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(a))
                    for b in seen[..<i] { XCTAssertGreaterThan(hypot(a.x - b.x, a.y - b.y), 28) }
                }
            }
        }
    }

    /// A crowded plan still gives a spot, and not one exactly on another item.
    func testACrowdedPlan() {
        let taken = (0...100).flatMap { x in (0...60).map { CGPoint(x: Double(x) / 100, y: Double($0) / 60) } }
        let spot = PlanLanding(view: view()).spot(avoiding: taken)
        XCTAssertFalse(taken.contains(spot))
    }

    /// A line lies across the spot with both its ends on screen, and isn't squashed against an edge.
    func testALine() {
        let whole = PlanLanding(view: view()).line(length: 0.2, avoiding: [])
        XCTAssertEqual(whole.a.x, 0.4, accuracy: 1e-9)
        XCTAssertEqual(whole.b.x, 0.6, accuracy: 1e-9)
        XCTAssertEqual(whole.a.y, 0.5, accuracy: 1e-9)
        let close = view(6)
        let line = PlanLanding(view: close).line(length: 0.2, avoiding: [])
        for end in [line.a, line.b] { XCTAssertTrue(CGRect(origin: .zero, size: pane).contains(onScreen(end, close))) }
        for click in [CGPoint(x: 0, y: 300), CGPoint(x: 1000, y: 300)] {
            let edge = PlanLanding(view: view(), click: click).line(length: 0.2, avoiding: [])
            XCTAssertEqual(edge.b.x - edge.a.x, 0.2, accuracy: 1e-9)
        }
    }

    /// Through the store: every kind of item, together, each in its own place.
    func testTheStoreAddsThemApart() throws {
        LayoutStore.cacheFolderForTests = FileManager.default.temporaryDirectory.appending(path: "plans-\(UUID())")
        defer {
            LayoutStore.cacheFolderForTests.map { try? FileManager.default.removeItem(at: $0) }
            LayoutStore.cacheFolderForTests = nil
        }
        let store = LayoutStore(demo: true)
        let area = store.addArea(name: "Main", imageName: nil, imageURL: nil)
        store.beginEditing(.shared)
        let landing = PlanLanding(view: view(2, CGSize(width: 200, height: 0)))
        store.addPlacement(kind: .device, objectId: 1, to: area, landing: landing)
        store.addPlacement(kind: .actionGroup, objectId: 2, to: area, landing: landing)
        store.addText("Kitchen", to: area, landing: landing)
        store.addShadeGroup("Bay", to: area, landing: landing)
        store.addPlacement(kind: .device, objectId: 3, to: area, landing: landing, string: true)
        store.addText("Den", to: area, landing: landing)
        let items = try XCTUnwrap(store.area(area)).placements
        XCTAssertEqual(items.map(\.kind), [.device, .actionGroup, .text, .shadeGroup, .device, .text])
        XCTAssertEqual(items[0].x, 0.4, accuracy: 1e-9)
        let middles = items.map { item -> CGPoint in
            if item.kind == .shadeGroup { return CGPoint(x: (item.runPoints[0].x + item.runPoints[1].x) / 2, y: item.y) }
            return CGPoint(x: (item.x + (item.endX ?? item.x)) / 2, y: item.y)
        }
        for (i, a) in middles.enumerated() {
            for b in middles[..<i] { XCTAssertGreaterThan(hypot((a.x - b.x) * 1000, (a.y - b.y) * 600), 14) }
        }
        XCTAssertNotNil(items[4].endX)
        XCTAssertEqual(items[3].x, items[3].runPoints[0].x)
    }

    // MARK: Selecting

    /// A click on empty plan clears at once; two there are a double-click, but one on an item and one beside it aren't.
    func testClicksOnEmptyPlan() {
        var selection = PlanSelection()
        let fan = UUID()
        XCTAssertFalse(selection.click(fan, at: 1, interval: 0.5))
        XCTAssertFalse(selection.clickEmpty(at: 1.1, interval: 0.5))
        XCTAssertNil(selection.item)
        XCTAssertTrue(selection.clickEmpty(at: 1.3, interval: 0.5))
        XCTAssertFalse(selection.clickEmpty(at: 1.4, interval: 0.5), "a third click starts again")
        XCTAssertFalse(selection.click(fan, at: 1.5, interval: 0.5), "empty plan, then the item: one click on it")
        XCTAssertEqual(selection.item, fan)
        XCTAssertFalse(selection.clickEmpty(at: 3, interval: 0.5))
        XCTAssertFalse(selection.clickEmpty(at: 4, interval: 0.5), "too slow")
    }

    func testClickAndDoubleClick() {
        let a = UUID(), b = UUID()
        var selection = PlanSelection()
        XCTAssertFalse(selection.click(a, at: 10, interval: 0.5))
        XCTAssertEqual(selection.item, a)
        XCTAssertTrue(selection.click(a, at: 10.3, interval: 0.5))
        XCTAssertEqual(selection.item, a)
        XCTAssertFalse(selection.click(a, at: 10.5, interval: 0.5))     // the third of three
        XCTAssertFalse(selection.click(b, at: 10.6, interval: 0.5))     // another item
        XCTAssertEqual(selection.item, b)
        XCTAssertFalse(selection.click(b, at: 12, interval: 0.5))       // too late
        selection.select(b)                                             // dragged in between
        XCTAssertFalse(selection.click(b, at: 12.1, interval: 0.5))
        selection.clear()
        XCTAssertNil(selection.item)
        XCTAssertFalse(selection.click(b, at: 12.2, interval: 0.5))
    }

    func testKeys() {
        func act(_ key: PlanSelection.Key, typing: Bool = false, dragging: Bool = false, selected: Bool = true) -> PlanSelection.Act? {
            PlanSelection.act(key, typing: typing, dragging: dragging, selected: selected)
        }
        XCTAssertEqual(act(.delete), .remove)
        XCTAssertNil(act(.delete, typing: true))
        XCTAssertNil(act(.delete, dragging: true))
        XCTAssertNil(act(.delete, selected: false))
        XCTAssertEqual(act(.escape), .clear)
        XCTAssertEqual(act(.escape, dragging: true), .putBack)
        XCTAssertEqual(act(.escape, dragging: true, selected: false), .putBack)
        XCTAssertNil(act(.escape, typing: true))
        XCTAssertNil(act(.escape, selected: false))
    }

    // MARK: The Edit menu

    private final class Typed: NSObject { var text = "" }

    /// Edit › Undo and Redo follow the plan's history, with the window's own undo manager.
    func testUndoMenu() async {
        let manager = UndoManager(), menu = PlanUndoMenu()
        manager.groupsByEvent = false
        var undone = 0, all = 3
        func show() {
            menu.show(in: manager, canUndo: undone < all, canRedo: undone > 0) { redo in
                undone += redo ? -1 : 1
                show()
            }
        }
        func settle() async { for _ in 0..<10 { await Task.yield() } }
        show()
        for step in 1...3 {
            XCTAssertTrue(manager.canUndo)
            manager.undo()
            await settle()
            XCTAssertEqual(undone, step)
            XCTAssertTrue(manager.canRedo)
        }
        XCTAssertFalse(manager.canUndo)
        for step in [2, 1, 0] {
            manager.redo()
            await settle()
            XCTAssertEqual(undone, step)
            XCTAssertTrue(manager.canUndo)
        }
        XCTAssertFalse(manager.canRedo)
        // Forgotten by the store (someone else's copy came in), then the edit over.
        all = 0
        show()
        XCTAssertFalse(manager.canUndo)
        all = 1
        show()
        menu.clear()
        XCTAssertFalse(manager.canUndo || manager.canRedo)
    }

    /// Text typed in the same window: undone first when it is newer, and never mistaken for the plan's while its
    /// field has the focus.
    func testUndoMenuBesideTyping() async {
        let manager = UndoManager(), menu = PlanUndoMenu(), field = Typed()
        manager.groupsByEvent = false
        var steps = 0, typing = true
        func type(_ text: String) {
            let old = field.text
            field.text = text
            manager.beginUndoGrouping()
            manager.registerUndo(withTarget: field) { $0.text = old }
            manager.endUndoGrouping()
        }
        func settle() async { for _ in 0..<10 { await Task.yield() } }
        func show() { menu.show(in: manager, canUndo: true, canRedo: false, mayStep: { !typing }) { _ in steps += 1 } }
        type("a")
        show()                      // the plan's step lies over the text's
        manager.undo()
        await settle()
        XCTAssertEqual(steps, 0)
        XCTAssertEqual(field.text, "")
        typing = false
        show()
        type("b")
        manager.undo()
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(steps, 0)
        manager.undo()
        XCTAssertEqual(steps, 1)
    }
}
