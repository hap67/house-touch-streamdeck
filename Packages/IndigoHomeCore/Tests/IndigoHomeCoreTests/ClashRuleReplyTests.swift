import XCTest
@testable import IndigoHomeCore

/// The plugin's clash rule (plugin 0.16.0): a refused save marked "decided" is kept, not offered as Keep Mine.
final class ClashRuleReplyTests: XCTestCase {
    func testDecidedReplyIsKept() {
        let kept = CompanionPlugin.SaveResult.from(saved: false, version: 7, json: "{}", decided: true,
                                                   reason: "\u{201C}Robin\u{201D} saved this first")
        guard case .kept(let version, let json, let reason) = kept else { return XCTFail("not kept") }
        XCTAssertEqual(version, 7)
        XCTAssertEqual(json, "{}")
        XCTAssertTrue(reason.contains("Robin"))
    }

    func testOlderPluginsReplyIsTheOldQuestion() {
        guard case .conflict(7, "{}") = CompanionPlugin.SaveResult.from(saved: false, version: 7, json: "{}",
                                                                       decided: nil, reason: nil) else {
            return XCTFail("not a conflict")
        }
        guard case .saved(8) = CompanionPlugin.SaveResult.from(saved: true, version: 8, json: nil, decided: nil,
                                                               reason: nil) else { return XCTFail("not saved") }
    }

    func testDecidedWithoutWordsStillSaysWhy() {
        guard case .kept(_, _, let reason) = CompanionPlugin.SaveResult.from(saved: false, version: 1, json: nil,
                                                                            decided: true, reason: nil) else {
            return XCTFail("not kept")
        }
        XCTAssertFalse(reason.isEmpty)
    }
}
