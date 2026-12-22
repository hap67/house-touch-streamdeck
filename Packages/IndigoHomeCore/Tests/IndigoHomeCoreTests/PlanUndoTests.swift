#if os(macOS)
import XCTest
@testable import IndigoHomeCore

/// Undo and redo in the plan editor: every kind of change, and what they do beside other people's changes,
/// against the plugin's real rules.
@MainActor
final class PlanUndoTests: SharedHouseTestCase {
    private func onEachLayer(_ body: (String) async throws -> Void) async throws {
        for layer in [shared, robin] {
            try await tearDown()
            try await setUp()
            try await body(layer)
        }
    }

    private func undo() { layout.undo(in: areaID, using: indigo) }
    private func redo() { layout.redo(in: areaID, using: indigo) }
    private var canUndo: Bool { layout.canUndo(in: areaID) }
    private var canRedo: Bool { layout.canRedo(in: areaID) }
    private func start(_ layer: String) -> Double { layer == shared ? 0.25 : 0.5 }

    private func item(_ id: UUID) throws -> Placement { try XCTUnwrap(layout.placement(id, in: areaID)) }

    private func change(_ id: UUID, _ work: (inout Placement) -> Void) throws {
        var item = try item(id)
        work(&item)
        layout.updatePlacement(item, in: areaID)
    }

    /// The layer as it would be stored, unknown fields, items and areas included.
    private func copy(_ layer: String) throws -> NSObject {
        let encoder = JSONEncoder()
        let data = layer == shared ? try encoder.encode(layout.layout) : try encoder.encode(layout.people[robin] ?? PersonalLayout())
        return try plain(data)
    }

    /// For comparing: who hides what is a set, stored in any order.
    private func plain(_ data: Data) throws -> NSObject {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if let hidden = object["hidden"] as? [String] { object["hidden"] = hidden.sorted() }
        return object as NSDictionary
    }

    /// Each change, taken back to the start and done again to the end: the layer is exactly what it was at every
    /// point, here and in the plugin.
    private func walk(_ layer: String, _ steps: [() throws -> Void]) async throws {
        var copies = [try copy(layer)]
        for (index, step) in steps.enumerated() {
            try step()
            layout.save(using: indigo)
            await settle()
            let now = try copy(layer)
            XCTAssertNotEqual(now, copies.last, "step \(index)")
            copies.append(now)
        }
        func check(_ index: Int, _ what: String) async throws {
            await settle()
            XCTAssertEqual(try copy(layer), copies[index], "\(what) to \(index)")
            let stored = try plain(Data(rules.stored(layer).json.utf8))
            XCTAssertEqual(stored, copies[index], "stored, \(what) to \(index)")
        }
        for _ in 1...2 {
            for index in steps.indices.reversed() {
                XCTAssertTrue(canUndo)
                undo()
                try await check(index, "undo")
            }
            XCTAssertFalse(canUndo)
            for index in 1...steps.count {
                XCTAssertTrue(canRedo)
                redo()
                try await check(index, "redo")
            }
            XCTAssertFalse(canRedo)
        }
    }

    func testEveryChangeToTheSharedPlan() async throws {
        me = .kid
        try await begin(by: .kid)
        edit(shared)
        var made: UUID?
        try await walk(shared, [
            { self.layout.addPlacement(kind: .device, objectId: 20, to: self.areaID) },
            { self.layout.addPlacement(kind: .actionGroup, objectId: 21, to: self.areaID) },
            { self.layout.addPlacement(kind: .device, objectId: 22, to: self.areaID, string: true) },
            { self.layout.addText("Den", to: self.areaID) },
            { self.layout.addShadeGroup("Nook", to: self.areaID) },
            { self.layout.movePlacement(self.lampID, in: self.areaID, to: CGPoint(x: 0.9, y: 0.1)) },
            { try self.change(self.stringID) { $0.endY = 0.5 } },                               // a handle
            { try self.change(self.runID) { $0.setRun($0.runPoints.map { CGPoint(x: $0.x, y: $0.y + 0.1) }) } },
            { try self.change(self.runID) { $0.addBend(at: 1, CGPoint(x: 0.15, y: 0.3)) } },
            { try self.change(self.runID) { $0.removeBend(at: 2) } },
            { try self.change(self.wordsID) { $0.label = "Pantry" } },
            { try self.change(self.wordsID) { $0.textSize = .large } },
            { try self.change(self.lampID) { $0.style = .lamp } },
            { try self.change(self.lampID) { $0.confirm = true } },
            { try self.change(self.lampID) { $0.invert = true } },
            { try self.change(self.lampID) { $0.controlledBy = 30 } },
            { try self.change(self.lampID) { $0.stateImages = StateImageSet(rules: [StateImageRule()]) } },
            { try self.change(self.runID) { $0.shades = [7] } },
            { made = self.layout.duplicatePlacement(self.lampID, in: self.areaID) },
            { self.layout.combineFanAndLight(fan: self.fanID, light: self.lampID, in: self.areaID) },
            { self.layout.separateLight(self.fanID, in: self.areaID) },
            { self.layout.removePlacement(try XCTUnwrap(made), from: self.areaID) },
            { self.layout.removePlacement(self.runID, from: self.areaID) },
        ])
        XCTAssertFalse(try rules.clashes(shared).locked)
        XCTAssertEqual(try rules.clashes(shared).undos, 0)
    }

    func testEveryChangeToSomeonesItems() async throws {
        me = .kid
        try await begin(by: .kid)
        edit(robin)
        try await walk(robin, [
            { self.layout.toggleHidden(self.lampID) },
            { self.layout.toggleHidden(self.runID) },
            { self.layout.toggleHidden(self.lampID) },
            { self.layout.addText("Mine", to: self.areaID) },
            { try self.change(self.robinsLamp) { $0.label = "Reading" } },
            { self.layout.removePlacement(self.robinsLamp, from: self.areaID) },
        ])
        XCTAssertEqual(try rules.clashes(robin).undos, 0)
    }

    /// The first item of someone who had none: undone, the layer is as empty as it was.
    func testSomeonesFirstItem() async throws {
        me = .kid
        try await begin(by: .kid)
        try someoneSaves(robin, as: .kid) { _ in #"{"version":1,"placements":{},"hidden":[]}"# }
        await deliver()
        edit(robin)
        let before = try copy(robin)
        layout.addText("Mine", to: areaID)
        layout.save(using: indigo)
        await settle()
        undo()
        await settle()
        XCTAssertEqual(try copy(robin), before)
        redo()
        XCTAssertEqual(layout.people[robin]?.placements[areaID.uuidString]?.first?.label, "Mine")
    }

    // MARK: What is one step

    func testTypingOrSlidingInOneFieldIsOneStep() async throws {
        try await begin(by: nil)
        edit(shared)
        for text in ["P", "Pa", "Pan", "Pantry"] { try change(wordsID) { $0.label = text } }
        try change(wordsID) { $0.textSize = .small }
        try change(wordsID) { $0.textSize = .large }                    // choices are a step each
        layout.save(using: indigo)
        undo()
        XCTAssertEqual(try item(wordsID).textSize, .small)
        undo()
        XCTAssertEqual(try item(wordsID).textSize, .medium)
        XCTAssertEqual(try item(wordsID).label, "Pantry")
        undo()
        XCTAssertEqual(try item(wordsID).label, "Kitchen")
        XCTAssertFalse(canUndo)

        // A state image's strength, slid, then its value, typed.
        try change(lampID) { $0.stateImages = StateImageSet(rules: [StateImageRule()]) }
        for opacity in [0.9, 0.7, 0.5] { try change(lampID) { $0.stateImages?.rules[0].look.opacity = opacity } }
        for to in [4.0, 40] { try change(lampID) { $0.stateImages?.rules[0].to = to } }
        undo()
        XCTAssertNil(try item(lampID).stateImages?.rules[0].to)
        XCTAssertEqual(try item(lampID).stateImages?.rules[0].look.opacity, 0.5)
        undo()
        XCTAssertNil(try item(lampID).stateImages?.rules[0].look.opacity)
        undo()
        XCTAssertNil(try item(lampID).stateImages)
        XCTAssertFalse(canUndo)
    }

    /// The same field again, after its sheet was closed, after something else, or after an undo: its own step.
    func testWhatEndsATypingRun() async throws {
        try await begin(by: nil)
        edit(shared)
        func type(_ text: String) throws { try change(wordsID) { $0.label = text } }
        try type("A")
        layout.save(using: indigo)
        try type("AB")
        layout.movePlacement(lampID, in: areaID, to: CGPoint(x: 0.9, y: 0.9))
        try type("ABC")
        undo()
        XCTAssertEqual(try item(wordsID).label, "AB")
        undo()
        undo()
        XCTAssertEqual(try item(wordsID).label, "A")
        try type("AZ")
        XCTAssertFalse(canRedo)
        undo()
        XCTAssertEqual(try item(wordsID).label, "A")
        undo()
        XCTAssertEqual(try item(wordsID).label, "Kitchen")
        // Typed and taken out again: nothing to undo.
        try type("Kitchen 2")
        try type("Kitchen")
        XCTAssertFalse(canUndo)
        // Nothing changed at all.
        layout.movePlacement(lampID, in: areaID, to: CGPoint(x: 0.25, y: 0.5))
        XCTAssertFalse(canUndo)
    }

    func testUndoBelongsToOneEditAndOnePlan() async throws {
        try await begin(by: nil)
        edit(shared)
        let other = layout.addArea(name: "Attic", imageName: nil, imageURL: nil)
        layout.addText("Box", to: other)
        move(shared, to: 0.75)
        // Plan settings changed since aren't an item's change, and stay.
        var area = try XCTUnwrap(layout.area(areaID))
        area.name = "Ground Floor"
        layout.updateArea(area)
        undo()
        XCTAssertEqual(lamp(shared), 0.25)
        XCTAssertEqual(layout.area(areaID)?.name, "Ground Floor")
        XCTAssertFalse(canUndo)
        XCTAssertEqual(layout.area(other)?.placements.count, 1)
        XCTAssertTrue(layout.canUndo(in: other))
        layout.deleteArea(other)
        XCTAssertFalse(layout.undo(in: other, using: indigo))
        move(shared, to: 0.875)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertFalse(canUndo || canRedo)
        edit(shared)
        XCTAssertFalse(canUndo || canRedo)
        undo()
        XCTAssertEqual(lamp(shared), 0.875)
    }

    // MARK: Someone else's copy

    /// Why it matters: sending the copy from before someone else's save undoes theirs, and after a clash the
    /// plugin locks the plan for everyone but an admin (or the Owner).
    func testSendingAnOldCopyDoesLockThePlan() async throws {
        try await begin(by: .kid)
        let old = try rules.stored(shared)
        try someoneSaves(as: .kid, adding("Theirs", to: shared))
        _ = try rules.save(shared, old.json, base: old.version, who: .admin)
        XCTAssertTrue(try rules.clashes(shared).locked)
        XCTAssertEqual(try rules.clashes(shared).undos, 1)
    }

    /// Theirs arrives during the edit, from anyone, to anyone: undo stops there, and Done takes theirs in.
    func testTheirCopyArrivingEndsUndo() async throws {
        for who in [RealPluginRules.Who.owner, .admin, .kid, nil] {
            try await onEachLayer { layer in
                me = who
                try await begin(by: who)
                edit(layer)
                move(layer, to: 0.75)
                await settle()
                await deliver()
                XCTAssertTrue(canUndo)
                try someoneSaves(layer, as: who == nil ? nil : .guest, adding("Theirs", to: layer))
                await deliver()
                XCTAssertFalse(canUndo)
                XCTAssertTrue(layout.othersChanged)
                undo()
                await settle()
                XCTAssertEqual(saves.count, 1)
                XCTAssertEqual(lamp(layer), 0.75)
                layout.endEditing(using: indigo)
                await settle()
                XCTAssertEqual(saves.count, 1)
                XCTAssertEqual(lamp(layer), 0.75)
                XCTAssertEqual(try storedWords(layer), ["Theirs"])
                XCTAssertEqual(try rules.clashes(layer).undos, 0)
            }
        }
    }

    /// An admin goes on editing over a kid's change: the plugin's rank rule puts the admin's on top. Undo then
    /// goes back over what was done since only, never to the plan from before the kid's.
    func testGoingOnEditingAfterTheirs() async throws {
        try await onEachLayer { layer in
            me = .admin
            try await begin(by: .admin)
            edit(layer)
            move(layer, to: 0.75)
            await settle()
            try someoneSaves(layer, as: .kid, adding("Theirs", to: layer))
            await deliver()
            move(layer, to: 0.875)
            XCTAssertFalse(canUndo)             // theirs is still held back
            await settle()
            await deliver()
            XCTAssertFalse(layout.othersChanged)
            XCTAssertFalse(canUndo)
            move(layer, to: 0.625)
            await settle()
            undo()
            await settle()
            XCTAssertEqual(try storedLamp(layer), 0.875)
            XCTAssertFalse(canUndo)
            XCTAssertFalse(try rules.clashes(layer).locked)
            XCTAssertEqual(try rules.clashes(layer).undos, 0)
        }
    }

    /// While the app asks nothing can be undone; after Use Theirs or Keep Mine only what is done from then on.
    func testAQuestionAndItsAnswers() async throws {
        for keepMine in [true, false] {
            try await onEachLayer { layer in
                try await begin(by: nil)
                edit(layer)
                move(layer, to: 0.75)
                await settle()
                try someoneSaves(layer, as: nil, adding("Theirs", to: layer))
                move(layer, to: 0.875)
                await settle()
                XCTAssertNotNil(layout.conflict)
                XCTAssertFalse(canUndo || canRedo)
                undo()
                XCTAssertEqual(lamp(layer), 0.875)
                layout.resolveConflict(keepMine: keepMine, using: indigo)
                XCTAssertFalse(canUndo || canRedo)
                undo()
                await settle()
                await deliver()
                XCTAssertFalse(canUndo || canRedo)
                XCTAssertEqual(try storedLamp(layer), keepMine ? 0.875 : 0.75)
                XCTAssertEqual(try storedWords(layer), keepMine ? [] : ["Theirs"])
                move(layer, to: 0.625)
                await settle()
                undo()
                await settle()
                XCTAssertEqual(try storedLamp(layer), keepMine ? 0.875 : 0.75)
                XCTAssertEqual(try storedWords(layer), keepMine ? [] : ["Theirs"])
                XCTAssertNil(layout.conflict)
            }
        }
    }

    /// The plugin kept theirs: it is on the plan now, and undo doesn't go back behind it.
    func testKeptTheirsEndsUndo() async throws {
        try await onEachLayer { layer in
            me = .kid
            try await begin(by: .kid)
            edit(layer)
            move(layer, to: 0.75)
            await settle()
            try someoneSaves(layer, as: .guest, adding("Theirs", to: layer))
            move(layer, to: 0.875)
            await settle()
            XCTAssertNotNil(layout.keptNotice)
            XCTAssertFalse(canUndo || canRedo)
            undo()
            await settle()
            XCTAssertEqual(try storedWords(layer), ["Theirs"])
            XCTAssertEqual(lamp(layer), 0.75)
            move(layer, to: 0.5625)
            undo()
            await settle()
            XCTAssertEqual(try storedWords(layer), ["Theirs"])
            XCTAssertEqual(try storedLamp(layer), 0.75)
            XCTAssertFalse(try rules.clashes(layer).locked)
        }
    }

    /// A change and its undo, with theirs saved in between and not seen yet: each kind of answer.
    func testUndoneBeforeTheAnswerCame() async throws {
        for who in [RealPluginRules.Who.admin, .kid, nil] {
            try await onEachLayer { layer in
                me = who
                try await begin(by: who)
                edit(layer)
                try someoneSaves(layer, as: who == nil ? nil : .guest, adding("Theirs", to: layer))
                holdAnswers = true
                move(layer, to: 0.75)
                await settle()
                undo()
                await release()
                await deliver()
                layout.endEditing(using: indigo)
                await settle()
                XCTAssertNil(layout.conflict)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
                XCTAssertEqual(lamp(layer), start(layer))
                // An admin's change replaces theirs by rank, as any admin's does; the undo follows it. From anyone
                // else theirs stays, and comes in.
                XCTAssertEqual(try storedWords(layer), who?.rank == 1 ? [] : ["Theirs"])
                XCTAssertFalse(try rules.clashes(layer).locked)
                XCTAssertEqual(try rules.clashes(layer).undos, 0)
            }
        }
    }

    // MARK: Failed and offline

    /// Offline, a change and its undo: nothing is left to send, so what someone saved meanwhile simply comes in.
    func testUndoneOffline() async throws {
        for who in [RealPluginRules.Who.admin, .kid, nil] {
            for editing in [true, false] {
                try await onEachLayer { layer in
                    me = who
                    try await begin(by: who)
                    edit(layer)
                    line = .down
                    move(layer, to: 0.75)
                    move(layer, to: 0.875)
                    await settle()
                    XCTAssertEqual(layout.unsentLayers, [layer])
                    undo()
                    await settle()
                    XCTAssertEqual(layout.unsentLayers, [layer])
                    undo()
                    await settle()
                    XCTAssertTrue(layout.unsentLayers.isEmpty)
                    XCTAssertTrue(canRedo)
                    if !editing { layout.endEditing(using: indigo) }
                    line = .up
                    try someoneSaves(layer, as: who == nil ? nil : .guest, adding("Theirs", to: layer))
                    await deliver()
                    layout.endEditing(using: indigo)
                    await settle()
                    XCTAssertTrue(saves.isEmpty)
                    XCTAssertNil(layout.conflict)
                    XCTAssertEqual(try storedWords(layer), ["Theirs"])
                    XCTAssertEqual(try rules.clashes(layer).undos, 0)
                }
            }
        }
    }

    /// Done again after being undone offline: it waits again, and goes out when asked.
    func testRedoneOffline() async throws {
        try await onEachLayer { layer in
            try await begin(by: nil)
            edit(layer)
            line = .down
            move(layer, to: 0.75)
            await settle()
            undo()
            redo()
            await settle()
            XCTAssertEqual(layout.unsentLayers, [layer])
            line = .up
            layout.endEditing(using: indigo)
            await settle()
            XCTAssertEqual(try storedLamp(layer), 0.75)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
        }
    }

    /// The answer was lost. Undone: not sent blind, because someone may have saved on the old copy meanwhile.
    func testUndoneAfterALostAnswer() async throws {
        for line in [Line.answerLost, .requestLost] {
            try await onEachLayer { layer in
                me = .admin
                try await begin(by: .admin)
                edit(layer)
                self.line = line
                move(layer, to: 0.75)
                await settle()
                XCTAssertEqual(layout.unsentLayers, [layer])
                self.line = .up
                undo()
                await settle()
                XCTAssertEqual(saves.count, 1)
                if line == .answerLost {
                    // It had got there: its copy comes back, and Done sends the undone plan on top of it.
                    await deliver()
                    XCTAssertEqual(lamp(layer), start(layer))
                    layout.endEditing(using: indigo)
                    await settle()
                    XCTAssertEqual(try storedLamp(layer), start(layer))
                } else {
                    // It hadn't, and a kid saved on the old copy: theirs comes in.
                    try someoneSaves(layer, as: .kid, adding("Theirs", to: layer))
                    await deliver()
                    layout.endEditing(using: indigo)
                    await settle()
                    XCTAssertEqual(saves.count, 1)
                    XCTAssertEqual(try storedWords(layer), ["Theirs"])
                }
                XCTAssertNil(layout.conflict)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
                XCTAssertFalse(try rules.clashes(layer).locked)
                XCTAssertEqual(try rules.clashes(layer).undos, 0)
            }
        }
    }

    /// Turned down by the plugin (the plan is locked): undone, nothing waits.
    func testUndoneAfterARefusal() async throws {
        try await begin(by: .kid)
        let old = try rules.stored(shared)
        try someoneSaves(as: .kid, adding("Theirs", to: shared))
        _ = try rules.save(shared, old.json, base: old.version, who: .admin)            // locks it
        undelivered.append((shared, try rules.stored(shared).json, try rules.stored(shared).version))
        await deliver()
        me = .kid
        edit(shared)
        move(shared, to: 0.75)
        await settle()
        XCTAssertEqual(layout.unsentLayers, [shared])
        undo()
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        XCTAssertEqual(lamp(shared), 0.25)
    }

    // MARK: The same copy sent twice

    /// Moved, undone, done again, and the three copies come back one by one: all this device's own.
    func testOwnCopiesComingBackAfterUndoAndRedo() async throws {
        try await onEachLayer { layer in
            me = .kid
            try await begin(by: .kid)
            edit(layer)
            move(layer, to: 0.75)
            undo()
            redo()
            await settle()
            XCTAssertEqual(saves.count, 3)
            for _ in 1...3 {
                await deliver(1)
                XCTAssertFalse(layout.othersChanged)
                XCTAssertTrue(canUndo)
                XCTAssertEqual(lamp(layer), 0.75)
            }
            layout.endEditing(using: indigo)
            await settle()
            XCTAssertEqual(saves.count, 3)
            XCTAssertEqual(lamp(layer), 0.75)
        }
    }

    // MARK: Anything, in any order

    private func words(_ layer: String) -> [String?] {
        (layer == shared ? layout.area(areaID)?.placements : layout.people[robin]?.placements[areaID.uuidString])?
            .filter { $0.kind == .text }.map(\.label) ?? []
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    /// Changes, undos, redos, Done and Edit, going offline and coming back, other people's saves and their
    /// arrival, questions and answers, in hundreds of random orders. No save of this device's is ever counted as undoing someone
    /// else's, the plan is never locked, an undo or a redo never takes anything of someone else's off the plan
    /// here, and in the end the device and the plugin agree.
    func testAnyOrderNeverUndoesSomeoneElse() async throws {
        var steps = 0, undos = 0, answered = 0
        for seed in 1...36 {
            for who in [RealPluginRules.Who.admin, .kid, nil] {
                let layer = seed.isMultiple(of: 2) ? shared : robin
                try await tearDown()
                try await setUp()
                me = who
                try await begin(by: who)
                var dice = Dice(state: UInt64(seed) &* 7919 &+ UInt64(who?.rank ?? 5))
                edit(layer)
                for turn in 0..<40 {
                    steps += 1
                    if layout.conflict != nil {
                        answered += 1
                        layout.resolveConflict(keepMine: Bool.random(using: &dice), using: indigo)
                    }
                    switch Int.random(in: 0..<16, using: &dice) {
                    case 0...3: if layout.isEditing { move(layer, to: Double(Int.random(in: 1...999, using: &dice)) / 1000) }
                    case 4...6:
                        if canUndo { undos += 1 }
                        let theirs = words(layer)
                        undo()
                        XCTAssertEqual(words(layer), theirs)
                    case 7:
                        let theirs = words(layer)
                        redo()
                        XCTAssertEqual(words(layer), theirs)
                    case 8: try someoneSaves(layer, as: who == nil ? nil : .guest, adding("T\(seed).\(turn)", to: layer))
                    case 9, 10: await deliver(min(undelivered.count, Int.random(in: 1...3, using: &dice)))
                    case 11: if layout.isEditing { layout.endEditing(using: indigo) } else { edit(layer) }
                    case 12: line = line == .up ? .down : .up
                    case 13: drop()
                    case 14: await reconnect()              // sends what waits, if it may
                    default: await settle()
                    }
                    let clashes = try rules.clashes(layer)
                    XCTAssertFalse(clashes.locked, "\(seed) \(who?.name ?? "-") \(turn)")
                    XCTAssertEqual(clashes.undos, 0, "\(seed) \(who?.name ?? "-") \(turn)")
                    if clashes.locked || clashes.undos > 0 { return }
                }
                // Quiet again: everything arrives, every question is answered, and what waits is sent.
                line = .up
                for _ in 0..<6 {
                    await settle()
                    await deliver()
                    layout.resolveConflict(keepMine: true, using: indigo)
                    if layout.isEditing { layout.endEditing(using: indigo) }
                    if !layout.unsentLayers.isEmpty { layout.retryUnsent(using: indigo) }
                }
                await settle()
                await deliver()
                XCTAssertTrue(layout.unsentLayers.isEmpty, "\(seed) \(who?.name ?? "-")")
                XCTAssertEqual(lamp(layer), try storedLamp(layer), "\(seed) \(who?.name ?? "-")")
                XCTAssertEqual(try rules.clashes(layer).undos, 0)
            }
        }
        XCTAssertGreaterThan(undos, 200)
        XCTAssertGreaterThan(answered, 20)
        XCTAssertEqual(steps, 36 * 3 * 40)
    }
}
#endif
