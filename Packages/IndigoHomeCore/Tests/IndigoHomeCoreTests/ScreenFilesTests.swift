import XCTest
@testable import IndigoHomeCore

/// Dashboard files on the device: a damaged file is skipped when reading, left on disk, and named by
/// `damaged()` so sharing can fetch the Indigo Mac's copy over it.
final class ScreenFilesTests: XCTestCase {
    private var files: LocalScreenFiles!

    override func setUp() {
        files = LocalScreenFiles(folderName: "ScreenFilesTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: files.folder)
    }

    func testDamagedFileIsSkippedAndNamed() throws {
        let good = ScreenDocument(name: "Kitchen")
        try files.save(good)
        let broken = UUID()
        try Data("{ not json".utf8).write(to: files.folder.appendingPathComponent("\(broken.uuidString).json"))

        XCTAssertEqual(files.loadAll().map(\.id), [good.id])
        XCTAssertEqual(files.damaged(), [broken])
        // Left alone on disk, never deleted.
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.folder.appendingPathComponent("\(broken.uuidString).json").path))
    }

    func testNothingDamaged() throws {
        try files.save(ScreenDocument(name: "Porch"))
        try files.saveOrder([])
        XCTAssertEqual(files.damaged(), [])
    }
}
