import XCTest
@testable import IndigoHomeCore

/// A stylized plan's manifest names the files to download; only plain names that land directly inside
/// the download folder are accepted (security review, 18 November 2026).
final class StylizedNameTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/tmp/stylized/ABC.download", isDirectory: true)

    func testPluginNamesAccepted() {
        for name in ["day.jpg", "night.jpg", "lit.jpg", "tilt-day.jpg", "light-3.png", "light-3-tilt.png", "a_b.PNG"] {
            XCTAssertTrue(StylizedPlanLoader.isSafeFileName(name), name)
            XCTAssertEqual(StylizedPlanLoader.destination(for: name, in: folder)?.lastPathComponent, name)
            XCTAssertEqual(StylizedPlanLoader.destination(for: name, in: folder)?.deletingLastPathComponent().path,
                           folder.standardizedFileURL.path)
        }
    }

    func testUnsafeNamesRefused() {
        let bad = ["", ".", "..", "../day.jpg", "../../Library/Preferences/x.plist", "/etc/passwd", "a/b.png",
                   "day.jpg/", "a\\b.png", "day .jpg", "d\u{00E9}j\u{00E0}.png", "x\u{0000}.png", "~/a.png",
                   String(repeating: "a", count: 129)]
        for name in bad {
            XCTAssertFalse(StylizedPlanLoader.isSafeFileName(name) && StylizedPlanLoader.destination(for: name, in: folder) != nil,
                           "accepted \(name.debugDescription)")
            XCTAssertNil(StylizedPlanLoader.destination(for: name, in: folder), name.debugDescription)
        }
        XCTAssertTrue(StylizedPlanLoader.isSafeFileName(String(repeating: "a", count: 128)))
    }

    func testOwnFilesRefused() {
        XCTAssertNil(StylizedPlanLoader.destination(for: "manifest.json", in: folder))
        XCTAssertNil(StylizedPlanLoader.destination(for: "version", in: folder))
        XCTAssertNil(StylizedPlanLoader.destination(for: "Version", in: folder))
    }
}
