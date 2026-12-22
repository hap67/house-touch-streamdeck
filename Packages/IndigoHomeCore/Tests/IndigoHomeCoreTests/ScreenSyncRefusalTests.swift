import XCTest
@testable import IndigoHomeCore

/// A dashboard the plugin refused for good is not tried again by itself, so it no longer stops every
/// other dashboard being shared (scrub D1): it waits for a change made here or for the plugin's copy to move.
final class ScreenSyncRefusalTests: XCTestCase {
    func testRefusedDashboardWaitsUntilTheirVersionMoves() {
        XCTAssertTrue(ScreenSync.mayTry(nil, theirs: 0))
        var gate = ShareGate()
        XCTAssertFalse(gate.refused("This profile may not change dashboards.", theirs: 3))
        // Not tried again while the plugin's copy stays where it was.
        XCTAssertFalse(ScreenSync.mayTry(gate, theirs: 3))
        XCTAssertFalse(ScreenSync.mayTry(gate, theirs: 0))
        // Another device saved it: tried once more.
        XCTAssertTrue(ScreenSync.mayTry(gate, theirs: 4))
    }

    /// A repeated refusal never takes in the other device's copy or brings back a deleted dashboard: the
    /// dashboard just stays gated, from the plugin's newer version (scrub D1, second review).
    func testRepeatedRefusalStaysGated() {
        let message = "This profile may not change dashboards."
        let first = ScreenSync.gate(after: nil, message: message, theirs: 3)
        XCTAssertTrue(first.isRefused)
        XCTAssertFalse(ScreenSync.mayTry(first, theirs: 3))
        XCTAssertTrue(ScreenSync.mayTry(first, theirs: 4))
        let second = ScreenSync.gate(after: first, message: message, theirs: 4)
        XCTAssertTrue(second.isRefused)
        XCTAssertEqual(second.refusedAtVersion, 4)
        XCTAssertFalse(ScreenSync.mayTry(second, theirs: 4))
        XCTAssertTrue(ScreenSync.mayTry(second, theirs: 5))
        let third = ScreenSync.gate(after: second, message: message, theirs: 5)
        XCTAssertTrue(third.isRefused)
        XCTAssertFalse(ScreenSync.mayTry(third, theirs: 5))
    }

    /// Every final refusal but a 401 closes that dashboard's gate; a 401 "PIN needed" clears up once someone
    /// unlocks, so it is skipped ungated and retried; neither ends the pass. Only an unreachable plugin
    /// ends it (R3 and R4 re-scrubs).
    func testOneDashboardsRefusalNeverEndsThePass() {
        typealias E = CompanionPlugin.PluginError
        XCTAssertEqual(ScreenSync.refusalStep(E.refused(status: 403, message: "This profile may not change dashboards.")), .closeGate)
        XCTAssertEqual(ScreenSync.refusalStep(E.refused(status: 413, message: "The document is larger than 1 MB.")), .closeGate)
        XCTAssertEqual(ScreenSync.refusalStep(E.refused(status: 400, message: "Bad request.")), .closeGate)
        XCTAssertEqual(ScreenSync.refusalStep(E.refused(status: 401, message: "Type this profile's PIN.")), .skip)
        XCTAssertEqual(ScreenSync.refusalStep(E.server("Indigo refused the API key.")), .endPass)
        XCTAssertEqual(ScreenSync.refusalStep(E.notConnected), .endPass)
        XCTAssertEqual(ScreenSync.refusalStep(URLError(.timedOut)), .endPass)
    }

    /// What shows again after a clean pass is the explanation of a dashboard still refused, not the last
    /// refusal said, which may belong to one shared since (R4 re-scrub).
    func testShownRefusalIsOneStillRefused() {
        let refusedA = ScreenSync.gate(after: nil, message: "Not allowed", theirs: 1)
        var sharedB = ScreenSync.gate(after: nil, message: "Not allowed", theirs: 1)
        sharedB.clear()
        let texts = ["A": "A was refused", "B": "B was refused"]
        XCTAssertEqual(ScreenSync.stillRefusedText(gates: ["A": refusedA, "B": sharedB], texts: texts), "A was refused")
        XCTAssertEqual(ScreenSync.stillRefusedText(gates: ["A": refusedA], texts: texts), "A was refused")
        XCTAssertNil(ScreenSync.stillRefusedText(gates: ["B": sharedB], texts: texts))
        XCTAssertNil(ScreenSync.stillRefusedText(gates: [:], texts: texts))
    }

    func testRefusedTextSaysWhatHappened() {
        let change = ScreenSync.refusedText("Not allowed", what: "the dashboard \u{201C}Porch\u{201D}", deleting: false)
        XCTAssertTrue(change.contains("this change to the dashboard \u{201C}Porch\u{201D}: Not allowed. It is kept"))
        let gone = ScreenSync.refusedText("Not allowed.", what: "a dashboard", deleting: true)
        XCTAssertTrue(gone.contains("deleting a dashboard: Not allowed. It is deleted on this device only."))
    }
}
