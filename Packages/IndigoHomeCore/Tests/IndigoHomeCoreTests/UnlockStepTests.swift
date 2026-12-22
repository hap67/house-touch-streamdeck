import XCTest
@testable import IndigoHomeCore

/// A PIN sheet closes once its PIN is accepted, before the unlock changes anything that could take away the view that
/// showed it (owner, build 88, 17 December 2026: the Mac's sheet stayed open after Touch ID, with a dead Cancel).
@MainActor
final class UnlockStepTests: XCTestCase {
    private func demo() -> ProfileStore { AppSession(settings: ServerSettings(), demo: true).profiles }

    func testTheAdminSessionBeginsAfterTheStep() async throws {
        let profiles = demo()
        var seen: [Bool] = []
        try await profiles.adminUnlock(pin: "1234", before: { seen.append(profiles.isAdmin) })
        XCTAssertEqual(seen, [false])
        XCTAssertTrue(profiles.isAdmin)
    }

    func testAWrongPINNeverTakesTheStep() async {
        let profiles = demo()
        var steps = 0
        do {
            try await profiles.adminUnlock(pin: "9999", before: { steps += 1 })
            XCTFail("a wrong PIN unlocked")
        } catch {}
        XCTAssertEqual(steps, 0)
        XCTAssertFalse(profiles.isAdmin)
    }

    func testCreatingTheAdminPINTakesTheStepOnceBeforeAnythingChanges() async throws {
        let profiles = demo()
        try await profiles.adminUnlock(pin: "1234")
        profiles.endAdminSession()
        var seen: [Bool] = []
        try await profiles.createAdminPIN("135791", before: { seen.append(profiles.isAdmin) })
        XCTAssertEqual(seen, [false])
        XCTAssertTrue(profiles.isAdmin)
    }

    func testAProfileIsSwitchedToAfterTheStep() async throws {
        let profiles = demo()
        let target = try XCTUnwrap(profiles.profiles.first { $0.id != profiles.activeID })
        var seen: [UUID?] = []
        try await profiles.unlockProfile(target.id, pin: "2468", before: { seen.append(profiles.activeID) })
        XCTAssertEqual(seen.count, 1)
        XCTAssertNotEqual(seen.first ?? nil, target.id)
        XCTAssertEqual(profiles.activeID, target.id)
    }
}
