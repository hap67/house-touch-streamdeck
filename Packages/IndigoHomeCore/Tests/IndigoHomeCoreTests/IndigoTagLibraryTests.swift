import XCTest
@testable import IndigoHomeCore

@MainActor
final class IndigoTagLibraryTests: XCTestCase {
    func testDeletingAndRenamingAnIndigoTagInTheDemoHouse() async throws {
        let indigo = IndigoStore(settings: ServerSettings())
        DemoHouse.load(into: indigo)
        let name = try XCTUnwrap(indigo.tagLibrary?.keys.sorted().first)
        let carriers = indigo.devices.values.filter { $0.indigoTags.contains(name) }.count
        try await indigo.deleteIndigoTag(name)
        XCTAssertNil(indigo.tagLibrary?[name])
        XCTAssertEqual(indigo.devices.values.filter { $0.indigoTags.contains(name) }.count, 0, "was on \(carriers)")
        let other = try XCTUnwrap(indigo.tagLibrary?.keys.sorted().first)
        try await indigo.updateIndigoTag(other, newName: "renamed-tag", newColor: nil)
        XCTAssertNotNil(indigo.tagLibrary?["renamed-tag"])
        XCTAssertNil(indigo.tagLibrary?[other])
    }
}
