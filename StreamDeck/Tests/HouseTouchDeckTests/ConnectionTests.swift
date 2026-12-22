import XCTest
import CryptoKit
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// Presses around a lost connection, keys on several decks, the settings panel, and what Stream Deck says.
@MainActor
final class ConnectionTests: XCTestCase {
    typealias H = TestHouse

    func testAPressWhileReconnectingWaitsAndIsSentOnce() async {
        let house = H()
        let key = house.key(["devices": [H.lamp]])
        house.lose()
        XCTAssertEqual(house.face().link, .reconnecting)
        XCTAssertEqual(house.face().state, "60%", "the last known state, dimmed")
        await house.press(key)
        await house.settle(0.15)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.face().banner, .waiting)
        house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: false)])
        house.lose(); house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders.count, 1)
    }

    func testTheFreshStateDecides() async {
        let house = H()
        let key = house.key(["devices": [H.lamp]])
        house.lose()
        await house.press(key)
        // Somebody switched it off while this Mac slept: the press switches it on.
        house.change(H.lamp, ["onState": .bool(false), "brightness": .number(0)])
        house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: true)])
    }

    func testTwoWaitingPressesCountAsTheLastOneAlsoFromTwoDecks() async {
        let house = H()
        let one = house.key(["devices": [H.lamp]], "one"), two = house.key(["devices": [H.lamp]], "two", device: "virtual")
        let off = house.key(["devices": [H.lamp], "press": "off"], "off")
        house.lose()
        await house.press(one)
        await house.press(two)
        house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: false)])
        house.orders = []
        house.lose()
        await house.press(one)
        await house.press(off)
        house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders, [.set(device: H.lamp, active: false)])
    }

    func testAfterThreeSecondsAPressIsDroppedForGood() async {
        let house = H()
        let key = house.key(["devices": [H.eastShade]])
        house.lose()
        await house.press(key)
        await house.settle(2)
        // Pressed again: the last one counts, but the three seconds are still the first one's.
        await house.press(key)
        await house.settle(1.2)
        XCTAssertEqual(house.deck.events("showAlert", "k").count, 1)
        XCTAssertEqual(house.face().banner, .notSent)
        XCTAssertTrue(house.engine.waiting.isEmpty)
        house.connect()
        await house.settle(0.3)
        XCTAssertEqual(house.orders, [])
    }

    func testAConnectionThatLooksOpenButIsDeadGetsNothing() async {
        let house = H()
        let key = house.key(["devices": [H.lamp]])
        house.answers = false
        await house.press(key)
        XCTAssertEqual(house.orders, [])
        XCTAssertEqual(house.engine.waiting.count, 1)
        house.answers = true
        house.connect()
        await house.settle(0.1)
        XCTAssertEqual(house.orders.count, 1)
    }

    func testADialTurnedWhileOfflineIsntKept() async {
        let house = H()
        let dial = house.key(["devices": [H.lamp]], dial: true)
        house.lose()
        for _ in 0..<5 { house.engine.take(.dialTurned(dial, ticks: 3)) }
        XCTAssertEqual(house.deck.events("showAlert").count, 1)
        house.connect()
        await house.settle(0.3)
        XCTAssertEqual(house.orders, [])
    }

    func testIndigoTurningItDownShowsOnTheKey() async {
        let house = H()
        house.engine.ordersTaken = nil
        house.indigo.commandForTests = { _, _ in true }
        await house.press(house.key(["devices": [H.lamp]]))
        house.indigo.receiveForTests(.object(["error": .string("no")]))
        house.engine.refresh()
        XCTAssertEqual(house.face().banner, .notSent)
        XCTAssertEqual(house.deck.events("showAlert").count, 1)
    }

    // MARK: - Several decks

    func testEveryDeckIsKeptUpToDateAndOnlyWhatChangedIsSent() async {
        let house = H()
        house.key(["devices": [H.lamp]], "real")
        house.key(["devices": [H.lamp]], "virtual", device: "virtual")
        house.key(["devices": [H.plug]], "other")
        house.engine.refresh()
        XCTAssertEqual(house.deck.events("setImage").count, 3)
        house.deck.messages = []
        house.change(H.lamp, ["onState": .bool(false)])
        house.engine.refresh()
        XCTAssertEqual(Set(house.deck.events("setImage").compactMap { $0["context"] as? String }), ["real", "virtual"])
        house.deck.messages = []
        house.change(H.lamp, ["lastChanged": .string("2026-12-13T10:00:00")])
        house.engine.refresh()
        XCTAssertEqual(house.deck.events("setImage").count, 0, "nothing to see, nothing sent")
        // A page that isn't showing gets nothing, and everything anew when it comes back.
        house.engine.take(.disappeared(context: "virtual"))
        house.change(H.lamp, ["onState": .bool(true)])
        house.engine.refresh()
        XCTAssertEqual(house.deck.events("setImage").count, 1)
        house.key(["devices": [H.lamp]], "virtual", device: "virtual")
        house.engine.refresh()
        XCTAssertEqual(house.deck.events("setImage", "virtual").count, 1)
    }

    func testAVirtualDeckGetsLargerPictures() throws {
        let house = H()
        house.engine.take(.deckConnected(id: "virtual", type: 11))
        house.key(["devices": [H.lamp]], "v", device: "virtual")
        house.key(["devices": [H.lamp]], "k", device: "unknown")
        house.engine.refresh()
        for (context, pixels) in [("v", 288), ("k", 144)] {
            let payload = try XCTUnwrap(house.deck.events("setImage", context).last?["payload"] as? [String: Any])
            let data = try XCTUnwrap(Data(base64Encoded: (payload["image"] as? String ?? "").replacingOccurrences(of: "data:image/png;base64,", with: "")))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil))
            XCTAssertEqual(image.width, pixels)
        }
    }

    // MARK: - Filling many keys

    func testNewKeysTakeTheNextDeviceOfTheFolderAndKeepIt() async {
        let house = H()
        house.engine.fill.set(.device, folder: 7)
        for index in 0..<3 { house.key([:], "n\(index)") }
        house.key(["devices": [H.lamp]], "mine")
        let names = (0..<3).compactMap { house.engine.keys["n\($0)"]?.settings.lastName }
        XCTAssertEqual(names, ["Desk Lamp", "Dryer Plug", "Front Door Lock"], "in the order of their names")
        XCTAssertEqual(house.engine.keys["n0"]?.settings.press, .toggle)
        house.engine.fill.set(.group, folder: 9)
        house.key([:], "g")
        XCTAssertEqual(house.engine.keys["g"]?.settings.group, H.lampsOff)
        XCTAssertEqual(house.engine.keys["mine"]?.settings.devices, [H.lamp])
        XCTAssertEqual(house.deck.events("setSettings").count, 4, "written into each key, so it never changes by itself")
        house.engine.fill.set(.device, folder: nil)
        house.key([:], "later")
        XCTAssertEqual(house.engine.keys["later"]?.settings.isNew, true)
    }

    func testFillingGivesASensorItsReading() {
        let house = H()
        house.change(H.motion, ["folderId": .number(8)])
        house.engine.fill.set(.device, folder: 8)
        house.key([:])
        XCTAssertEqual(house.face().state, "No motion")
        XCTAssertNil(house.face().lit)
    }

    // MARK: - The panel

    func testTheKeyIsNeverSentBack() throws {
        let house = H()
        for what in ["device", "group", "variable"] {
            house.key(["what": what])
            house.engine.take(.panelOpened(action: DeckAction.uuid, context: "k"))
            house.engine.refresh()
        }
        let connection = try XCTUnwrap(house.deck.panel("connection"))
        XCTAssertEqual(connection["hasKey"] as? Bool, true)
        let everything = String(decoding: try JSONSerialization.data(withJSONObject: house.deck.messages), as: UTF8.self)
        XCTAssertFalse(everything.contains("made-up-key"))
    }

    func testASealedKeyArrivesAndADamagedOneDoesnt() throws {
        let seal = KeySeal()
        let own = P256.KeyAgreement.PrivateKey()
        let plugin = try P256.KeyAgreement.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: seal.publicKey)))
        let key = try own.sharedSecretFromKeyAgreement(with: plugin)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("House Touch API key".utf8), outputByteCount: 32)
        let box = try AES.GCM.seal(Data("k3y".utf8), using: key)
        func message(_ bytes: Data) -> JSONValue {
            .object(["from": .string(own.publicKey.x963Representation.base64EncodedString()),
                     "nonce": .string(Data(box.nonce).base64EncodedString()), "box": .string(bytes.base64EncodedString())])
        }
        XCTAssertEqual(seal.open(message(box.ciphertext + box.tag)), "k3y")
        XCTAssertNil(seal.open(message(Data(box.ciphertext.reversed()) + box.tag)))
        XCTAssertNil(seal.open(.string("x")))
        XCTAssertNil(KeySeal().open(message(box.ciphertext + box.tag)), "only for this run of the plugin")
    }

    private func panel(_ house: H, _ settings: [String: Any], _ show: String) throws -> [String: Any] {
        house.key(settings)
        house.engine.take(.panelOpened(action: DeckAction.uuid, context: "k"))
        house.engine.refresh()
        return try XCTUnwrap(house.deck.panel(show))
    }

    func testListsHoldWhatFits() throws {
        let house = H()
        func names(_ what: String, _ list: String = "items") throws -> [String] {
            (try panel(house, ["what": what], "lists")[list] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        }
        let all = try names("device")
        for name in ["Desk Lamp", "Office East Shade", "Office Fan", "Front Door Lock", "Hall Motion", "Outside Temperature"] { XCTAssertTrue(all.contains(name), name) }
        XCTAssertEqual(try names("variable"), ["guestMode", "officeDesiredShadeState"])
        XCTAssertEqual(try names("group").count, 5)
        XCTAssertFalse(try names("group", "devices").contains("Hall Motion"), "a sensor is never as a group leaves it")
    }

    func testOnlyWhatTheDeviceCanDoIsOffered() throws {
        let house = H()
        func presses(_ devices: Int...) throws -> [String] {
            (try panel(house, ["devices": devices], "chosen")["presses"] as? [[String: String]] ?? []).compactMap { $0["name"] }
        }
        XCTAssertEqual(try presses(H.plug), ["Toggle", "Turn On", "Turn Off"])
        XCTAssertEqual(try presses(H.lamp), ["Toggle", "Turn On", "Turn Off", "Set the Brightness", "Brighter", "Dimmer"])
        XCTAssertEqual(try presses(H.eastShade, H.westShade), ["Up or Down, the Opposite of Now", "Up", "Down"])
        XCTAssertEqual(try presses(H.fan), ["Toggle", "Turn On", "Turn Off", "Speed: Low", "Speed: Medium", "Speed: High", "Next Speed"])
        XCTAssertEqual(try presses(H.lock), ["Lock or Unlock, the Opposite of Now", "Lock", "Unlock"])
        XCTAssertEqual(try presses(H.meter).last, "Only Show a Reading")
        XCTAssertEqual(try presses(H.motion), [])
        XCTAssertEqual((try panel(house, ["devices": [H.motion]], "chosen")["readings"] as? [[String: String]])?.compactMap { $0["name"] }, ["State", "Battery"])
    }

    func testHowTheyAreNowIsTaken() throws {
        let house = H()
        house.shades(51, 100, 99)
        house.change(H.westShade, ["errorState": .string("no ack")])
        _ = try panel(house, ["what": "group", "group": H.normal], "lists")
        house.engine.take(.panelSaid(action: DeckAction.uuid, context: "k", payload: .object(["do": .string("litNow"), "devices": .array([H.eastShade, H.westShade, H.northShade, H.plug].map { .number(Double($0)) })])))
        let lit = try XCTUnwrap(house.deck.panel("lit"))
        XCTAssertEqual((lit["lit"] as? [[String: Any]])?.compactMap { $0["level"] as? Int }, [50, 100, 100])
        XCTAssertEqual((lit["lit"] as? [[String: Any]])?.last?["on"] as? Bool, false)
        XCTAssertEqual(lit["silent"] as? [String], ["Office West Shade"])
    }

    func testProblemsInPlainWords() {
        let house = H()
        func words(_ reason: String) -> String {
            house.indigo.setForTests(.offline(reason))
            return Panel.words(house.indigo).words
        }
        XCTAssertTrue(words("Can't reach Indigo. Retrying\u{2026}\nLocal (wss): connection refused").hasPrefix("indigo.example answered, but Indigo isn\u{2019}t listening"))
        XCTAssertTrue(words("x\nLocal (wss): no reply within 5 seconds").contains("Local Network"))
        XCTAssertTrue(words("x\nLocal (wss): address not found\nReflector: address not found").contains("no Reflector"))
        XCTAssertFalse(words("x\nLocal (wss): server answered HTTP 404").contains("HTTP"))
        house.engine.settings.resetConnection()
        XCTAssertEqual(Panel.words(house.indigo).state, "setup")
        XCTAssertEqual({ house.key(["devices": [H.lamp]]); return house.face().state }(), "Set up")
    }

    // MARK: - Stream Deck's messages

    func testDamagedAndUnknownMessagesAreIgnored() {
        for text in ["", "null", "[]", "{", "{\"event\":5}", "{\"event\":\"willAppear\"}", "{\"event\":\"somethingNew\",\"context\":\"a\"}",
                     "{\"event\":\"dialRotate\",\"action\":\"a\",\"context\":\"c\",\"payload\":{\"ticks\":0}}",
                     "{\"event\":\"sendToPlugin\",\"context\":\"c\"}", "\u{0000}", String(repeating: "[", count: 4000)] {
            XCTAssertNil(DeckEvent.parse(text), text.prefix(40).description)
        }
        // Without its settings a key is one with nothing chosen.
        guard case .keyDown(let place) = DeckEvent.parse(#"{"event":"keyDown","action":"a","context":"c","payload":"odd"}"#) else { return XCTFail() }
        XCTAssertEqual(place.settings, .object([:]))
    }

    func testLaunchArguments() {
        let info = #"{"devices":[{"id":"A","type":13,"size":{"columns":9,"rows":4}},{"id":"B","type":11}]}"#
        let good = LaunchArguments(["program", "-port", "28196", "-pluginUUID", "U", "-registerEvent", "registerPlugin", "-info", info])
        XCTAssertEqual(good?.port, 28196)
        XCTAssertEqual(good?.devices, ["A": 13, "B": 11])
        XCTAssertEqual(LaunchArguments(["p", "-port", "28196", "-pluginUUID", "U", "-registerEvent", "r", "-info", "{"])?.devices, [:])
        XCTAssertNil(LaunchArguments(["program"]))
        XCTAssertNil(LaunchArguments(["program", "-port", "99999", "-pluginUUID", "U", "-registerEvent", "r"]))
    }
}
