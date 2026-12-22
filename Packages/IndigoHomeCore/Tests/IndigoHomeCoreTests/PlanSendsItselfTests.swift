#if os(macOS)
import XCTest
@testable import IndigoHomeCore

/// A plan change that waited goes out by itself once Indigo is back, when nobody else has changed the plan
/// (owner, 12 December 2026), against the plugin's real rules.
@MainActor
final class PlanSendsItselfTests: SharedHouseTestCase {
    /// On both layers, staying open and closed and opened again in between.
    private func onEach(as who: RealPluginRules.Who? = .kid,
                        _ body: (_ layer: String, _ away: () -> Void) async throws -> Void) async throws {
        for layer in [shared, robin] {
            for closed in [false, true] {
                try await tearDown()
                try await setUp()
                me = who
                try await begin(by: who)
                try await body(layer) { if closed { self.relaunch() } else { self.drop() } }
            }
        }
    }

    /// A change made offline, and the edit finished.
    private func changeOffline(_ layer: String, to x: Double = 0.75) async {
        drop()
        edit(layer)
        move(layer, to: x)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(layout.unsentLayers, [layer])
        XCTAssertTrue(saves.isEmpty)
    }

    private func tell(allowed: Bool = true) async {
        layout.sendWaiting(using: indigo, allowed: allowed)
        await settle()
    }

    func testNobodyElseChangedIt() async throws {
        for who in [RealPluginRules.Who.admin, .kid, nil] {
            try await onEach(as: who) { layer, away in
                await changeOffline(layer)
                away()
                let version = try rules.stored(layer).version
                await reconnect()
                XCTAssertEqual(saves.map(\.layer), [layer])
                XCTAssertEqual(saves.map(\.base), [version])
                XCTAssertEqual(saves.map(\.force), [false])
                XCTAssertEqual(try storedLamp(layer), 0.75)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
                XCTAssertNil(layout.conflict)
                XCTAssertFalse(layout.canUndo(in: areaID))
                // Done: nothing more goes out, now or the next time.
                await deliver()
                drop()
                await reconnect()
                XCTAssertEqual(saves.count, 1)
            }
        }
    }

    /// Asked, whoever this is, with nothing sent first.
    func testSomeoneElseChangedIt() async throws {
        for who in [RealPluginRules.Who.owner, .admin, .kid, nil] {
            for keepMine in [true, false] {
                try await onEach(as: who) { layer, away in
                    await changeOffline(layer)
                    away()
                    try someoneSaves(layer, as: who == nil ? nil : .guest, adding("Theirs", to: layer))
                    await reconnect()
                    XCTAssertEqual(layout.conflict?.layer, layer)
                    await tell()
                    XCTAssertTrue(saves.isEmpty)
                    XCTAssertEqual(try storedWords(layer), ["Theirs"])
                    layout.resolveConflict(keepMine: keepMine, using: indigo)
                    await settle()
                    await tell()
                    if !keepMine {
                        XCTAssertTrue(saves.isEmpty)
                        XCTAssertNil(layout.conflict)
                        XCTAssertTrue(layout.unsentLayers.isEmpty)
                    }
                }
            }
        }
    }

    /// The save had got through after all, and only its answer was lost.
    func testOurOwnChangeIsAlreadyThere() async throws {
        try await onEach { layer, away in
            edit(layer)
            line = .answerLost
            move(layer, to: 0.75)
            await settle()
            layout.cancelEditing(using: indigo)
            XCTAssertEqual(layout.unsentLayers, [layer])
            XCTAssertEqual(saves.count, 1)
            away()
            await reconnect()
            XCTAssertEqual(saves.count, 1)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
            XCTAssertNil(layout.conflict)
            XCTAssertEqual(lamp(layer), 0.75)
            // And the next change goes on it without a question.
            edit(layer)
            move(layer, to: 0.875)
            await settle()
            XCTAssertNil(layout.conflict)
            XCTAssertEqual(try storedLamp(layer), 0.875)
        }
    }

    /// The first change had got there, unanswered, and a second was made offline: the second follows it.
    func testAnEarlierOwnChangeIsThere() async throws {
        for layer in [shared, robin] {
            try await tearDown()
            try await setUp()
            try await begin(by: .admin)
            me = .admin
            edit(layer)
            line = .answerLost
            move(layer, to: 0.75)
            await settle()
            drop()
            move(layer, to: 0.875)
            layout.endEditing(using: indigo)
            await settle()
            await reconnect()
            XCTAssertNil(layout.conflict)
            XCTAssertEqual(try storedLamp(layer), 0.875)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
        }
    }

    /// Once for each time the connection comes back; then the band and Send Again stay.
    func testFailingAgain() async throws {
        for failing in [Line.requestLost, .down] {
            try await onEach { layer, away in
                await changeOffline(layer)
                away()
                var tries = 0
                layout.variableSendForTests = { _, _, _ in XCTFail("written around the plugin"); return false }
                for _ in 1...3 {
                    await reconnect(failing)
                    await tell()
                    await tell()
                    tries += failing == .down ? 0 : 1
                    XCTAssertEqual(saves.count, tries)
                    XCTAssertEqual(layout.unsentLayers, [layer])
                    XCTAssertNil(layout.conflict)
                    // The rest of the connection: it only waits.
                    line = .up
                    await tell()
                    hear()
                    await tell()
                    XCTAssertEqual(saves.count, tries)
                    drop()
                }
                line = .up
                hear()
                layout.retryUnsent(using: indigo)           // by hand, any time
                await settle()
                XCTAssertTrue(layout.unsentLayers.isEmpty)
                XCTAssertEqual(try storedLamp(layer), 0.75)
            }
        }
    }

    /// Left by a timeout while connected: not again on that connection, only after the next.
    func testLeftByATimeout() async throws {
        try await onEach { layer, away in
            await reconnect()
            edit(layer)
            line = .requestLost
            move(layer, to: 0.75)
            await settle()
            layout.cancelEditing(using: indigo)
            line = .up
            await tell()
            XCTAssertEqual(saves.count, 1)
            away()
            await reconnect()
            XCTAssertEqual(saves.count, 2)
            XCTAssertEqual(try storedLamp(layer), 0.75)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
        }
    }

    /// Coming back in the middle of an edit, of this layer or another: it waits for the edit to end.
    func testDuringAnEdit() async throws {
        for editing in [shared, robin] {
            try await onEach { layer, away in
                await changeOffline(layer)
                away()
                edit(editing)
                await reconnect()
                await tell()
                XCTAssertTrue(saves.isEmpty)
                XCTAssertFalse(layout.canUndo(in: areaID))
                layout.cancelEditing(using: indigo)
                await tell()
                XCTAssertEqual(saves.count, 1)
                XCTAssertEqual(try storedLamp(layer), 0.75)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
            }
        }
    }

    /// A question about one layer is open: the other waits until it is answered.
    func testDuringAQuestion() async throws {
        try await begin(by: .kid)
        me = .kid
        drop()
        for layer in [shared, robin] {
            edit(layer)
            move(layer, to: 0.75)
            layout.endEditing(using: indigo)
        }
        await settle()
        try someoneSaves(robin, as: .kid, adding("Theirs", to: robin))
        await reconnect()
        XCTAssertEqual(layout.conflict?.layer, robin)
        XCTAssertFalse(saves.contains { $0.layer == robin })
        let before = saves.count
        await tell()
        XCTAssertEqual(saves.count, before)
        layout.resolveConflict(keepMine: false, using: indigo)
        await tell()
        XCTAssertEqual(try storedLamp(shared), 0.75)
        XCTAssertEqual(try storedWords(robin), ["Theirs"])
        XCTAssertTrue(layout.unsentLayers.isEmpty)
    }

    /// Asked because of someone's change, which they undo while the question is open: Indigo holds the copy this
    /// change was made on again. The question goes, and the change sends itself on the same connection.
    func testTheirChangeUndoneWhileAsked() async throws {
        for who in [RealPluginRules.Who.admin, .kid, nil] {
            try await onEach(as: who) { layer, away in
                await changeOffline(layer)
                away()
                let before = try rules.stored(layer).json
                try someoneSaves(layer, as: who == nil ? nil : .guest, adding("Theirs", to: layer))
                await reconnect()
                XCTAssertEqual(layout.conflict?.layer, layer)
                try someoneSaves(layer, as: who == nil ? nil : .guest) { _ in before }
                await deliver()
                XCTAssertNil(layout.conflict)
                XCTAssertEqual(layout.unsentLayers, [layer])
                XCTAssertEqual(lamp(layer), 0.75)
                // An answer tapped just as the question closed does nothing.
                layout.resolveConflict(keepMine: false, using: indigo)
                XCTAssertEqual(lamp(layer), 0.75)
                await tell()
                XCTAssertEqual(saves.count, 1)
                XCTAssertNil(layout.conflict)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
                XCTAssertEqual(try storedLamp(layer), 0.75)
                XCTAssertEqual(try storedWords(layer), [])
                XCTAssertFalse(try rules.clashes(layer).locked)
            }
        }
    }

    /// The same in the middle of an edit, asked by the plugin: Done sends the change.
    func testTheirChangeUndoneWhileAskedInAnEdit() async throws {
        for layer in [shared, robin] {
            try await tearDown()
            try await setUp()
            try await begin(by: nil)
            edit(layer)
            let before = try rules.stored(layer).json
            try someoneSaves(layer, as: nil, adding("Theirs", to: layer))
            move(layer, to: 0.75)
            await settle()
            XCTAssertEqual(layout.conflict?.layer, layer)
            await deliver()
            try someoneSaves(layer, as: nil) { _ in before }
            await deliver()
            XCTAssertNil(layout.conflict)
            XCTAssertEqual(layout.unsentLayers, [layer])
            layout.endEditing(using: indigo)
            await settle()
            XCTAssertNil(layout.conflict)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
            XCTAssertEqual(try storedLamp(layer), 0.75)
            XCTAssertEqual(try storedWords(layer), [])
        }
    }

    /// Marked by an older build, which kept no base: asked, as it always was.
    func testAMarkWithNoBase() async throws {
        for layer in [shared, robin] {
            try await tearDown()
            try await setUp()
            try await begin(by: .kid)
            me = .kid
            await changeOffline(layer)
            UserDefaults.standard.removeObject(forKey: "layoutUnsentBases")
            relaunch()
            await reconnect()
            XCTAssertTrue(saves.isEmpty)
            XCTAssertEqual(layout.conflict?.layer, layer)
        }
    }

    /// Not where plan editing isn't allowed here any more; it goes when it is again.
    func testNotAllowed() async throws {
        try await onEach { layer, away in
            await changeOffline(layer)
            away()
            await reconnect(allowed: false)
            XCTAssertTrue(saves.isEmpty)
            XCTAssertEqual(layout.unsentLayers, [layer])
            await tell()
            XCTAssertEqual(saves.count, 1)
        }
    }

    /// Variables left from the connection before say nothing about what Indigo holds now.
    func testNotBeforeIndigosListIsRead() async throws {
        try await begin(by: .kid)
        me = .kid
        await changeOffline(shared)
        line = .up
        indigo.setForTests(.connected(.local))
        await tell()
        XCTAssertTrue(saves.isEmpty)
        await reconnect()
        XCTAssertEqual(saves.count, 1)
    }

    /// Reset This Device's Connection: the old house's change and its base are gone.
    func testNotAfterReset() async throws {
        try await begin(by: .kid)
        me = .kid
        await changeOffline(shared)
        layout.forgetHouse()
        await reconnect()
        await tell()
        XCTAssertTrue(saves.isEmpty)
        XCTAssertNil((UserDefaults.standard.dictionary(forKey: "layoutUnsentBases") ?? [:]).first)
        relaunch()
        await reconnect()
        XCTAssertTrue(saves.isEmpty)
    }

    /// Another house's server, with another plan or none: never sent there by itself.
    func testNotToAHouseWithoutThePlan() async throws {
        try await begin(by: .kid)
        me = .kid
        await changeOffline(shared)
        indigo.setForTests(.connected(.local), variables: [
            variable(1, "isDaylight", "true"), variable(2, "indigo_home_changes", "{\"plugin\": \"0.20.4\", \"versions\": {}}")])
        line = .up
        await tell()
        XCTAssertTrue(saves.isEmpty)
        XCTAssertEqual(layout.unsentLayers, [shared])
    }

    /// Keep Mine was answered and then didn't get through. Closed and opened: what it was chosen over isn't
    /// what the change was made on, so it is asked again and not sent as an ordinary change.
    func testAnInterruptedKeepMine() async throws {
        for layer in [shared, robin] {
            try await tearDown()
            try await setUp()
            try await begin(by: .owner)
            me = .admin
            await changeOffline(layer)
            try someoneSaves(layer, as: .owner, adding("Theirs", to: layer))
            await reconnect()
            drop()
            layout.resolveConflict(keepMine: true, using: indigo)
            await settle()
            XCTAssertEqual(layout.unsentLayers, [layer])
            // The same connection of the app: the Owner's still outranks it.
            relaunch()
            await reconnect()
            XCTAssertTrue(saves.isEmpty)
            XCTAssertEqual(layout.conflict?.layer, layer)
            layout.resolveConflict(keepMine: true, using: indigo)
            await settle()
            XCTAssertNotNil(layout.keptNotice)
            XCTAssertEqual(try storedWords(layer), ["Theirs"])
        }
    }

    /// The same without closing the app: it goes out, and the plugin's rank rule still decides.
    func testAnInterruptedKeepMineStillGoesByRank() async throws {
        for layer in [shared, robin] {
            try await tearDown()
            try await setUp()
            try await begin(by: .owner)
            me = .admin
            await changeOffline(layer)
            try someoneSaves(layer, as: .owner, adding("Theirs", to: layer))
            await reconnect()
            drop()
            layout.resolveConflict(keepMine: true, using: indigo)
            await settle()
            await reconnect()
            XCTAssertEqual(try storedWords(layer), ["Theirs"])
            XCTAssertNotNil(layout.keptNotice)
        }
    }

    /// Without the plugin it goes into the variable, as a change made by hand does.
    func testWithoutThePlugin() async throws {
        try await begin(by: nil)
        var written: [String] = []
        let old = try rules.stored(shared).json
        func list() { indigo.setForTests(.connected(.local), variables: [variable(1, "isDaylight", "true"), variable(3, shared, old)]) }
        list()
        layout.applyRemote(old, indigo: indigo)
        await changeOffline(shared)
        layout.variableSendForTests = { _, json, _ in written.append(json); return true }
        list()
        await tell()
        await tell()
        XCTAssertEqual(written.count, 1)
        XCTAssertTrue(saves.isEmpty)
        indigo.setForTests(.connected(.local), variables: [variable(1, "isDaylight", "true"), variable(3, shared, written[0])])
        layout.applyRemote(written[0], indigo: indigo)
        await tell()
        XCTAssertTrue(layout.unsentLayers.isEmpty)
        XCTAssertEqual(written.count, 1)
    }

    /// Nothing of it in the demo house.
    func testNotInTheDemoHouse() async throws {
        try await begin(by: .kid)
        await changeOffline(shared)
        let demo = LayoutStore(demo: true)
        demo.sendWaiting(using: indigo, allowed: true)
        XCTAssertTrue(demo.unsentLayers.isEmpty)
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "layoutUnsentLayers"), [shared])
    }
}
#endif
