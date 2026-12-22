import WebKit
import XCTest
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// Choosing in the panel: lists that fill it, by folder, the larger window, and the icons.
@MainActor
final class ChooserTests: XCTestCase {
    typealias H = TestHouse
    typealias Page = PanelPageTests.Page

    override func setUp() async throws { Recent.forget(); Panel.hasWorked = true }
    override func tearDown() async throws {
        for name in ["houseNames", "houseGroupDevices"] { UserDefaults.standard.removeObject(forKey: name) }
        Recent.forget()
    }

    private func page(_ house: H, _ settings: [String: Any] = [:]) async throws -> Page {
        let page = try await Page(house, settings)
        addTeardownBlock { @MainActor in
            page.close()
            XCTAssertEqual(page.said.filter { $0.hasPrefix("ERROR") }, [])
        }
        return page
    }

    static let rooms = ["Attic", "Basement", "Blue Room", "Craft Room", "Dining Room", "Exercise Room", "Foyer", "Garage", "Great Room", "Guest Room", "Hallway", "Kitchen", "Laundry", "Library",
                        "Main Bedroom", "Mud Room", "Office", "Pantry", "Patio", "Porch", "Utility Room", "Yard"]

    /// About 300 devices in 22 folders, and the groups in folders of the same names.
    private func bigHouse() -> H {
        let house = H(connected: false)
        for (id, _) in house.devices { house.devices[id]?["folderId"] = .number(17) }
        let things = ["Ceiling Light", "Table Lamp", "Reading Lamp", "North Outlet", "South Outlet", "East Shade", "West Shade", "Fan", "Window Sensor", "Motion", "Temperature", "Closet Light", "Floor Lamp"]
        for (index, room) in Self.rooms.enumerated() where room != "Office" {
            for (number, thing) in things.enumerated() {
                let sensor = ["Window Sensor", "Motion", "Temperature"].contains(thing)
                house.add(1000 + index * 20 + number, "\(room) \(thing)", sensor ? "Sensor" : thing.contains("Light") || thing.contains("Lamp") || thing.contains("Shade") ? "Dimmer" : "Relay",
                          ["folderId": .number(Double(index + 1)), "onState": .bool(false)].merging(thing == "Temperature" ? ["sensorValue": .number(70), "supportsOnState": .bool(false)] : sensor ? [:] : ["brightness": .number(0)]) { $1 })
            }
        }
        house.load()
        house.connect()
        for kind in ["Device", "ActionGroup"] {
            house.indigo.receiveForTests(.object(["message": .string("refresh"), "objectType": .string("indigo.\(kind).Folder"),
                "list": .array(Self.rooms.enumerated().map { .object(["id": .number(Double($0.offset + 1)), "name": .string($0.element)]) })]))
        }
        house.engine.refresh()
        return house
    }

    private func shownRows(_ page: Page) async -> [String] {
        await page.run("[...document.querySelectorAll('[data-choice]')].map(one => one.lastChild.textContent)") as? [String] ?? []
    }

    func testTheListFillsThePanelByFolder() async throws {
        let house = bigHouse(), page = try await page(house)
        try await page.picture("2, a new key", whole: false)
        await page.click("what-device")
        // Nothing but the search and the list, and one scroll bar: the page's own.
        let other = await page.run("document.querySelectorAll('#panel > *').length + ' ' + [...document.querySelectorAll('#panel *')].filter(one => ['auto', 'scroll'].includes(getComputedStyle(one).overflowY)).length") as? String
        XCTAssertEqual(other, "1 0")
        let focus = await page.focused()
        XCTAssertEqual(focus, "thing-search")
        let folders = await page.run("[...document.querySelectorAll('.folder')].map(one => one.getAttribute('aria-label'))") as? [String] ?? []
        XCTAssertEqual(folders.count, 22)
        XCTAssertEqual(folders.first, "Attic, 13")
        let closed = await shownRows(page)
        XCTAssertEqual(closed, [], "all folded at first")
        try await page.picture("4, choosing a device, folders", whole: false)

        // Typing narrows at once: words in any order, also from the folder's name, every folder open.
        await page.type("thing-search", "lamp kitch")
        let found = await shownRows(page)
        XCTAssertEqual(found, ["Kitchen Floor Lamp", "Kitchen Reading Lamp", "Kitchen Table Lamp"])
        try await page.picture("4, choosing a device, searching", whole: false)
        await page.type("thing-search", "")

        await page.click("thing-folder-Office")
        let office = await shownRows(page)
        XCTAssertTrue(office.contains("Desk Lamp"), "\(office)")
        try await page.picture("4, choosing a device, the Office open", whole: false)
        await page.click("thing-\(H.lamp)")
        XCTAssertEqual(page.settings["devices"] as? [Int], [H.lamp])
        let back = await page.focused()
        XCTAssertEqual(back, "thing", "and back on the key's settings")

        // The next key starts where this one ended: what was chosen last, and the Office, open and first.
        page.close()
        let next = try await self.page(house)
        await next.click("what-device")
        let rows = await shownRows(next), first = await next.run("document.querySelector('.folder').id") as? String
        XCTAssertEqual(rows.first, "Desk Lamp")
        XCTAssertEqual(first, "thing-folder-Office")
        XCTAssertTrue(rows.contains("Office West Shade"))
        try await next.picture("4, choosing for the next key", whole: false)
        // Also for action groups: their folder of the same name isn't there, so nothing is forced.
        await next.click("thing-done")
        await next.click("what-group")
        let groups = await shownRows(next)
        XCTAssertTrue(groups.contains("Office Shades Open"), "\(groups)")
    }

    func testKeysAlone() async throws {
        let house = bigHouse(), page = try await page(house)
        await page.click("what-device")
        await page.type("thing-search", "garage lamp")
        await page.run("document.getElementById('thing-search').focus()")
        await page.key("ArrowDown")
        var at = await page.run("document.activeElement.innerText.trim()") as? String
        XCTAssertEqual(at, "Garage Floor Lamp")
        await page.key("ArrowRight")
        at = await page.run("document.activeElement.innerText.trim()") as? String
        XCTAssertEqual(at, "Garage Reading Lamp")
        let stops = await page.run("document.querySelectorAll('.choices [tabindex=\"0\"]').length") as? Int
        XCTAssertEqual(stops, 1, "one stop for Tab")
        await page.key("ArrowUp")
        let up = await page.focused()
        XCTAssertEqual(up, "thing-search")
        // Return takes the first one found.
        await page.key("Enter")
        XCTAssertEqual(page.settings["lastName"] as? String, "Garage Floor Lamp")
        // Escape goes back and changes nothing.
        await page.click("thing")
        await page.key("Escape")
        let gone = await page.has("thing-search"), back = await page.focused()
        XCTAssertFalse(gone)
        XCTAssertEqual(back, "thing")
        XCTAssertEqual(page.settings["lastName"] as? String, "Garage Floor Lamp")
        // Return without a search takes nothing by mistake.
        await page.click("thing")
        await page.key("Enter")
        let open = await page.has("thing-search")
        XCTAssertTrue(open)
    }

    func testNewsDoesntMoveTheListWhileChoosing() async throws {
        let house = bigHouse(), page = try await page(house, ["devices": [H.lamp], "press": "off"])
        await page.click("several")
        await page.click("thing-folder-Attic")
        await page.run("window.scrollTo(0, 120)")
        for number in 0..<3 { house.change(1000 + number, ["onState": .bool(true)]); house.engine.refresh(); await page.pass() }
        await page.click("thing-1000")
        let scrolled = await page.run("window.scrollY") as? Double
        XCTAssertEqual(scrolled ?? 0, 120, accuracy: 1)
        XCTAssertEqual(page.settings["devices"] as? [Int], [H.lamp, 1000])
        await page.click("thing-1000")
        XCTAssertEqual(page.settings["devices"] as? [Int], [H.lamp])
    }

    // MARK: - The larger window

    func testTheLargerWindow() async throws {
        let house = bigHouse(), page = try await page(house)
        await page.click("what-device")
        await page.click("larger")
        let window = try XCTUnwrap(page.larger)
        func there(_ script: String) async -> Any? { try? await window.evaluateJavaScript(script) }
        for _ in 0..<60 where await there("document.getElementById('thing-search') !== null") as? Bool != true { await house.settle(0.05) }
        let focus = await there("document.activeElement.id") as? String
        XCTAssertEqual(focus, "thing-search")
        _ = await there("document.getElementById('thing-folder-Kitchen').click()")
        try await page.picture("5, the larger window", whole: false, of: window)
        let still = await page.has("thing-search")
        XCTAssertTrue(still, "the list in the panel stays")
        _ = await there("document.getElementById('thing-1220').click()")
        await page.pass()
        XCTAssertEqual(page.settings["devices"] as? [Int], [1220])
        let open = await page.has("thing-search")
        XCTAssertFalse(open)
        for _ in 0..<40 where page.larger != nil { await house.settle(0.05) }
        XCTAssertNil(page.larger, "it goes once something is chosen")
    }

    func testWithoutAWindowTheListGoesOn() async throws {
        let house = bigHouse(), page = try await page(house)
        page.opensWindows = false
        await page.click("what-device")
        await page.click("larger")
        await house.settle(0.1)
        let words = await page.words()
        XCTAssertTrue(words.contains("No window opened"), words)
        await page.type("thing-search", "kitchen fan")
        await page.click("thing-1227")
        XCTAssertEqual(page.settings["devices"] as? [Int], [1227])
    }

    /// Closed with its own red button: no word comes from it, and the button is back.
    func testTheLargerWindowClosedByItself() async throws {
        let house = bigHouse(), page = try await page(house)
        await page.click("what-device")
        for _ in 0..<2 {
            await page.click("larger")
            let window = try XCTUnwrap(page.larger)
            for _ in 0..<60 where await page.run("ui.window") as? String != "open" { await house.settle(0.05) }
            var there = await page.has("larger")
            XCTAssertFalse(there)
            _ = try? await window.evaluateJavaScript("setTimeout(() => window.close(), 0)")
            for _ in 0..<60 where await !page.has("larger") { await house.settle(0.05) }
            there = await page.has("larger")
            XCTAssertTrue(there)
        }
        await page.click("thing-folder-Attic")
        await page.click("thing-1000")
        XCTAssertEqual(page.settings["devices"] as? [Int], [1000])
    }

    /// Only the two windows of one panel listen to each other.
    func testWordsFromElsewhereAreNotHeard() async throws {
        let house = bigHouse(), page = try await page(house)
        await page.click("what-device")
        // From the page itself and from a frame in it, without a larger window and with one.
        let strangers = """
            (() => {
              const frame = document.body.appendChild(document.createElement('iframe')), script = frame.contentDocument.createElement('script');
              script.textContent = "for (const words of [{ pick: 1000 }, { close: true }]) parent.postMessage({ houseTouch: words }, '*');";
              frame.contentDocument.body.append(script);
              for (const words of [{ pick: 1000 }, { close: true }]) window.postMessage({ houseTouch: words }, '*');
            })()
            """
        await page.run(strangers)
        await page.pass()
        XCTAssertNil(page.settings["devices"])
        var open = await page.has("thing-search")
        XCTAssertTrue(open)

        await page.click("larger")
        let window = try XCTUnwrap(page.larger)
        func there(_ script: String) async -> Any? { try? await window.evaluateJavaScript(script) }
        for _ in 0..<60 where await there("document.getElementById('thing-search') !== null") as? Bool != true { await house.settle(0.05) }
        await page.run(strangers)
        await page.pass()
        XCTAssertNil(page.settings["devices"])
        open = await page.has("thing-search")
        XCTAssertTrue(open)

        _ = await there("window.postMessage({ houseTouch: { list: { ...list, name: 'Strange', items: [] } } }, '*'); window.postMessage({ houseTouch: { close: true } }, '*'); 1")
        await house.settle(0.2)
        XCTAssertNotNil(page.larger, "not closed by itself")
        let title = await there("document.title") as? String
        XCTAssertEqual(title, "Device")
    }

    // MARK: - Icons

    func testChoosingAnIcon() async throws {
        let house = H(), page = try await page(house, ["devices": [H.lamp]])
        let words = await page.words()
        XCTAssertTrue(words.contains("Automatic"), words)
        await page.click("icon")
        await page.click("ready-more")
        let count = await page.run("document.querySelectorAll('[data-choice]').length") as? Int
        XCTAssertEqual(count, IconLibrary.groups.flatMap(\.icons).count + 1)
        let groups = await page.run("[...document.querySelectorAll('section')].map(one => one.getAttribute('aria-label')).slice(1)") as? [String]
        XCTAssertEqual(groups, IconLibrary.groups.map(\.name))
        let label = await page.run("document.getElementById('icon-lightbulb').getAttribute('aria-label')") as? String
        XCTAssertEqual(label, "lightbulb, with an on shape")
        try await page.picture("7, the icons", whole: false)
        try await page.picture("7, all icons")
        // On the key at once, and the grid stays, to look at another.
        await page.click("icon-ih.light.can")
        XCTAssertEqual(page.settings["icon"] as? String, "ih.light.can")
        XCTAssertEqual(house.face("panel").symbol, .system("ih.light.can.lit"))
        await page.type("icon-search", "panic")
        let found = await page.run("[...document.querySelectorAll('[data-choice]')].map(one => one.id)") as? [String] ?? []
        XCTAssertTrue(found.contains("icon-light.beacon.max"), "\(found)")
        XCTAssertEqual(found.count, 7)
        try await page.picture("7, searching the icons", whole: false)
        await page.type("icon-search", "")
        await page.click("icon-star")
        XCTAssertEqual(house.face("panel").symbol, .system("star.fill"))
        await page.click("icon-done")
        try await page.picture("3, a device with an icon")
        // One from the grid shows by its name.
        let label2 = await page.run("document.getElementById('icon').getAttribute('aria-label')") as? String
        XCTAssertEqual(label2, "Icon: star. Change")
        await page.click("icon")
        await page.click("ready-more")
        await page.click("icon-auto")
        XCTAssertNil(page.settings["icon"])
        XCTAssertEqual(house.face("panel").symbol, .system("lamp.table.fill"))
        // The pictures are one file, loaded once; nothing of them goes through Stream Deck's messages.
        let sent = house.deck.events("sendToPropertyInspector").map { String(describing: $0).count }.max() ?? 0
        XCTAssertLessThan(sent, 12_000)
        let images = await page.run("new Set([...document.querySelectorAll('.picture')].map(one => getComputedStyle(one).backgroundImage)).size") as? Int
        XCTAssertEqual(images, 1)
    }

    private func shortList(_ page: Page) async -> [String] { await page.run("[...document.querySelectorAll('#ready button')].map(one => one.lastChild.textContent)") as? [String] ?? [] }

    /// A few pictures in plain words, each with its picture; the owner's cabinet lights hang on plugs and showed as such.
    func testTheShortListOfIcons() async throws {
        let house = withPlugin()
        house.add(51, "Study Cabinet North", "Relay", ["onState": .bool(true), "model": .string("Smart Plug")])
        house.load()
        await house.settle(0.1)
        house.engine.refresh()
        let page = try await page(house, ["devices": [51]])
        XCTAssertEqual(house.face("panel").symbol, .system("poweroutlet.type.b.fill"))
        var words = await page.words()
        XCTAssertTrue(words.contains("Guessed. “What is this?” in House Touch sets every key."), words)
        page.web.frame.size.width = 365
        await page.pass()
        let lines = await page.run("[...document.querySelectorAll('.note')].find(one => one.textContent.startsWith('Guessed')).getBoundingClientRect().height") as? Double ?? 99
        XCTAssertLessThan(lines, 20, "one line")
        await page.click("icon")
        let list = await shortList(page)
        XCTAssertEqual(list, ["Automatic", "Lamp", "Ceiling Light", "Cabinet or Shelf Lights", "String Lights", "Porch Light", "Christmas Tree", "Outlet", "Switch", "Fan", "Heater", "Shade", "TV", "More Icons…"])
        let drawn = await page.run("[...document.querySelectorAll('#ready button')].slice(1, -1).every(one => one.querySelectorAll('.picture').length === 2)") as? Bool
        XCTAssertEqual(drawn, true, "each off and on")
        try await page.picture("10, the short list of icons", whole: false)
        try await page.picture("10, the short list of icons, the whole page")
        // With the keyboard: to the third, taken, and back on the button.
        var focus = await page.focused()
        XCTAssertEqual(focus, "ready-auto")
        for _ in 0..<3 { await page.key("ArrowRight") }
        focus = await page.focused()
        XCTAssertEqual(focus, "ready-ih.light.shelf")
        await page.click("ready-ih.light.shelf")
        XCTAssertEqual(page.settings as NSDictionary, ["devices": [51], "icon": "ih.light.shelf"] as NSDictionary, "only the icon")
        XCTAssertEqual(house.face("panel").symbol, .system("ih.light.shelf.lit"))
        XCTAssertEqual(house.orders, [])
        focus = await page.focused()
        XCTAssertEqual(focus, "icon")
        let label = await page.run("document.getElementById('icon').getAttribute('aria-label')") as? String
        XCTAssertEqual(label, "Icon: Cabinet or Shelf Lights. Change")
        words = await page.words()
        XCTAssertFalse(words.contains("Guessed."), "the key's own icon is no guess")
        XCTAssertFalse(words.contains("Christmas Tree"), "the list is gone")
        try await page.picture("10, cabinet lights chosen")
        // Escape leaves it as it was.
        await page.click("icon")
        await page.key("Escape")
        focus = await page.focused()
        XCTAssertEqual(focus, "icon")
        XCTAssertEqual(page.settings["icon"] as? String, "ih.light.shelf")
        // In the grid too, by the same words.
        await page.click("icon")
        await page.click("ready-more")
        await page.type("icon-search", "cabinet or shelf")
        let found = await page.has("icon-ih.light.shelf")
        XCTAssertTrue(found)
        await page.click("icon-done")
        await page.click("icon")
        await page.click("ready-auto")
        XCTAssertNil(page.settings["icon"])
    }

    func testTheShortListFitsTheKey() async throws {
        let house = H()
        for (settings, first) in [(["devices": [H.eastShade]], "Shade"), (["devices": [H.lock]], "Door"), (["devices": [H.outside]], "Temperature"), (["devices": [H.lamp]], "Lamp"),
                                  (["what": "group", "group": H.open], "Shades"), (["what": "variable", "variable": H.guestMode], "Shades")] as [([String: Any], String)] {
            let page = try await page(house, settings)
            await page.click("icon")
            let list = await shortList(page)
            XCTAssertEqual(list.dropFirst().first, first)
            XCTAssertLessThanOrEqual(list.count, 14)
            let words = await page.words()
            XCTAssertFalse(words.contains("Guessed."), "without the House Touch plugin nobody could say it")
            page.close()
        }
        // Every one of them is in the library, so a key keeps it, and is offered once.
        for list in [ReadyIcons.power, ReadyIcons.shade, ReadyIcons.door, ReadyIcons.sensor, ReadyIcons.group, ReadyIcons.variable] {
            XCTAssertEqual(list.filter { !IconLibrary.contains($0.icon) }, [])
            XCTAssertEqual(Set(list.map(\.words)).count, list.count)
        }
        XCTAssertEqual(ReadyIcons.power.filter { IconLibrary.shape($0.icon, active: true) == $0.icon }, [], "off and on differ")
    }

    func testAnIconThisVersionDoesntKnowStaysWithTheKey() async throws {
        let house = H(), page = try await page(house, ["devices": [H.lamp], "icon": "from.a.newer.version"])
        let label = await page.run("document.getElementById('icon').getAttribute('aria-label')") as? String
        XCTAssertEqual(label, "Icon: Automatic. Change")
        await page.type("name", "Mine")
        XCTAssertEqual(page.settings["icon"] as? String, "from.a.newer.version", "for the version that knows it")
    }

    // MARK: - How wide the panel is

    /// Stream Deck's panel is some 365 points wide, and as wide as the window lets it be: nothing reaches past its edge.
    func testNothingIsWiderThanThePanel() async throws {
        let long = "Office East Shades by the Window toward the Garden and the Neighbors’ Extraordinarilylongunbrokenname"
        func check(_ page: Page, _ name: String) async throws {
            for width in [300, 365, 800] as [CGFloat] {
                page.web.frame.size.width = width
                for _ in 0..<40 where await page.run("innerWidth") as? Double != width { await page.house.settle(0.02) }
                let past = await page.run("""
                    [document.documentElement.scrollWidth > innerWidth && 'the page scrolls sideways', ...[...document.body.querySelectorAll('*')].filter(one => one.getClientRects().length && !one.closest('.picture') && (one.getBoundingClientRect().right > innerWidth - 11 && !one.matches('.head, main > .head') || one.getBoundingClientRect().left < 0)).map(one => `${one.tagName}.${one.className}#${one.id} to ${one.getBoundingClientRect().right}`)].filter(Boolean).slice(0, 6)
                    """) as? [String]
                XCTAssertEqual(past, [], "\(name), \(Int(width)) wide")
                // Nor cut off without saying so.
                let cut = await page.run("[...document.querySelectorAll('button, button span, label > span, .note, .status')].filter(one => one.scrollWidth > one.clientWidth + 1 && one.clientWidth && getComputedStyle(one).textOverflow !== 'ellipsis').map(one => one.className + '#' + one.id + ' ' + one.textContent).slice(0, 6)") as? [String]
                XCTAssertEqual(cut, [], "\(name), \(Int(width)) wide, cut off")
                // Nor does anything run over what is below it.
                let over = await page.run("""
                    [...document.querySelectorAll('main, main *')].filter(one => !one.closest('.head, .picture, select, details:not([open])')).flatMap(one => [...one.children].flatMap((child, at, all) => {
                      const here = child.getBoundingClientRect(), next = all[at + 1]?.getBoundingClientRect(), inner = one.getBoundingClientRect();
                      return here.height && (here.bottom > inner.bottom + 1 || next?.height && next.left < here.right - 1 && next.right > here.left + 1 && next.top < here.bottom - 1) ? [`${child.tagName}.${child.className}#${child.id} ${here.top}-${here.bottom} in ${inner.bottom}, next ${next?.top}`] : [];
                    })).slice(0, 6)
                    """) as? [String]
                XCTAssertEqual(over, [], "\(name), \(Int(width)) wide, over what is below")
                if width == 365 { try await page.picture("365 wide, \(name)", whole: !name.contains("choosing") && !name.contains("icons")) }
            }
            page.web.frame.size.width = 800
        }
        let house = withPlugin(groups: #"{"groups":{"101":[13,11,12],"103":[1,2]}}"#, shades: #"{"variables":{"officeDesiredShadeState":{"open":[11,12],"closed":[11,12],"mixed":[]}},"rooms":{}}"#)
        for (id, name) in [(H.eastShade, long), (H.westShade, "Office West Shades"), (H.northShade, "Office Hall Shade")] { house.change(id, ["name": .string(name)]) }
        await house.settle(0.1)
        house.engine.refresh()
        let group = try await page(house, ["what": "group", "group": H.open, "lit": [H.eastShade, H.northShade, H.westShade].map { ["id": $0, "level": 0] }])
        try await check(group, "an action group")
        await group.click("thing")
        try await check(group, "choosing an action group")
        await group.click("thing-done")
        await group.click("lit")
        try await check(group, "choosing what it goes by")
        await group.click("lit-done")
        await group.click("icon")
        try await check(group, "a group's short list")
        await group.click("ready-more")
        try await check(group, "the icons")
        await group.type("icon-search", "light")
        try await check(group, "the icons found")
        await group.click("icon-done")
        await group.run("document.getElementById('fill').open = true")
        try await check(group, "many keys quickly")
        await group.click("connection")
        try await check(group, "the connection")
        await group.click("forget")
        try await check(group, "forgetting the connection")
        group.close()
        for (name, settings) in [("a new key", [:]), ("a shade", ["devices": [H.eastShade], "press": "level"]), ("several devices", ["devices": [H.eastShade, H.westShade]]), ("a lamp", ["devices": [H.lamp], "press": "level"]),
                                 ("a variable", ["what": "variable", "variable": H.office, "value": "closed", "otherValue": "open"]), ("a variable without a value", ["what": "variable", "variable": H.office])] as [(String, [String: Any])] {
            let one = try await page(house, settings)
            try await check(one, name)
            one.close()
        }
        let big = try await page(bigHouse(), ["devices": [1000]])
        await big.click("thing")
        try await check(big, "choosing a device")
    }

    // MARK: - What says whether a key is lit

    /// At night: the group's shades are there to be filled in, and nothing has to move.
    func testTheOfficeKeyWithoutMovingAnything() async throws {
        let house = withPlugin(groups: #"{"groups":{"101":[13,11,12],"103":[1,2]}}"#)
        await house.settle(0.1)
        let page = try await page(house, ["what": "group", "group": H.open])
        XCTAssertNil(house.face("panel").lit)
        var words = await page.words()
        XCTAssertTrue(words.contains("can’t show yet"), words)
        XCTAssertTrue(words.contains("Only reads them. Nothing moves."), words)
        let empty = await page.run("[...document.querySelectorAll('.fields label')].map(one => one.innerText.trim() + '=' + one.querySelector('input').value + '/' + one.querySelector('input').placeholder)") as? [String]
        XCTAssertEqual(empty, ["Office East Shade %=/now 0", "Office North Shade %=/now 0", "Office West Shade %=/now 0"])
        try await page.picture("6, an action group to fill in", whole: false)
        for shade in [H.eastShade, H.westShade, H.northShade] { await page.type("lit-at-\(shade)", "100") }
        XCTAssertEqual((page.settings["lit"] as? [[String: Any]])?.compactMap { $0["level"] as? Int }, [100, 100, 100])
        XCTAssertEqual(house.face("panel").symbol, .windows([100, 100, 100]))
        XCTAssertEqual(house.face("panel").lit, false)
        XCTAssertEqual(house.orders, [], "nothing was sent")
        try await page.picture("6, an action group filled in")
        words = await page.words()
        XCTAssertFalse(words.contains("can’t show yet"), words)
        house.shades(100, 100, 100)
        XCTAssertEqual(house.face("panel").lit, true)
        // Emptied, one doesn't count any more.
        await page.type("lit-at-\(H.northShade)", "")
        XCTAssertEqual((page.settings["lit"] as? [[String: Any]])?.compactMap { $0["id"] as? Int }, [H.eastShade, H.westShade])
        page.close()

        // Lamps and outlets: on, off, or not counted.
        let lamps = try await self.page(house, ["what": "group", "group": H.lampsOn])
        await lamps.type("lit-at-\(H.plug)", "true")
        XCTAssertEqual((lamps.settings["lit"] as? [[String: Any]])?.first?["on"] as? Bool, true)
        await lamps.type("lit-at-\(H.plug)", "")
        XCTAssertNil(lamps.settings["lit"])
        await lamps.click("now")
        XCTAssertEqual((lamps.settings["lit"] as? [[String: Any]])?.compactMap { $0["id"] as? Int }, [H.lamp, H.plug])
        XCTAssertEqual(house.orders, [])
    }

    func testAVariableSaysPlainlyThatItHasNoValue() async throws {
        let house = withPlugin(shades: #"{"variables":{"officeDesiredShadeState":{"open":[11,12],"closed":[11,12],"mixed":[]}},"rooms":{}}"#)
        await house.settle(0.1)
        let page = try await page(house)
        await page.click("what-variable")
        await page.click("thing-\(H.office)")
        var words = await page.words()
        XCTAssertTrue(words.contains("No value yet"), words)
        let values = await page.run("[...document.querySelectorAll('[id^=set-]')].map(one => one.innerText)") as? [String]
        XCTAssertEqual(values, ["open", "closed"], "with a click instead of typing")
        try await page.picture("8, a variable without a value", whole: false)
        await page.click("set-closed")
        XCTAssertEqual(page.settings["value"] as? String, "closed")
        XCTAssertEqual(house.face("panel").lit, true)
        words = await page.words()
        XCTAssertFalse(words.contains("No value yet"), words)
        // The shades themselves can say it, and another value starts without them.
        await page.click("now")
        XCTAssertEqual((page.settings["lit"] as? [[String: Any]])?.compactMap { $0["level"] as? Int }, [0, 0])
        try await page.picture("8, a shade variable")
        await page.click("set-open")
        XCTAssertNil(page.settings["lit"])
        XCTAssertEqual(house.face("panel").lit, false)
        XCTAssertEqual(house.orders, [])
        XCTAssertFalse(page.said.joined().contains("ERROR"))
    }

    /// Clicking another key takes the panel away: a value typed last must not be lost with it.
    func testAValueTypedLastIsSaved() async throws {
        let house = H(), page = try await page(house, ["what": "variable", "variable": H.guestMode])
        await page.run("(() => { const at = document.getElementById('value'); at.focus(); at.value = 'on'; at.dispatchEvent(new Event('input')); })()")
        XCTAssertNil(page.settings["value"])
        await page.run("window.dispatchEvent(new Event('pagehide'))")
        await house.settle(0.05)
        XCTAssertEqual(page.settings["value"] as? String, "on")
        await page.run("(() => { const at = document.getElementById('name'); at.focus(); at.value = 'Guests'; at.dispatchEvent(new Event('input')); window.dispatchEvent(new Event('pagehide')); })()")
        await house.settle(0.05)
        XCTAssertEqual(page.settings["name"] as? String, "Guests")
    }
}
