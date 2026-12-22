import XCTest
@testable import IndigoHomeCore

/// The icon library, which the apps and the Stream Deck plugin share.
final class IconLibraryTests: XCTestCase {
    /// The app's own symbols are offered without looking for them, so each has to be in the app's asset catalog.
    func testTheAppsOwnSymbolsAreInTheCatalog() {
        let catalog = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../IndigoHome/Assets.xcassets")
        let own = IconLibrary.groups.flatMap(\.icons).filter { IconLibrary.isCustom($0.name) }
        XCTAssertEqual(own.count, 10)
        for name in own.flatMap({ [$0.name, $0.active] }) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: catalog.appending(path: "\(name).symbolset/\(name).svg").path), name)
        }
    }

    func testTheShapeFollowsTheState() {
        XCTAssertEqual(IconLibrary.shape("ih.light.can", active: true), "ih.light.can.lit")
        XCTAssertEqual(IconLibrary.shape("ih.light.can", active: false), "ih.light.can")
        XCTAssertEqual(IconLibrary.shape("lightbulb", active: true), "lightbulb.fill")
        XCTAssertEqual(IconLibrary.shape("curtains.closed", active: true), "curtains.open")
        XCTAssertEqual(IconLibrary.shape("calendar", active: true), "calendar", "one shape")
        XCTAssertTrue(IconLibrary.contains("curtains.closed"))
        XCTAssertEqual(IconLibrary.shape("ih.light.shelf", active: true), "ih.light.shelf.lit", "cabinet and shelf lights")
        XCTAssertFalse(IconLibrary.contains("curtains.open"), "only the stored name")
        XCTAssertFalse(IconLibrary.contains("no.such.icon"))
    }

    func testTheGroupsAreWhatTheAppAlwaysHad() {
        XCTAssertEqual(IconLibrary.groups.map(\.name), ["House Touch", "Lights", "Power", "Climate", "Shades and doors", "Security", "Audio and video", "Folders", "Weather", "General"])
        let names = IconLibrary.groups.flatMap(\.icons).map(\.name)
        XCTAssertGreaterThan(names.count, 200)
        XCTAssertTrue(IconLibrary.groups.flatMap(\.icons).filter { $0.searchWords.contains("panic") }.count >= 6)
    }
}
