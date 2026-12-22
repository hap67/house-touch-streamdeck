import XCTest
@testable import IndigoHomeCore

/// The app and the plugin's floorplan finder mean the same by "a plan the app accepts": the finder checks what it answers
/// with its own copy of the rules (`plan_rules.py`), and both run these cases.
final class DrawnPlanCasesTests: XCTestCase {
    private struct Cases: Decodable {
        struct Case: Decodable {
            let name: String
            let ok: Bool
            let plan: JSONValue
        }
        let cases: [Case]
    }

    func testTheCasesThePluginsTestsRunToo() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Server/tests/drawn_plan_cases.json").standardizedFileURL
        let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url)).cases
        XCTAssertGreaterThan(cases.count, 25)
        for each in cases { XCTAssertEqual((try? DrawnPlanFile.read(each.plan)) != nil, each.ok, each.name) }
    }
}
