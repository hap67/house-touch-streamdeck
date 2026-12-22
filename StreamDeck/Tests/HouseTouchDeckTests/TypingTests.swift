import WebKit
import XCTest
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// Typing in the panel with real keys and clicks, in a window that is never shown: what is typed is saved, and the next
/// field or button is still there.
@MainActor
final class TypingTests: XCTestCase {
    typealias H = TestHouse
    typealias Page = PanelPageTests.Page

    /// The panel in a window that never comes on screen, and the keys and clicks sent into it.
    @MainActor private final class Hands {
        let page: Page
        private let window: Window
        private var events = 0

        /// Counts as the one in use, or the page wouldn't take keys. (It isn't, and never becomes it.)
        private final class Window: NSWindow {
            override var canBecomeKey: Bool { true }
            override var isKeyWindow: Bool { true }
            override var isMainWindow: Bool { true }
        }

        init(_ page: Page) async {
            self.page = page
            NSApplication.shared.setActivationPolicy(.prohibited)
            window = Window(contentRect: page.web.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = page.web
            window.makeFirstResponder(page.web)
            await page.house.settle(0.1)
            await ready { await page.has("connection") }
            let there = await page.has("connection")
            XCTAssertTrue(there, "the page came up")
        }

        /// On a busy Mac the page may take longer than any fixed wait.
        func ready(_ isSo: () async -> Bool) async {
            for _ in 0..<100 where await !isSo() { await page.pass() }
        }

        private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

        func mouse(_ type: NSEvent.EventType, _ id: String) async {
            await page.run("document.getElementById('\(id)').scrollIntoView({ block: 'center' })")
            let at = await page.run("(() => { const at = document.getElementById('\(id)').getBoundingClientRect(); return [at.x + at.width / 2, at.y + at.height / 2]; })()") as? [Double] ?? [0, 0]
            events += 1
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: at[0], y: page.web.frame.height - at[1]), modifierFlags: [], timestamp: now,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: events, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            if type == .leftMouseDown { page.web.mouseDown(with: event) } else { page.web.mouseUp(with: event) }
        }
        func click(_ id: String, held: Double = 0.05) async {
            await mouse(.leftMouseDown, id)
            await page.house.settle(held)
            await mouse(.leftMouseUp, id)
            await page.house.settle(0.15)
        }
        func key(_ code: UInt16, _ characters: String) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: now, windowNumber: window.windowNumber, context: nil,
                                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
                if type == .keyDown { page.web.keyDown(with: event) } else { page.web.keyUp(with: event) }
            }
            await page.house.settle(0.03)
        }
        func type(_ text: String) async { for one in text { await key(one.isNumber ? UInt16([29, 18, 19, 20, 21, 23, 22, 26, 28, 25][one.wholeNumberValue!]) : 0, String(one)) } }
        func tab() async { await key(48, "\t"); await page.house.settle(0.15) }
    }

    override func setUp() async throws { Recent.forget(); Panel.hasWorked = true }
    override func tearDown() async throws { Recent.forget() }

    private func hands(_ settings: [String: Any]) async throws -> Hands {
        let page = try await Page(H(), settings)
        addTeardownBlock { @MainActor in
            page.close()
            XCTAssertEqual(page.said.filter { $0.hasPrefix("ERROR") }, [])
        }
        return await Hands(page)
    }

    /// A key for an action group whose three shades are still to be filled in: the fields, in the order on the page.
    private func office() async throws -> (Hands, fields: [String]) {
        let house = withPlugin(groups: #"{"groups":{"101":[13,11,12],"103":[1,2]}}"#)
        await house.settle(0.1)
        let page = try await Page(house, ["what": "group", "group": H.open])
        addTeardownBlock { @MainActor in
            page.close()
            XCTAssertEqual(page.said.filter { $0.hasPrefix("ERROR") }, [])
            for name in ["houseNames", "houseGroupDevices"] { UserDefaults.standard.removeObject(forKey: name) }
        }
        let hands = await Hands(page)
        await hands.ready { await page.run("document.querySelectorAll('.fields input').length") as? Int == 3 }
        let fields = await page.run("[...document.querySelectorAll('.fields input')].map(one => one.id)") as? [String] ?? []
        XCTAssertEqual(fields.count, 3)
        return (hands, fields)
    }

    private func levels(_ page: Page, _ fields: [String]) -> [Int?] {
        let lit = page.settings["lit"] as? [[String: Any]] ?? []
        return fields.map { field in lit.first { "lit-at-\($0["id"] ?? 0)" == field }?["level"] as? Int }
    }

    // MARK: - A number typed and left at once

    func testThreeNumbersWithTheTabKey() async throws {
        let (hands, fields) = try await office()
        await hands.click(fields[0])
        for (at, number) in ["100", "50", "0"].enumerated() {
            let focus = await hands.page.focused()
            XCTAssertEqual(focus, fields[at])
            await hands.type(number)
            await hands.tab()
        }
        XCTAssertEqual(levels(hands.page, fields), [100, 50, 0])
        let focus = await hands.page.focused()
        XCTAssertNotEqual(focus, "", "the Tab key goes on from there")
    }

    func testThreeNumbersWithTheMouse() async throws {
        let (hands, fields) = try await office()
        for (field, number) in zip(fields, ["100", "50", "0"]) {
            await hands.click(field)
            await hands.type(number)
        }
        await hands.click("connection")
        XCTAssertEqual(levels(hands.page, fields), [100, 50, 0])
        let there = await hands.page.has("connect")
        XCTAssertTrue(there, "and the click at the end counts")
    }

    func testANameAndThenAClick() async throws {
        let hands = try await hands(["devices": [H.lamp]])
        await hands.click("name")
        await hands.type("Desk")
        await hands.click("connection")
        XCTAssertEqual(hands.page.settings["name"] as? String, "Desk")
        let there = await hands.page.has("connect")
        XCTAssertTrue(there)
    }

    /// Faster than the page follows: every field is still the one drawn before the first was saved.
    func testTypingOnWithoutAPause() async throws {
        let (hands, fields) = try await office(), page = hands.page
        await page.run("""
            (() => {
              const all = [...document.querySelectorAll('.fields input')], say = (at, name) => at.dispatchEvent(new Event(name, { bubbles: true }));
              all.forEach((at, index) => { at.focus(); at.value = ['100', '50', '0'][index]; say(at, 'input'); if (index < 2) say(at, 'change'); });
              window.same = () => all.every(one => one.isConnected);
            })()
            """)
        await page.house.settle(0.1)
        let same = await page.run("window.same()") as? Bool
        XCTAssertEqual(same, true, "the last one is being typed in")
        await hands.tab()
        XCTAssertEqual(levels(page, fields), [100, 50, 0])
    }

    /// Filled in already: the Tab key chooses all of the next field, as everywhere, so typing replaces it.
    func testNumbersTypedOverOthers() async throws {
        let (hands, fields) = try await office()
        await hands.page.click("now")
        XCTAssertEqual(levels(hands.page, fields), [0, 0, 0])
        await hands.click(fields[0])
        await hands.tab()
        await hands.type("75")
        await hands.tab()
        await hands.type("25")
        await hands.tab()
        XCTAssertEqual(levels(hands.page, fields), [0, 75, 25])
    }

    /// A pause in the middle of a number saves it, and typing goes on where it was.
    func testAPauseInANumber() async throws {
        let (hands, fields) = try await office()
        await hands.page.run("window.typingPause = 60")
        await hands.click(fields[0])
        await hands.type("5")
        await hands.page.house.settle(0.3)
        XCTAssertEqual(levels(hands.page, fields), [5, nil, nil])
        await hands.type("1")
        await hands.page.house.settle(0.3)
        XCTAssertEqual(levels(hands.page, fields), [51, nil, nil])
        await hands.tab()
        await hands.type("7")
        await hands.click("now")
        await hands.page.pass()
        XCTAssertEqual(levels(hands.page, fields), [0, 0, nil], "both are in by then, and taken as they are")
        let words = await hands.page.words()
        XCTAssertFalse(words.contains("can’t show yet"), words)
    }

    /// Browsers needn't agree on the order of change, blur, focus and click, nor on whether something comes between.
    func testAnyOrderOfTheBrowsersEvents() async throws {
        let orders = ["down change blur focus up click", "down blur change focus up click", "down focus change blur up click", "down change - blur - focus - up click", "down blur - up click - change", "down change blur focus up - click", "change blur down focus up click"]
        for order in orders {
            let (hands, fields) = try await office(), page = hands.page
            for (field, next, number) in [(fields[0], fields[1], "100"), (fields[1], fields[2], "50"), (fields[2], "connection", "0")] {
                await page.run("""
                    (() => {
                      const at = document.getElementById('\(field)'), next = document.getElementById('\(next)');
                      at.focus(); at.value = '\(number)'; at.dispatchEvent(new Event('input', { bubbles: true }));
                      const steps = { down: () => next.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, buttons: 1 })), change: () => at.dispatchEvent(new Event('change', { bubbles: true })),
                        blur: () => at.blur(), focus: () => next.focus(), up: () => next.dispatchEvent(new PointerEvent('pointerup', { bubbles: true })), click: () => next.click() };
                      window.lost = false;
                      window.over = (async () => { for (const step of '\(order)'.split(' ')) { if (step === '-') await new Promise(go => setTimeout(go, 5)); else { if (!['change', 'blur'].includes(step) && !next.isConnected) window.lost = true; steps[step](); } } })();
                    })()
                    """)
                await page.house.settle(0.12)
                let lost = await page.run("window.lost") as? Bool
                XCTAssertEqual(lost, false, "\(order): \(next) was taken away")
            }
            XCTAssertEqual(levels(page, fields), [100, 50, 0], order)
            let there = await page.has("connect")
            XCTAssertTrue(there, order)
        }
    }

    // MARK: - A variable's value

    private func valueKey() async throws -> Hands {
        try await hands(["what": "variable", "variable": H.office, "value": "open", "lit": [["id": H.eastShade, "level": 100], ["id": H.westShade, "level": 100]]])
    }

    /// Half a value would be live on the key, and it would take "Lit when" with it.
    func testAHalfTypedValueIsntSaved() async throws {
        let hands = try await valueKey(), page = hands.page
        await page.run("window.typingPause = 60")
        await hands.click("value")
        await page.run("document.activeElement.select()")
        await hands.type("ope")
        await page.house.settle(0.3)
        XCTAssertEqual(page.settings["value"] as? String, "open")
        await hands.type("n ")
        await page.house.settle(0.3)
        await hands.tab()
        XCTAssertEqual(page.settings["value"] as? String, "open")
        XCTAssertEqual((page.settings["lit"] as? [Any])?.count, 2, "the same value again, with a space: nothing changed")
        await page.run("(() => { const at = document.getElementById('otherValue'); at.focus(); at.value = 'clo'; at.dispatchEvent(new Event('input')); })()")
        await page.house.settle(0.3)
        XCTAssertNil(page.settings["otherValue"])
        await page.click("set-open")
        XCTAssertEqual((page.settings["lit"] as? [Any])?.count, 2, "nor with its button")
        await hands.click("value")
        await page.run("document.activeElement.select()")
        await hands.type("shut")
        await hands.click("connection")
        XCTAssertEqual(page.settings["value"] as? String, "shut")
        XCTAssertNil(page.settings["lit"], "another value leaves the devices another way")
    }

    /// Choosing what is chosen already changes nothing.
    func testChoosingTheSameAgain() async throws {
        let left: [[String: Any]] = [["id": H.eastShade, "level": 100]]
        for (settings, id) in [(["what": "variable", "variable": H.office, "value": "open", "otherValue": "closed", "lit": left], H.office),
                               (["what": "group", "group": H.open, "lit": left], H.open),
                               (["devices": [H.lamp], "press": "level", "level": 40], H.lamp)] as [([String: Any], Int)] {
            let page = try await hands(settings).page
            await page.choose(id)
            XCTAssertEqual(page.settings as NSDictionary, settings as NSDictionary)
            let closed = await page.focused()
            XCTAssertEqual(closed, "thing", "and the list is gone")
        }
    }
}
