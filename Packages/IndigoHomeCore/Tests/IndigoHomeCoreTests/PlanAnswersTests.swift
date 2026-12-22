#if os(macOS)
import XCTest
@testable import IndigoHomeCore

/// Keep Mine and Use Theirs against the plugin's real rules, on the shared plan and on someone's own items.
@MainActor
final class PlanAnswersTests: SharedHouseTestCase {
    /// Fresh house for each of the two layers.
    private func onEachLayer(_ body: (String) async throws -> Void) async throws {
        for layer in [shared, robin] {
            try await tearDown()
            try await setUp()
            try await body(layer)
        }
    }

    /// Asked because someone else saved first (a house without Profiles, where the app asks).
    private func ask(_ layer: String) async throws {
        try await begin(by: nil)
        edit(layer)
        try someoneSaves(layer, as: nil, adding("First", to: layer))
        move(layer, to: 0.75)
        await settle()
        XCTAssertEqual(layout.conflict?.layer, layer)
        XCTAssertTrue(layout.conflict?.theirs.contains("First") ?? false)
    }

    // MARK: Keep Mine

    func testKeepMineWithNobodyElseSaving() async throws {
        try await onEachLayer { layer in
            try await ask(layer)
            layout.resolveConflict(keepMine: true, using: indigo)
            await settle()
            XCTAssertNil(layout.conflict)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
            XCTAssertEqual(try storedLamp(layer), 0.75)
            XCTAssertEqual(try storedWords(layer), [])
        }
    }

    /// They saved again while the question was open: that save was never seen, so it is asked about.
    func testKeepMineNeverReplacesASaveNotSeen() async throws {
        for delivered in [false, true] {
            try await onEachLayer { layer in
                try await ask(layer)
                try someoneSaves(layer, as: nil, adding("Second", to: layer))
                if delivered { await deliver() }
                layout.resolveConflict(keepMine: true, using: indigo)
                await settle()
                XCTAssertEqual(try storedWords(layer), ["First", "Second"], "\(layer)")
                XCTAssertTrue(layout.conflict?.theirs.contains("Second") ?? false)
                XCTAssertEqual(lamp(layer), 0.75)
                // Seen now, and answered again: mine.
                layout.resolveConflict(keepMine: true, using: indigo)
                await settle()
                XCTAssertNil(layout.conflict)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
                XCTAssertEqual(try storedLamp(layer), 0.75)
                XCTAssertEqual(try storedWords(layer), [])
                XCTAssertTrue(saves.allSatisfy { !$0.force })
            }
        }
    }

    /// The question the app asks by itself (an edit made offline): the plugin hasn't judged it yet, so Keep Mine
    /// is judged as the clash it is: between equals the first to answer wins, and an admin's or the Owner's
    /// change isn't replaced by someone below them (owner, 26 November 2026).
    private func askByItself(_ layer: String, me: RealPluginRules.Who, them: RealPluginRules.Who) async throws {
        self.me = me
        try await begin(by: them)
        line = .down
        edit(layer)
        move(layer, to: 0.75)
        layout.endEditing(using: indigo)
        await settle()
        XCTAssertEqual(layout.unsentLayers, [layer])
        try someoneSaves(layer, as: them, adding("First", to: layer))
        line = .up
        await deliver()
        XCTAssertEqual(layout.conflict?.layer, layer)
        XCTAssertTrue(saves.isEmpty)
    }

    func testKeepMineAfterTheAppsOwnQuestionKeepsTheRankRule() async throws {
        for (me, them) in [(RealPluginRules.Who.kid, RealPluginRules.Who.guest), (.kid, .admin), (.admin, .owner)] {
            try await onEachLayer { layer in
                try await askByItself(layer, me: me, them: them)
                layout.resolveConflict(keepMine: true, using: indigo)
                await settle()
                XCTAssertEqual(try storedWords(layer), ["First"])
                XCTAssertNotNil(layout.keptNotice)
                XCTAssertEqual(lamp(layer), layer == shared ? 0.25 : 0.5)
                XCTAssertTrue(layout.unsentLayers.isEmpty)
            }
        }
    }

    func testKeepMineAfterTheAppsOwnQuestionByAnAdmin() async throws {
        for again in [false, true] {
            try await onEachLayer { layer in
                try await askByItself(layer, me: .admin, them: .kid)
                if again {
                    // Saved again while the question was open, and arrived: the question is about that one now.
                    try someoneSaves(layer, as: .kid, adding("Second", to: layer))
                    await deliver()
                    XCTAssertTrue(layout.conflict?.theirs.contains("Second") ?? false)
                }
                layout.resolveConflict(keepMine: true, using: indigo)
                await settle()
                XCTAssertNil(layout.conflict)
                XCTAssertEqual(try storedLamp(layer), 0.75)
                XCTAssertEqual(try storedWords(layer), [])
                XCTAssertFalse(try rules.clashes(layer).locked)
            }
        }
    }

    // MARK: Use Theirs

    /// Two quick changes, the second still on its way when the question about the first is answered Use Theirs.
    func testUseTheirsDropsAChangeStillOnItsWay() async throws {
        try await onEachLayer { layer in
            try await begin(by: nil)
            edit(layer)
            try someoneSaves(layer, as: nil, adding("First", to: layer))
            holdAnswers = true
            move(layer, to: 0.75)
            move(layer, to: 0.875)
            await settle()
            await releaseOne()
            XCTAssertEqual(saves.count, 2)
            XCTAssertNotNil(layout.conflict)
            layout.resolveConflict(keepMine: false, using: indigo)
            await release()
            XCTAssertEqual(saves.count, 2)
            XCTAssertNil(layout.conflict)
            XCTAssertTrue(layout.unsentLayers.isEmpty)
            let before = layer == shared ? 0.25 : 0.5
            XCTAssertEqual(lamp(layer), before)
            XCTAssertEqual(try storedLamp(layer), before)
            XCTAssertEqual(try storedWords(layer), ["First"])
            // The next change goes out on their copy, with no question.
            move(layer, to: 0.625)
            await settle()
            XCTAssertNil(layout.conflict)
            XCTAssertEqual(try storedLamp(layer), 0.625)
            XCTAssertEqual(try storedWords(layer), ["First"])
        }
    }

    /// Someone saved again before the dropped change was refused: the number in that answer belongs to a copy
    /// not seen here, so the next change must not go out on it.
    func testUseTheirsThenANewChangeNeverReplacesASaveNotSeen() async throws {
        try await onEachLayer { layer in
            try await begin(by: nil)
            edit(layer)
            try someoneSaves(layer, as: nil, adding("First", to: layer))
            holdAnswers = true
            move(layer, to: 0.75)
            await settle()
            move(layer, to: 0.875)
            try someoneSaves(layer, as: nil, adding("Second", to: layer))
            await releaseOne()
            XCTAssertTrue(layout.conflict?.theirs.contains("First") ?? false)
            layout.resolveConflict(keepMine: false, using: indigo)
            move(layer, to: 0.625)
            await release()
            XCTAssertEqual(try storedWords(layer), ["First", "Second"])
            XCTAssertTrue(layout.conflict?.theirs.contains("Second") ?? false)
        }
    }

    /// Keep Mine to the first question, Use Theirs to the next: the device and Indigo show the same plan.
    func testKeepMineThenUseTheirsEndsWithTheirs() async throws {
        try await onEachLayer { layer in
            try await ask(layer)
            try someoneSaves(layer, as: nil, adding("Second", to: layer))
            layout.resolveConflict(keepMine: true, using: indigo)
            move(layer, to: 0.875)
            await settle()
            XCTAssertTrue(layout.conflict?.theirs.contains("Second") ?? false)
            layout.resolveConflict(keepMine: false, using: indigo)
            await settle()
            XCTAssertEqual(lamp(layer), try storedLamp(layer))
            XCTAssertEqual(try storedWords(layer), ["First", "Second"])
            await deliver()
            XCTAssertEqual(lamp(layer), try storedLamp(layer))
        }
    }
}
#endif
