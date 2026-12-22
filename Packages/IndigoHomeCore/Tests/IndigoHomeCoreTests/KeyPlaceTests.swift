import XCTest
@testable import IndigoHomeCore

/// What the Stream Deck plugin needs of Core: an API key kept somewhere else than the app's, and which lists are fresh.
@MainActor
final class KeyPlaceTests: XCTestCase {
    private static let names = ["localHost", "reflectorName", "apiKeyBinding"]

    override func setUp() async throws { for name in Self.names { UserDefaults.standard.removeObject(forKey: name) } }
    override func tearDown() async throws { for name in Self.names { UserDefaults.standard.removeObject(forKey: name) } }

    func testTheKeyGoesToItsOwnPlaceAndComesBackFromThere() {
        var kept: String?
        var saves = 0
        let place = APIKeyPlace(read: { kept }, save: { kept = $0.isEmpty ? nil : $0; saves += 1; return errSecSuccess }, isReadable: { true })
        let first = ServerSettings(keyPlace: place)
        XCTAssertEqual(first.apiKey, "")
        XCTAssertNil(first.commitConnection(host: "indigo.example", reflector: "", apiKey: "made-up"))
        XCTAssertEqual(kept, "made-up")
        XCTAssertEqual(saves, 1)
        let second = ServerSettings(keyPlace: place)
        XCTAssertEqual(second.apiKey, "made-up")
        XCTAssertNotNil(second.keyGrant)
        second.resetConnection()
        XCTAssertNil(kept)
    }

    func testAKeyThatCantBeSavedSaysSo() {
        let settings = ServerSettings(keyPlace: APIKeyPlace(read: { nil }, save: { _ in errSecAuthFailed }, isReadable: { true }))
        settings.commitConnection(host: "indigo.example", reflector: "", apiKey: "made-up")
        XCTAssertNotNil(settings.keychainProblem)
    }

    func testListsAreFreshOnlyOnTheConnectionTheyCameOver() async {
        let store = IndigoStore(settings: ServerSettings(keyPlace: APIKeyPlace(read: { nil }, save: { _ in errSecSuccess }, isReadable: { true })))
        XCTAssertFalse(store.isFresh(.device))
        store.setForTests(.connected(.local), variables: [])
        XCTAssertTrue(store.isFresh(.device) && store.isFresh(.variable) && store.isFresh(.action))
        store.setForTests(.offline("lost"))
        XCTAssertFalse(store.isFresh(.device))
        store.setForTests(.connected(.local))
        XCTAssertFalse(store.isFresh(.device), "connected again, but nothing read yet")
        let answering = await store.isAnswering(.device, within: 0.1)
        XCTAssertFalse(answering, "no connection open, so nothing answers")
    }

    func testALockedKeychainIsNotTheSameAsNoKey() {
        var locked = false
        var kept: String?
        let place = APIKeyPlace(read: { locked ? nil : kept }, save: { kept = $0.isEmpty ? nil : $0; return errSecSuccess }, isReadable: { !locked })
        XCTAssertNil(ServerSettings(keyPlace: place).commitConnection(host: "indigo.example", reflector: "", apiKey: "made-up"))
        locked = true
        let settings = ServerSettings(keyPlace: place)
        XCTAssertTrue(settings.keyIsLockedAway)
        XCTAssertFalse(settings.readKeyAgain())
        XCTAssertEqual(kept, "made-up", "nothing was erased")
        locked = false
        XCTAssertTrue(settings.readKeyAgain())
        XCTAssertEqual(settings.apiKey, "made-up")
        XCTAssertNotNil(settings.keyGrant, "with the address it was typed for")
        XCTAssertFalse(settings.readKeyAgain(), "only once")
    }

    func testARefusalCarriesTheNumberOfItsCommand() throws {
        let store = IndigoStore(settings: ServerSettings(keyPlace: APIKeyPlace(read: { nil }, save: { _ in errSecSuccess }, isReadable: { true })))
        var failed: [String?] = []
        store.commandFailed = { failed.append($0) }
        func say(_ text: String) throws { store.receiveForTests(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) }
        try say(#"{"error": "no", "id": "early"}"#)
        XCTAssertEqual(failed, [], "nothing was sent")
        store.commandForTests = { _, _ in true }
        store.turnOn(1)
        try say(#"{"error": "no", "id": "\#(store.lastCommandID)"}"#)
        try say(#"{"error": "no", "id": null}"#)
        XCTAssertEqual(failed, [store.lastCommandID, nil])
    }
}
