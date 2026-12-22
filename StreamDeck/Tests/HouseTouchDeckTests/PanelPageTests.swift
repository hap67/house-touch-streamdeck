import WebKit
import XCTest
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// The real panel page in a web view that is never shown, talking to the real engine.
@MainActor
final class PanelPageTests: XCTestCase {
    typealias H = TestHouse
    private static let source = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Plugin").standardizedFileURL
    /// A copy with the pictures of the icons, as the build makes it.
    private static let plugin: URL = {
        let copy = FileManager.default.temporaryDirectory.appending(path: "plugin-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! FileManager.default.copyItem(at: source, to: copy)
        try! PluginIcons.writeLibrary(to: copy.appending(path: "panel"))
        // For every class with a panel page, so it goes when the run ends.
        atexit { try? FileManager.default.removeItem(at: PanelPageTests.plugin) }
        return copy
    }()

    /// Stands in for the Stream Deck app between the page and the plugin.
    final class Page: NSObject, WKScriptMessageHandler, WKUIDelegate {
        let house: H
        let web: WKWebView
        let place: DeckEvent.Place
        var settings: [String: Any]
        var said: [String] = []
        private var passed = 0
        private var closed = false
        /// The larger window, where the page may open one.
        var larger: WKWebView?
        var opensWindows = true

        init(_ house: H, _ settings: [String: Any] = [:], dial: Bool = false) async throws {
            self.house = house
            self.settings = settings
            place = house.key(settings, "panel", dial: dial)
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            // The page's socket, without a network.
            configuration.userContentController.addUserScript(WKUserScript(source: """
                window.WebSocket = class { constructor() { window.line = this; setTimeout(() => this.onopen(), 0); }
                  send(text) { webkit.messageHandlers.said.postMessage(text); } };
                window.onerror = (words, _, at) => webkit.messageHandlers.said.postMessage("ERROR " + words + " " + at);
                window.onunhandledrejection = event => webkit.messageHandlers.said.postMessage("ERROR " + event.reason);
                """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
            // As large as Stream Deck shows it: wide and low.
            web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 300), configuration: configuration)
            super.init()
            web.uiDelegate = self
            configuration.userContentController.add(self, name: "said")
            web.loadFileURL(PanelPageTests.plugin.appending(path: "panel/panel.html"), allowingReadAccessTo: PanelPageTests.plugin)
            for _ in 0..<200 where await run("typeof connectElgatoStreamDeckSocket") as? String != "function" { await house.settle(0.02) }
            house.engine.take(.panelOpened(action: DeckAction.uuid, context: "panel"))
            let about = try JSONSerialization.data(withJSONObject: ["action": DeckAction.uuid, "context": "panel", "device": "deck",
                "payload": ["settings": settings, "controller": dial ? "Encoder" : "Keypad"]] as [String: Any])
            await run("connectElgatoStreamDeckSocket(1, 'PANEL', 'registerPropertyInspector', '{}', \(quoted(String(decoding: about, as: UTF8.self))))")
            await pass()
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard opensWindows else { return nil }
            let window = WKWebView(frame: CGRect(x: 0, y: 0, width: 560, height: 760), configuration: configuration)
            window.uiDelegate = self
            larger = window
            return window
        }
        func webViewDidClose(_ webView: WKWebView) { if webView === larger { larger = nil } }

        func close() {
            closed = true
            web.configuration.userContentController.removeAllScriptMessageHandlers()
        }

        private func quoted(_ text: String) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), as: UTF8.self)
        }

        @discardableResult func run(_ script: String) async -> Any? { try? await web.evaluateJavaScript("(() => { const it = \(script); return it === undefined ? null : it; })()") }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let text = message.body as? String else { return }
            said.append(text)
            guard let data = text.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let payload = try! JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: json["payload"] ?? [:]))
            switch json["event"] as? String {
            case "sendToPlugin": house.engine.take(.panelSaid(action: json["action"] as! String, context: "panel", payload: payload))
            case "setSettings":
                XCTAssertEqual(json["context"] as? String, "PANEL")
                settings = json["payload"] as! [String: Any]
                house.engine.take(.settings(DeckEvent.Place(action: place.action, context: "panel", device: "deck", settings: payload, isDial: place.isDial)))
            default: break
            }
        }

        /// Passes on what the plugin says until it is quiet.
        func pass() async {
            for _ in 0..<12 {
                await house.settle(0.03)
                let messages = house.deck.events("sendToPropertyInspector")
                for message in messages.dropFirst(passed) {
                    let data = try! JSONSerialization.data(withJSONObject: message)
                    await run("line.onmessage({ data: \(quoted(String(decoding: data, as: UTF8.self))) })")
                }
                passed = messages.count
            }
        }

        func words() async -> String { await run("document.body.innerText") as? String ?? "" }
        func click(_ id: String) async { await run("document.getElementById('\(id)').click()"); await pass() }
        /// Opens a list: on a new key with the button for its kind.
        func open(_ id: String) async {
            guard await !has(id + "-search") else { return }
            let there = await has(id)
            await click(there ? id : "what-device")
        }
        func choose(_ id: Int) async { await open("thing"); await click("thing-\(id)") }
        func key(_ name: String) async { await run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: '\(name)', bubbles: true, cancelable: true }))"); await pass() }
        func focused() async -> String { await run("document.activeElement.id") as? String ?? "" }
        func type(_ id: String, _ text: String) async { await run("(() => { const at = document.getElementById('\(id)'); at.value = \(quoted(text)); at.dispatchEvent(new Event('input')); at.dispatchEvent(new Event('change')); })()"); await pass() }
        func has(_ id: String) async -> Bool { await run("document.getElementById('\(id)') !== null") as? Bool ?? false }

        /// `whole`: as high as all that is on it; otherwise what is seen at once.
        func picture(_ name: String, whole: Bool = true, of web: WKWebView? = nil) async throws {
            guard let folder = ProcessInfo.processInfo.environment["KEY_PICTURES"] else { return }
            let web = web ?? self.web, before = web.frame.size
            defer { web.frame.size = before }
            if whole {
                let height = await run("document.documentElement.scrollHeight") as? Double ?? 520
                web.frame.size.height = max(200, height)
            }
            await house.settle(0.2)
            let image = try await web.takeSnapshot(configuration: nil)
            let data = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            try data.write(to: URL(filePath: folder).appending(path: "Panel \(name).png"))
        }
    }

    private func page(_ house: H, _ settings: [String: Any] = [:], dial: Bool = false) async throws -> Page {
        let page = try await Page(house, settings, dial: dial)
        addTeardownBlock { @MainActor in
            page.close()
            XCTAssertEqual(page.said.filter { $0.hasPrefix("ERROR") }, [])
        }
        return page
    }

    func testTheFirstKeyAsksForTheConnectionAndTurnsIntoItsOwnSettings() async throws {
        Panel.hasWorked = false
        let house = H(connected: false)
        house.engine.settings.resetConnection()
        let page = try await page(house)
        let first = await page.words()
        XCTAssertTrue(first.contains("Connect to Indigo"), first)
        let hasTarget = await page.has("what-device")
        XCTAssertFalse(hasTarget)
        try await page.picture("1, the first key")

        await page.type("home", "https://indigo.example:8176/")
        await page.type("key", "made-up-key-22")
        // News from the plugin meanwhile takes nothing away.
        house.engine.refresh()
        await page.pass()
        let kept = await page.run("document.getElementById('home').value + document.getElementById('key').value") as? String
        XCTAssertEqual(kept, "https://indigo.example:8176/made-up-key-22")
        await page.click("connect")
        XCTAssertEqual(house.engine.settings.apiKey, "made-up-key-22")
        XCTAssertEqual(house.engine.settings.localHostName, "indigo.example")
        XCTAssertFalse(page.said.joined().contains("made-up-key-22"), "sealed on its way through Stream Deck")

        house.connect()
        await page.pass()
        let now = await page.words()
        XCTAssertFalse(now.contains("Connect to Indigo"), now)
        let turned = await page.has("what-device")
        XCTAssertTrue(turned, "the same panel goes on to the key's own settings")
        try await page.picture("2, the same key once connected", whole: false)
        await page.click("what-device")
        let list = await page.has("thing-\(H.lamp)"), focus = await page.focused()
        XCTAssertTrue(list, "one click, and its list is open")
        XCTAssertEqual(focus, "thing-search")

        // Every key after that goes straight to its own settings.
        page.close()
        for (settings, dial) in [(["what": "device"], false), ([:], true), (["what": "group"], false)] {
            let next = try await self.page(house, settings, dial: dial)
            let words = await next.words()
            XCTAssertFalse(words.contains("API key"), words)
            XCTAssertTrue(words.contains("Connection…"), words)
        }
    }

    func testMistakesInTheAddressAreSaidInWords() async throws {
        Panel.hasWorked = false
        let house = H(connected: false)
        house.engine.settings.resetConnection()
        let page = try await page(house)
        await page.type("home", "https://indigo.example:8176/dashboard")
        await page.type("key", "k")
        await page.click("connect")
        let words = await page.words()
        XCTAssertTrue(words.contains("Remove everything after the port"), words)
        // And can be put right at once.
        await page.type("home", "indigo.example")
        await page.click("connect")
        XCTAssertEqual(house.engine.settings.localHost, "indigo.example")
    }

    func testARefusedKeyIsSaidOnEveryKeyWithTheWayThere() async throws {
        Panel.hasWorked = true
        let house = H()
        house.indigo.setForTests(.offline("Local (wss): API key refused"), keyRefused: true)
        let page = try await page(house)
        let words = await page.words()
        XCTAssertTrue(words.contains("refused the API key"), words)
        await page.click("fix")
        let there = await page.has("connect")
        XCTAssertTrue(there)
        try await page.picture("9, a refused key")
    }

    func testChoosingALight() async throws {
        let house = H()
        let page = try await page(house)
        await page.open("thing")
        await page.type("thing-search", "office lamp")
        let none = await page.words()
        XCTAssertTrue(none.contains("Nothing by that name"), none)
        await page.type("thing-search", "desk")
        await page.click("thing-\(H.lamp)")
        XCTAssertEqual(page.settings["devices"] as? [Int], [H.lamp])
        XCTAssertEqual(page.settings["lastName"] as? String, "Desk Lamp")
        await page.type("press", "level")
        await page.type("level", "400")
        XCTAssertEqual(page.settings["level"] as? Int, 100)
        XCTAssertEqual(house.face("panel").hint, "Press: 100%")
        try await page.picture("3, a device")
    }

    /// What the owner does for one of the three office keys: run the group, choose it, choose the shades as they are then.
    func testTheOfficeKeyThatLightsUp() async throws {
        let house = H()
        house.shades(51, 100, 100)
        let page = try await page(house)
        await page.click("what-group")
        XCTAssertEqual(page.settings["what"] as? String, "group")
        await page.click("thing-\(H.normal)")
        XCTAssertEqual(page.settings["group"] as? Int, H.normal)
        let without = await page.has("now")
        XCTAssertFalse(without, "nothing to take yet, without the companion plugin")
        await page.click("lit")
        for shade in [H.eastShade, H.northShade, H.westShade] { await page.click("lit-\(shade)") }
        await page.click("lit-done")
        let lit = try XCTUnwrap(page.settings["lit"] as? [[String: Any]])
        XCTAssertEqual(lit.map { $0["id"] as? Int }, [H.eastShade, H.northShade, H.westShade])
        XCTAssertEqual(lit.map { $0["level"] as? Int }, [50, 100, 100])
        XCTAssertEqual(house.face("panel").lit, true)
        try await page.picture("6, an action group, without the companion plugin")
        // Corrected by hand, and taken again as they are.
        await page.type("lit-at-\(H.eastShade)", "30")
        XCTAssertEqual(house.face("panel").lit, false)
        await page.click("now")
        XCTAssertEqual((page.settings["lit"] as? [[String: Any]])?.first?["level"] as? Int, 50)
        XCTAssertEqual(house.face("panel").lit, true)
        // Another group starts without them.
        await page.open("thing")
        await page.click("thing-\(H.closed)")
        XCTAssertNil(page.settings["lit"])
    }

    func testShadesAFanASensorAndAVariable() async throws {
        let house = H()
        let shades = try await page(house)
        await shades.choose(H.eastShade)
        await shades.type("press", "off")
        await shades.click("several")
        await shades.click("thing-\(H.westShade)")
        XCTAssertEqual(shades.settings["devices"] as? [Int], [H.eastShade, H.westShade])
        XCTAssertEqual(shades.settings["press"] as? String, "off")
        let lock = await shades.has("thing-\(H.lock)")
        XCTAssertFalse(lock, "a lock has a key to itself")
        await shades.click("thing-done")
        let row = await shades.run("document.getElementById('thing').innerText") as? String
        XCTAssertEqual(row?.contains("Office East Shade, Office West Shade"), true, row ?? "")
        shades.close()

        let fan = try await page(house)
        await fan.choose(H.fan)
        await fan.type("press", "speed:3")
        XCTAssertEqual(fan.settings["speed"] as? Int, 3)
        XCTAssertEqual(house.face("panel").hint, "Press: High")
        // Another device starts as every key does.
        await fan.open("thing")
        await fan.click("thing-\(H.plug)")
        XCTAssertNil(fan.settings["press"])
        fan.close()

        let sensor = try await page(house)
        await sensor.choose(H.motion)
        let press = await sensor.has("press")
        XCTAssertFalse(press, "nothing is ever sent to it")
        await sensor.type("reading", "battery")
        XCTAssertEqual(sensor.settings["reading"] as? String, "battery")
        XCTAssertEqual(house.face("panel").symbol, .reading("15%", unit: ""))
        try await sensor.picture("7, a sensor")
        sensor.close()

        let variable = try await page(house, ["what": "variable"])
        await variable.click("what-variable")
        await variable.click("thing-\(H.guestMode)")
        await variable.type("value", "on")
        await variable.type("otherValue", "off")
        XCTAssertEqual(house.face("panel").hint, "Press: on")
        XCTAssertEqual(house.face("panel").lit, false)
        try await variable.picture("8, a variable")
    }

    func testFillingFromThePanel() async throws {
        let house = H()
        house.indigo.loadForTests(devices: Array(house.devices.values), tags: [])
        let page = try await page(house)
        await page.run("document.getElementById('fill').open = true")
        let there = await page.has("fill-folder")
        XCTAssertTrue(there)
    }

    /// News from the house comes all the time: it must never take away what somebody is typing, nor save half of it.
    func testNewsNeverDisturbsTyping() async throws {
        let house = H()
        let page = try await page(house, ["devices": [H.lamp], "press": "level", "level": 40])
        await page.run("(() => { const at = document.getElementById('name'); at.focus(); at.value = 'My la'; at.dispatchEvent(new Event('input')); window.before = at; })()")
        await page.run("(() => { const at = document.getElementById('level'); at.value = '7'; at.dispatchEvent(new Event('input')); document.getElementById('name').focus(); })()")
        for change in 0..<3 {
            house.add(400 + change, "New Lamp \(change)", "Relay", ["onState": .bool(false)])
            house.load()
            house.engine.refresh()
            await page.pass()
        }
        let same = await page.run("document.getElementById('name') === window.before && document.activeElement === window.before && window.before.value") as? String
        XCTAssertEqual(same, "My la", "the same field, still being typed in")
        XCTAssertNil(page.settings["name"])
        // Built anew all the same (Chromium then says "change" for a field with the focus): nothing half-typed is saved or lost.
        await page.run("(() => { const old = Element.prototype.replaceChildren; Element.prototype.replaceChildren = function (...made) { const at = document.activeElement; if (at.matches('input')) { at.dispatchEvent(new Event('change')); at.dispatchEvent(new Event('blur')); } return old.apply(this, made); }; render(); })()")
        XCTAssertNil(page.settings["name"])
        let kept = await page.run("document.getElementById('name').value + document.getElementById('level').value") as? String
        XCTAssertEqual(kept, "My la7")
        // Done: both are saved, and the news comes in.
        await page.run("(() => { const at = document.getElementById('name'); at.value = 'My lamp'; at.dispatchEvent(new Event('input')); at.dispatchEvent(new Event('change')); })()")
        await page.run("document.getElementById('level').dispatchEvent(new Event('change'))")
        await page.pass()
        XCTAssertEqual(page.settings["name"] as? String, "My lamp")
        XCTAssertEqual(page.settings["level"] as? Int, 7)
        await page.open("thing")
        let new = await page.has("thing-402")
        XCTAssertTrue(new)
    }

    /// Going from a field straight to a button: what was typed is saved, and the button is still there for the click.
    func testTheClickAfterTypingCounts() async throws {
        let house = H()
        let page = try await page(house, ["devices": [H.lamp]])
        let same = await page.run("""
            (() => {
              const at = document.getElementById('name'), button = document.getElementById('connection');
              at.value = 'My lamp'; at.dispatchEvent(new Event('input'));
              button.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, buttons: 1 }));
              at.dispatchEvent(new Event('blur'));
              const there = button === document.getElementById('connection');
              button.dispatchEvent(new PointerEvent('pointerup', { bubbles: true }));
              button.click();
              return there;
            })()
            """) as? Bool
        XCTAssertEqual(same, true)
        await page.pass()
        XCTAssertEqual(page.settings["name"] as? String, "My lamp")
        let there = await page.has("connect")
        XCTAssertTrue(there)
    }

    func testAKeyThatCannotBeEncryptedIsntSent() async throws {
        Panel.hasWorked = false
        let house = H(connected: false)
        house.engine.settings.resetConnection()
        let page = try await page(house)
        await page.run("crypto.subtle.generateKey = () => Promise.reject(new Error('no'))")
        await page.type("home", "indigo.example")
        await page.type("key", "never-in-the-open")
        await page.click("connect")
        let words = await page.words()
        XCTAssertTrue(words.contains("couldn’t be encrypted"), words)
        XCTAssertFalse(page.said.joined().contains("never-in-the-open"))
        XCTAssertFalse(page.said.joined().contains("\"connect\""))
        XCTAssertEqual(house.engine.settings.apiKey, "")
    }

    func testTheListsButtonSaysWhatItIsForVoiceOver() async throws {
        let page = try await page(H(), ["devices": [H.lamp]])
        let label = await page.run("document.getElementById('thing').getAttribute('aria-label')") as? String
        XCTAssertEqual(label, "Device: Desk Lamp. Change")
    }

    /// Names come from Indigo: shown as they are, never run.
    func testANameIsNeverAPieceOfPage() async throws {
        let house = H()
        house.change(H.lamp, ["name": .string("<img src=x onerror=alert(1)>")])
        let page = try await page(house, ["devices": [H.lamp]])
        let images = await page.run("document.images.length") as? Int
        XCTAssertEqual(images, 0)
        let words = await page.words()
        XCTAssertTrue(words.contains("<img src=x"), words)
    }

    // MARK: - The other files of the plugin

    func testTheManifestFitsTheProgram() throws {
        let data = try Data(contentsOf: Self.source.appending(path: "manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(manifest["UUID"] as? String, DeckAction.pluginUUID)
        let actions = try XCTUnwrap(manifest["Actions"] as? [[String: Any]])
        XCTAssertEqual(actions.compactMap { $0["UUID"] as? String }, [DeckAction.uuid])
        XCTAssertEqual(actions.first?["Name"] as? String, "Indigo Control")
        XCTAssertEqual(manifest["Name"] as? String, "House Touch")

        let images = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: images) }
        try PluginIcons.write(to: images)
        var wanted = [manifest["Icon"], manifest["CategoryIcon"]].compactMap { $0 as? String }
        for action in actions {
            wanted.append(try XCTUnwrap(action["Icon"] as? String))
            wanted += (action["States"] as? [[String: Any]] ?? []).compactMap { $0["Image"] as? String }
            let encoder = try XCTUnwrap(action["Encoder"] as? [String: Any])
            wanted.append(try XCTUnwrap(encoder["Icon"] as? String))
            XCTAssertTrue(FileManager.default.fileExists(atPath: Self.plugin.appending(path: encoder["layout"] as! String).path))
            for words in (encoder["TriggerDescription"] as! [String: String]).values { XCTAssertFalse(words.isEmpty) }
        }
        for image in wanted { for suffix in ["", "@2x"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: images.appending(path: image.replacingOccurrences(of: "images/", with: "") + suffix + ".png").path), image)
        } }
        // The strip's one picture is what the engine sends.
        let layout = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.plugin.appending(path: "layouts/strip.json"))) as? [String: Any]
        XCTAssertEqual((layout?["items"] as? [[String: Any]])?.first?["key"] as? String, "strip")
    }

    func testAPastedReflectorAddressGoesWhereItBelongs() {
        XCTAssertEqual(Panel.sorted(home: "https://made-up.indigodomo.net/", reflector: "").reflector, "made-up.indigodomo.net")
        XCTAssertEqual(Panel.sorted(home: "https://made-up.indigodomo.net/", reflector: "").home, "")
        XCTAssertEqual(Panel.sorted(home: "indigo.example", reflector: "").home, "indigo.example")
    }
}
