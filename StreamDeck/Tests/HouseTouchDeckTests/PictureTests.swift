import AppKit
import XCTest
@testable import IndigoHomeCore
@testable import HouseTouchDeck

/// The key and strip pictures. With KEY_PICTURES set to a folder, they are written there too, to be looked at.
@MainActor
final class PictureTests: XCTestCase {
    typealias H = TestHouse

    /// Every kind of face the plugin makes, by name, with those only a dial shows.
    private func faces() async -> [(String, KeyFace)] {
        let house = H()
        var out: [(String, KeyFace)] = []
        func add(_ name: String, _ settings: [String: Any]) {
            house.key(settings, name)
            out.append((name, house.face(name)))
        }
        let shades = [H.eastShade, H.westShade, H.northShade]
        add("light on 60", ["devices": [H.lamp]])
        add("switch off", ["devices": [H.plug]])
        add("light off key", ["devices": [H.lamp], "press": "off"])
        add("light brighter", ["devices": [H.lamp], "press": "brighter"])
        house.change(H.lamp, ["onState": .bool(false), "brightness": .number(0)])
        add("light off", ["devices": [H.lamp]])
        house.change(H.lamp, ["onState": .bool(true), "brightness": .number(100)])
        add("light full", ["devices": [H.lamp]])
        house.change(H.lamp, ["errorState": .string("no ack")])
        add("light silent", ["devices": [H.lamp]])
        add("lock", ["devices": [H.lock]])
        add("garage closed", ["devices": [H.door]])
        for (speed, level) in [(0, 0), (1, 33), (2, 67), (3, 100)] {
            house.change(H.fan, ["onState": .bool(level > 0), "speedLevel": .number(Double(level))])
            add("fan \(speed)", ["devices": [H.fan], "press": speed == 0 ? "toggle" : "nextSpeed"])
        }
        add("fan plain", ["devices": [H.plainFan]])
        add("temperature", ["devices": [H.outside]])
        add("power", ["devices": [H.meter], "press": "read"])
        add("no motion", ["devices": [H.motion]])
        add("battery low", ["devices": [H.motion], "reading": "battery"])
        house.change(H.motion, ["onState": .bool(true)])
        add("motion", ["devices": [H.motion]])
        add("shades down", ["devices": shades])
        add("shade down key", ["devices": [H.eastShade], "press": "off"])
        house.shades(50, 100, 100)
        add("one shade half", ["devices": [H.eastShade]])
        add("shades up", ["devices": shades])
        house.shades(0, 100, 100)
        add("shades mixed", ["devices": shades])
        for (state, heights) in [("open", [100, 100, 100]), ("normal", [51, 100, 100]), ("closed", [0, 0, 0])] {
            house.shades(heights[0], heights[1], heights[2])
            for name in ["open", "normal", "closed"] { add("office \(name), \(state)", PressTests.officeKey(name)) }
        }
        house.shades(51, 0, 0)
        add("half, others closed", ["what": "group", "group": H.normal, "lit": zip(shades, [51, 0, 0]).map { ["id": $0, "level": $1] }])
        house.shades(0, 0, 0)
        add("lamps", ["devices": [H.lamp, H.plug, H.ceiling]])
        add("group", ["what": "group", "group": H.lampsOn])
        add("scene", ["what": "group", "group": H.lampsOn, "lit": [["id": H.plug, "on": true], ["id": H.ceiling, "on": true]]])
        add("variable", ["what": "variable", "variable": H.guestMode, "value": "on", "otherValue": "off"])
        add("variable lit", ["what": "variable", "variable": H.guestMode, "value": "off"])
        add("shade variable", ["what": "variable", "variable": H.office, "value": "open"])
        add("shade variable lit", ["what": "variable", "variable": H.office, "value": "closed"])
        add("shade variable normal", ["what": "variable", "variable": H.office, "value": "normal"])
        add("shade variable, no value", ["what": "variable", "variable": H.office])
        add("choose", [:])
        // With icons of the person's own, off and on.
        house.change(H.lamp, ["errorState": .string("")])
        for lit in [false, true] {
            house.change(H.lamp, ["onState": .bool(lit), "brightness": .number(lit ? 100 : 0)])
            for name in ["ih.light.can", "ih.light.led8", "ih.light.string", "ih.light.porch", "ih.tree.large", "chandelier"] { add("icon \(name) \(lit)", ["devices": [H.lamp], "icon": name]) }
            house.shades(lit ? 51 : 0, lit ? 100 : 0, lit ? 100 : 0)
            add("icon office \(lit)", PressTests.officeKey("normal").merging(["icon": "curtains.closed"]) { $1 })
            add("icon calendar \(lit)", ["devices": [H.lamp], "icon": "calendar"])
        }
        house.shades(0, 0, 0)
        add("icon temperature", ["devices": [H.outside], "icon": "thermometer.sun"])
        add("icon power", ["devices": [H.meter], "press": "read", "icon": "washer"])
        add("icon battery", ["devices": [H.motion], "reading": "battery", "icon": "pawprint"])
        add("icon motion", ["devices": [H.motion], "icon": "figure.stand"])
        house.change(H.westShade, ["errorState": .string("no ack")])
        add("icon silent shades", ["devices": shades, "icon": "curtains.closed"])
        house.change(H.westShade, ["errorState": .string("")])
        house.change(H.plug, ["enabled": .bool(false)])
        add("disabled", ["devices": [H.plug]])
        house.change(H.plug, ["enabled": .bool(true)])
        add("unknown press", ["devices": [H.plug], "press": "explode"])
        add("missing", ["devices": [999], "lastName": "Old Lamp"])
        await house.press(house.key(["devices": shades], "moving"))
        out.append(("opening", house.face("moving")))
        house.change(H.westShade, ["errorState": .string("no ack")])
        add("office silent", PressTests.officeKey("closed"))
        house.change(H.westShade, ["errorState": .string("")])
        house.lose()
        add("office reconnecting", PressTests.officeKey("closed"))
        var face = out.first { $0.0 == "light full" }!.1
        face.link = .reconnecting
        out.append(("reconnecting", face))
        face.banner = .waiting
        out.append(("waiting", face))
        face.link = .offline
        face.lit = false
        face.state = "Offline"
        face.level = nil
        face.banner = nil
        out.append(("offline", face))
        face.banner = .notSent
        out.append(("not sent", face))
        face.banner = .unsure
        out.append(("not sure", face))
        var group = out.first { $0.0 == "group" }!.1
        group.banner = .sent
        out.append(("sent", group))
        var lock = out.first { $0.0 == "lock" }!.1
        lock.banner = .confirm("unlock")
        out.append(("confirm", lock))
        return out
    }

    func testPicturesHaveTheRightSizeAndNoGreen() async throws {
        let all = await faces()
        let folder = ProcessInfo.processInfo.environment["KEY_PICTURES"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        for (name, face) in all {
            for (kind, picture) in [("72", FaceDrawing.key(face, pixels: 72)), ("144", FaceDrawing.key(face, pixels: 144)), ("strip", FaceDrawing.strip(face))] {
                let data = try XCTUnwrap(picture)
                let image = try XCTUnwrap(NSBitmapImageRep(data: data))
                XCTAssertEqual(image.pixelsWide, kind == "strip" ? 200 : kind == "72" ? 72 : 144)
                for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                    for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
                        guard let color = image.colorAt(x: x, y: y) else { continue }
                        XCTAssertFalse(color.greenComponent > color.redComponent + 0.15 && color.greenComponent > color.blueComponent + 0.15, "green in \(name) \(kind)")
                    }
                }
            }
        }
        guard let folder else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func sheet(_ name: String, _ columns: Int, _ size: CGSize, _ scale: CGFloat, _ all: [(String, KeyFace)], _ draw: (KeyFace) -> Data?) throws {
            let gap: CGFloat = 8, cell = CGSize(width: size.width * scale + gap, height: size.height * scale + gap) as CGSize
            let rows = (all.count + columns - 1) / columns
            let data = FaceDrawing.picture(width: Int(cell.width) * columns, height: Int(cell.height) * rows, scale: 1) { context in
                context.setFillColor(CGColor(gray: 0.45, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 9999, height: 9999))
                for (index, (_, face)) in all.enumerated() {
                    guard let data = draw(face), let image = NSImage(data: data) else { continue }
                    let place = CGRect(x: CGFloat(index % columns) * cell.width + 4, y: CGFloat(index / columns) * cell.height + 4, width: size.width * scale, height: size.height * scale)
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                    image.draw(in: place, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            try XCTUnwrap(data).write(to: folder.appending(path: name))
        }
        let office = all.filter { $0.0.hasPrefix("office") && $0.0.contains(",") }
        for pixels in [144, 72] {
            try sheet("The three office keys, each lit in turn, \(pixels) pixels.png", 3, CGSize(width: pixels, height: pixels), 1, office) { FaceDrawing.key($0, pixels: pixels) }
        }
        let shown = office + all.filter { ["light on 60", "light off"].contains($0.0) } + all.filter { ["office reconnecting", "offline"].contains($0.0) }
        for cut in [true, false] {
            try sheet("Office keys and a lamp, \(cut ? "cut as in the app" : "uncut").png", 3, CGSize(width: 288, height: 288), 1, shown) { face in
                cut ? Self.cut(face) : FaceDrawing.key(face, pixels: 288)
            }
        }
        let cabinets = cabinetKeys()
        for pixels in [288, 72] {
            try sheet("Cabinet lights, off and on, \(pixels == 288 ? "cut as in the app" : "72 pixels").png", 3, CGSize(width: pixels, height: pixels), 1, cabinets) { pixels == 288 ? Self.cut($0) : FaceDrawing.key($0, pixels: pixels) }
        }
        let own = all.filter { $0.0.hasPrefix("icon ") || $0.0.hasPrefix("shade variable") || $0.0.hasPrefix("variable") }
        for pixels in [144, 72] { try sheet("Icons and variables, \(pixels) pixels.png", 8, CGSize(width: pixels, height: pixels), 1, own) { FaceDrawing.key($0, pixels: pixels) } }
        let numbers = [false, true].flatMap { lit in
            (1...8).map { count in
                var face = office[0].1
                (face.symbol, face.lit) = (.windows((0..<count).map { $0 % 2 == 0 ? 100 : 40 }), lit)
                return ("", face)
            }
        }
        try sheet("The most a key can hold, 144 pixels.png", 12, CGSize(width: 144, height: 144), 1, try await crowded().filter { $0.0.hasPrefix("crowded") }) { FaceDrawing.key($0, pixels: 144) }
        try sheet("One to eight shades, 144 pixels.png", 8, CGSize(width: 144, height: 144), 1, numbers) { FaceDrawing.key($0, pixels: 144) }
        try sheet("Keys at 144 pixels.png", 9, CGSize(width: 144, height: 144), 1, all) { FaceDrawing.key($0, pixels: 144) }
        try sheet("Keys at 72 pixels.png", 9, CGSize(width: 72, height: 72), 1, all) { FaceDrawing.key($0, pixels: 72) }
        try sheet("Dial strips.png", 5, CGSize(width: 200, height: 100), 1, all) { FaceDrawing.strip($0) }
    }

    /// A key as the Stream Deck app shows it, with its corners cut.
    private static func cut(_ face: KeyFace) -> Data? {
        guard let data = FaceDrawing.key(face, pixels: 288), let image = NSBitmapImageRep(data: data)?.cgImage else { return nil }
        let all = CGRect(x: 0, y: 0, width: 288, height: 288)
        return FaceDrawing.picture(width: 288, height: 288, scale: 1) { context in
            context.setFillColor(CGColor(gray: 0.18, alpha: 1))
            context.fill(all)
            context.addPath(CGPath(roundedRect: all, cornerWidth: FaceDrawing.corner * 2, cornerHeight: FaceDrawing.corner * 2, transform: nil))
            context.clip()
            context.translateBy(x: 0, y: 288)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: all)
        }
    }

    /// Two plugs and the group of both, with the icon for cabinet lights, off and then on.
    private func cabinetKeys() -> [(String, KeyFace)] {
        let house = H()
        return [false, true].flatMap { on in
            [(50, "Cabinet Lights", "Device Group"), (51, "Cabinet North", "Smart Plug"), (52, "Cabinet South", "Smart Plug")].map { id, name, model in
                house.add(id, name, "Relay", ["onState": .bool(on), "model": .string(model)])
                house.load()
                house.key(["devices": [id], "icon": "ih.light.shelf"], name)
                return ("icon \(name) \(on)", house.face(name))
            }
        }
    }

    /// From where to where, left to right and top to bottom, a key's symbol reaches: whatever isn't the ground, inside the
    /// border and above the words. In the pixels of a 144 picture.
    private func symbol(_ face: KeyFace) throws -> CGRect {
        let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(FaceDrawing.key(face, pixels: 144))))
        let ground = try XCTUnwrap(image.colorAt(x: 72, y: 8)), inside = CGPath(roundedRect: FaceDrawing.inside.insetBy(dx: 1, dy: 1), cornerWidth: 22, cornerHeight: 22, transform: nil)
        var found = CGRect.null
        for x in 8..<136 {
            for y in 8..<61 {
                guard inside.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)), let color = image.colorAt(x: x, y: y) else { continue }
                let away = abs(color.redComponent - ground.redComponent) + abs(color.greenComponent - ground.greenComponent) + abs(color.blueComponent - ground.blueComponent)
                if away > 0.15 { found = found.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        return found
    }

    /// The owner: no checkmark, and the shades in the middle of the key, however many, lit or not.
    func testTheSymbolIsInTheMiddleAndStaysThere() async throws {
        var all = await faces().filter { face in
            if case .reading = face.1.symbol { return false }
            return face.1.link == .live && face.1.banner == nil
        }
        for count in 1...10 {
            var face = try XCTUnwrap(all.first { $0.0 == "office open, open" }).1
            face.symbol = .windows((0..<count).map { $0 % 2 == 0 ? 100 : 40 })
            all.append(("\(count) windows", face))
        }
        for (name, face) in all {
            let here = try symbol(face)
            // The play triangle leans to the right by itself.
            XCTAssertEqual(here.midX, 72, accuracy: 2.5, "\(name): \(here)")
            guard face.lit != nil else { continue }
            for lit in [true, false] {
                for hint in [nil, "Wait"] {
                    var other = face
                    (other.lit, other.hint) = (lit, hint)
                    let there = try symbol(other)
                    for (a, b) in [(here.minX, there.minX), (here.maxX, there.maxX), (here.minY, there.minY), (here.maxY, there.maxY)] {
                        XCTAssertEqual(a, b, accuracy: 1, "\(name), lit \(lit), \(hint ?? "no hint")")
                    }
                }
            }
        }
    }

    /// What tells a lit key from others without its color: a white border all round, on the smallest keys too.
    func testALitKeyHasAPlainWhiteBorder() async throws {
        for (name, face) in await faces() where face.lit != nil && face.link == .live && face.banner == nil {
            let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(FaceDrawing.key(face, pixels: 72))))
            for at in 0..<72 {
                for (x, y) in [(at, 1), (at, 70), (1, at), (70, at)] {
                    let color = try XCTUnwrap(image.colorAt(x: x, y: y))
                    XCTAssertEqual(min(color.redComponent, color.greenComponent, color.blueComponent) > 0.95, face.lit == true, "\(name) at \(x), \(y)")
                }
            }
        }
    }

    private struct Pixels {
        let image: NSBitmapImageRep
        init(_ face: KeyFace) throws { image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(FaceDrawing.key(face, pixels: 288)))) }
        /// In the key's 144 points.
        func at(_ x: CGFloat, _ y: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            let color = image.colorAt(x: min(287, max(0, Int(x * 2))), y: min(287, max(0, Int(y * 2))))!
            return (color.redComponent, color.greenComponent, color.blueComponent)
        }
    }
    private static func away(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) -> CGFloat { max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) }

    /// Every kind of face, and the ones with the most on them: long words, eight windows, a hint, a bar, each lit and not.
    private func crowded() async throws -> [(String, KeyFace)] {
        var all = await faces()
        let long = "Wintergarten Illuminationwwwwwwwwwwww Northeasternmost", open = try XCTUnwrap(all.first { $0.0 == "office open, open" }).1
        for symbol in [KeyFace.Symbol.windows([0, 0]), .windows([0, 0, 0]), .windows(Array(repeating: 0, count: 8)), .system("gearshape.fill"), .fan(speed: 3, of: 3), .toggle(true)] {
            for (hint, level) in [(nil, nil), ("Wait for the windows", nil), (nil, 100)] as [(String?, Int?)] {
                for link in [KeyFace.Link.live, .offline, .reconnecting] {
                    var face = open
                    (face.symbol, face.hint, face.level, face.link, face.name, face.state) = (symbol, hint, level, link, long, "Wide open WWWWWW")
                    all.append(("crowded \(symbol) \(hint ?? "") \(level ?? -1) \(link)", face))
                    (face.name, face.hint) = ("", nil)
                    all.append(("crowded without a name \(symbol) \(link)", face))
                }
            }
        }
        var reading = open
        (reading.symbol, reading.name, reading.lit) = (.reading("-10,888.8", unit: "Kilowatt hours a day"), long, nil)
        all.append(("crowded reading", reading))
        (reading.icon, reading.symbol) = ("washer", .reading("-10,888.8", unit: ""))
        all.append(("crowded reading with an icon", reading))
        var confirm = reading
        confirm.banner = .confirm("unlock everything")
        all.append(("crowded question", confirm))
        return all.flatMap { name, face in
            guard let lit = face.lit else { return [(name, face)] }
            var other = face
            other.lit = !lit
            return [(name, face), (name + ", the other way", other)]
        }
    }

    /// As the Stream Deck app shows it, with its corners cut: the white ring is whole, and as wide round the corners as
    /// along the sides. Uncut, as on a real key, it is white to the edge.
    func testTheRingIsWholeAndEvenlyWideRoundTheCorners() async throws {
        for (name, face) in try await crowded() where face.lit == true {
            if case .confirm = face.banner { continue }
            let key = try Pixels(face), ring = key.at(72, 1)
            for cut in [28, FaceDrawing.corner, 30] as [CGFloat] {
                // Inward from the cut's edge, all the way round.
                let middle = 72 - cut
                for step in 0..<72 {
                    let angle = CGFloat(step) * .pi / 144
                    for (sx, sy) in [(1, 1), (1, -1), (-1, 1), (-1, -1)] as [(CGFloat, CGFloat)] {
                        var width: CGFloat = 0
                        while width < 20 {
                            let reach = cut - width - 0.25
                            guard Self.away(key.at(72 + sx * (middle + cos(angle) * reach), 72 + sy * (middle + sin(angle) * reach)), ring) < 0.25 else { break }
                            width += 0.25
                        }
                        XCTAssertEqual(width, FaceDrawing.border, accuracy: 0.8, "\(name), cut at \(cut), \(Int(angle * 180 / .pi)) degrees")
                        if abs(width - FaceDrawing.border) > 0.8 { return }
                    }
                }
            }
            for at in stride(from: 0.25, to: 144, by: 0.5) as StrideTo<CGFloat> {
                for (x, y) in [(at, 0.5), (at, 143.5), (0.5, at), (143.5, at), (at, 5), (at, 139), (5, at), (139, at)] {
                    XCTAssertLessThan(Self.away(key.at(x, y), ring), 0.05, "\(name) at \(x), \(y)")
                }
            }
        }
    }

    /// No symbol, word, bar or mark reaches the round corners or the border, lit or not.
    func testNothingCrossesTheRoundCorners() async throws {
        let inside = CGPath(roundedRect: FaceDrawing.inside.insetBy(dx: 1, dy: 1), cornerWidth: FaceDrawing.corner - FaceDrawing.border - 1, cornerHeight: FaceDrawing.corner - FaceDrawing.border - 1, transform: nil)
        for (name, face) in try await crowded() {
            var question = false
            if case .confirm = face.banner { question = true }
            let key = try Pixels(face), ring = key.at(72, 1)
            var blue = key.at(72, 8)
            if face.lit != true || question { blue = ring }
            var crossed: [CGPoint] = []
            for x in stride(from: 0.25, to: 144, by: 0.5) as StrideTo<CGFloat> {
                for y in stride(from: 0.25, to: 144, by: 0.5) as StrideTo<CGFloat> where !inside.contains(CGPoint(x: x, y: y)) {
                    // A banner's band lies across the whole key, between the corners.
                    if face.banner != nil, !question, (61...101).contains(y) { continue }
                    let color = key.at(x, y)
                    // Only the ring, the ground, and what lies between the two on their edge.
                    let part = Self.away(blue, ring) == 0 ? 0 : min(1, Self.away(color, ring) / Self.away(blue, ring))
                    let edge = (ring.0 + (blue.0 - ring.0) * part, ring.1 + (blue.1 - ring.1) * part, ring.2 + (blue.2 - ring.2) * part)
                    if Self.away(color, edge) > 0.06 { crossed.append(CGPoint(x: x, y: y)) }
                }
            }
            XCTAssertEqual(Array(crossed.prefix(3)), [], "\(name), lit \(String(describing: face.lit)): \(crossed.count)")
        }
    }

    /// Every symbol a key can ask for exists on this macOS, so none turns into a question mark.
    func testEverySymbolExists() {
        let names = DeviceStyle.allCases.flatMap { [$0.symbol(active: true), $0.symbol(active: false)] }
            + ["gearshape.fill", "hand.point.up.left", "ellipsis", "questionmark", "play.fill", "power", "power.circle.fill", "circle.lefthalf.filled", "number", "textformat",
               "minus", "exclamationmark.triangle", "wifi.exclamationmark", "paperplane.fill", "xmark", "hand.tap.fill"]
        for name in names {
            XCTAssertTrue(OwnSymbol.named(name) != nil || !name.hasPrefix("ih.") && NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, name)
        }
    }
}
