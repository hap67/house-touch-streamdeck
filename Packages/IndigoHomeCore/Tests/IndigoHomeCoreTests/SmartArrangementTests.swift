import XCTest
@testable import IndigoHomeCore

final class SmartArrangementTests: XCTestCase {
    private func device(_ id: Int, _ name: String, folder: Int) -> IndigoDevice {
        IndigoDevice(raw: .object(["id": .number(Double(id)), "name": .string(name), "folderId": .number(Double(folder))]))
    }

    private lazy var devices = [device(1, "Porch Sensor", folder: 20), device(2, "Bedroom Shade", folder: 10),
                                device(3, "Attic Sensor", folder: 20)]

    func testByNameByFolderAndOwnOrder() {
        XCTAssertEqual(SmartArrangement().arrange(devices, folderRank: { $0 }).map(\.id), [3, 2, 1])
        // Folder 20 ranked first; by name within it.
        let rank: (Int) -> Int = { $0 == 20 ? 0 : 1 }
        XCTAssertEqual(SmartArrangement(sort: .folder).arrange(devices, folderRank: rank).map(\.id), [3, 1, 2])
        // My own order: saved ones first (a missing id is skipped), then the rest by name.
        XCTAssertEqual(SmartArrangement(sort: .custom, order: [1, 99]).arrange(devices, folderRank: rank).map(\.id), [1, 3, 2])
    }

    func testItSurvivesInAProfileLayout() throws {
        var layout = ProfileLayout()
        layout.smartArrangements = ["batteries": SmartArrangement(sort: .custom, order: [3, 1])]
        let back = try JSONDecoder().decode(ProfileLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(back.smartArrangements, layout.smartArrangements)
        XCTAssertTrue(back.extra.isEmpty)
    }
}
