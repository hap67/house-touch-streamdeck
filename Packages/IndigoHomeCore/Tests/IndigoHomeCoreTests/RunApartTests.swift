import XCTest
import RunApart
@testable import IndigoHomeCore

/// Every run of these tests has its own settings and files (`RunApart`), so two runs at the same time, or
/// another project's, can't change each other's, and the person's own are never touched.
final class RunApartTests: XCTestCase {
    private let key = "runApart-\(UUID().uuidString)"

    /// What the shared store of the test tool holds for `key`, asked past UserDefaults.
    private func shared(_ domain: String) -> Any? {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    func testSettingsAreThisRunsOwn() throws {
        let tool = try XCTUnwrap(Bundle.main.bundleIdentifier)
        UserDefaults.standard.set("here", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertTrue(UserDefaults.standard.synchronize())
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "here")
        XCTAssertNil(shared(tool), "written to the store every run shares")
        XCTAssertNil(shared(kCFPreferencesCurrentApplication as String))
        XCTAssertEqual(UserDefaults(suiteName: RunApartHome() + "/Settings/standard")?.string(forKey: key), "here")
    }

    func testNamedSettingsAreThisRunsOwn() throws {
        let name = "run-apart-tests"
        let named = try XCTUnwrap(UserDefaults(suiteName: name))
        named.set("here", forKey: key)
        named.synchronize()
        XCTAssertNil(shared(name))
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        XCTAssertEqual(UserDefaults(suiteName: name)?.string(forKey: key), "here")
        named.removePersistentDomain(forName: name)
        XCTAssertNil(named.object(forKey: key), "removing it by its name works as usual")
    }

    func testFilesAreThisRunsOwn() {
        let home = URL(filePath: RunApartHome()).resolvingSymlinksInPath().path + "/"
        let folders = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            + FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            + [URL.applicationSupportDirectory, LocalScreenFiles().folder]
        for folder in folders {
            XCTAssertTrue(folder.resolvingSymlinksInPath().path.hasPrefix(home), folder.path)
        }
    }
}
