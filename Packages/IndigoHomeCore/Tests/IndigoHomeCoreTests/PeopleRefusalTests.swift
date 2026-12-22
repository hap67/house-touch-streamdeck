import XCTest
@testable import IndigoHomeCore

/// Only the plugin's wrong-PIN answer (it carries `triesLeft`) counts as a wrong PIN, so a PIN kept for
/// Face ID is forgotten for that alone, not for "PIN missing" or "No admin PIN has been set yet" (R3 re-scrub).
final class PeopleRefusalTests: XCTestCase {
    func testOnlyTheWrongPINAnswerIsAWrongPIN() {
        guard case .wrongPIN(let text) = CompanionPlugin.forbidden(["triesLeft": 3], message: "That PIN isn't right.") else {
            return XCTFail("a wrong PIN")
        }
        XCTAssertEqual(text, "That PIN isn't right. 3 tries left.")
        guard case .refused = CompanionPlugin.forbidden(["pinMissing": true], message: "The PIN for Robin is missing.") else {
            return XCTFail("PIN missing isn't a wrong PIN")
        }
        guard case .refused = CompanionPlugin.forbidden([:], message: "No admin PIN has been set yet.") else {
            return XCTFail("no admin PIN isn't a wrong PIN")
        }
        guard case .locked = CompanionPlugin.forbidden(["locked": true, "triesLeft": 0], message: "Locked.") else {
            return XCTFail("locked")
        }
    }
}
