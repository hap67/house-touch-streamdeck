import AppKit
import CoreText

/// Draws faces as PNG pictures, off screen. Blue against red and yellow, never green, and the shape always changes too.
enum FaceDrawing {
    /// A square key. Stream Deck's keys are 72 points, or 144 pixels; a Virtual Stream Deck on a sharp screen shows
    /// larger keys, so it is sent twice that.
    static func key(_ face: KeyFace, pixels: Int) -> Data? {
        picture(width: pixels, height: pixels, scale: CGFloat(pixels) / 144) { draw(key: face, in: $0) }
    }

    /// One dial's part of the strip: 200 by 100.
    static func strip(_ face: KeyFace) -> Data? {
        picture(width: 200, height: 100, scale: 1) { draw(strip: face, in: $0) }
    }

    // MARK: - Colors

    private static let page = CGColor(gray: 0.07, alpha: 1)
    private static let white = CGColor(gray: 1, alpha: 1)
    private static let soft = CGColor(gray: 0.80, alpha: 1)
    private static let yellow = CGColor(srgbRed: 1.0, green: 0.80, blue: 0.20, alpha: 1)
    private static let blue = CGColor(srgbRed: 0.16, green: 0.42, blue: 0.90, alpha: 1)
    private static let paleBlue = CGColor(srgbRed: 0.60, green: 0.78, blue: 1.0, alpha: 1)
    private static let red = CGColor(srgbRed: 0.84, green: 0.18, blue: 0.16, alpha: 1)
    private static let offFill = CGColor(gray: 0.23, alpha: 1)
    private static let ink = CGColor(gray: 0.08, alpha: 1)

    private static func fill(_ tone: KeyFace.Tone) -> CGColor {
        switch tone {
        case .lit: return yellow
        case .on: return blue
        case .off: return offFill
        case .problem: return red
        }
    }

    private static func ink(_ tone: KeyFace.Tone) -> CGColor {
        switch tone {
        case .lit: return ink
        case .on, .problem: return white
        case .off: return CGColor(gray: 0.86, alpha: 1)
        }
    }

    // MARK: - Key

    private static let dark = CGColor(gray: 0.17, alpha: 1)

    /// The Stream Deck app shows keys with their corners cut round, 28 to 30 of 144 (measured in its window).
    static let corner: CGFloat = 29
    static let border: CGFloat = 6
    /// Inside the border, whose width stays the same round the corner. Everything on a key keeps within this, lit or not.
    static let inside = CGRect(x: 0, y: 0, width: 144, height: 144).insetBy(dx: border, dy: border)

    private static func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// A key that lights up is blue all over, with a white border, or dark gray without one. The border is the
    /// sign that doesn't depend on color. `round`: a key, whose corners the app cuts; a dial's strip isn't cut.
    private static func ground(_ face: KeyFace, _ size: CGSize, round: Bool, _ context: CGContext) {
        context.setFillColor(face.lit.map { $0 ? (round ? white : blue) : dark } ?? page)
        context.fill(CGRect(origin: .zero, size: size))
        guard face.lit == true else { return }
        if round {
            // White to the edge, so that nothing is missing on a real key either, where nothing is cut.
            context.setFillColor(blue)
            context.addPath(rounded(inside, corner - border))
            context.fillPath()
        } else {
            context.setStrokeColor(white)
            context.setLineWidth(border)
            context.stroke(CGRect(origin: .zero, size: size).insetBy(dx: border / 2, dy: border / 2))
        }
    }

    private static func draw(key face: KeyFace, in context: CGContext) {
        context.setFillColor(page)
        context.fill(CGRect(x: 0, y: 0, width: 144, height: 144))
        context.saveGState()
        if face.link != .live { context.setAlpha(0.42) }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        ground(face, CGSize(width: 144, height: 144), round: true, context)
        plain(key: face, context)
        context.endTransparencyLayer()
        context.restoreGState()
        if face.link != .live {
            // On a dark spot of its own: a row of windows reaches this far.
            context.setFillColor(CGColor(gray: 0, alpha: 0.75))
            context.fillEllipse(in: CGRect(x: 103, y: 11, width: 30, height: 30))
        }
        link(face.link, at: CGPoint(x: 118, y: 26), size: 21, context)
        banner(face.banner, in: CGRect(x: 0, y: 0, width: 144, height: 144), face, context)
    }

    private static func plain(key face: KeyFace, _ context: CGContext) {
        let hasHint = face.hint != nil, quiet = face.lit == true ? white : soft
        switch face.symbol {
        case .reading(let value, let unit):
            // The person's icon goes above the figures, which then are a little smaller but keep the whole width.
            if let icon = face.icon { symbol(icon, in: CGRect(x: 42, y: 10, width: 60, height: 25), color: soft, context) }
            text(value, in: face.icon == nil ? CGRect(x: 9, y: 26, width: 126, height: 44) : CGRect(x: 9, y: 35, width: 126, height: 36),
                 size: face.icon == nil ? 44 : 38, least: 22, weight: .bold, color: white, context)
            text(unit, in: CGRect(x: 24, y: 8, width: 96, height: 20), size: 17, least: 12, weight: .medium, color: soft, context)
        default:
            // In the middle, and the same with and without a hint, so nothing moves when the key lights up or says "Wait".
            // Several windows take the width that the round corners leave.
            let width: CGFloat = severalWindows(face) ? 112 : 70
            draw(tile: CGRect(x: 72 - width / 2, y: 12, width: width, height: 50), face, context)
        }
        // With nothing under it, the state takes all the room there is.
        let bar = face.level != nil && !hasHint, alone = face.name.isEmpty && !hasHint && !bar
        text(face.state, in: CGRect(x: 12, y: hasHint ? 63 : 69, width: 120, height: alone ? 58 : hasHint ? 25 : 32), size: hasHint ? 23 : 27, least: 14, weight: .bold, color: white,
             lines: alone ? 2 : 1, context)
        if let hint = face.hint {
            text(hint, in: CGRect(x: 12, y: 87, width: 120, height: 21), size: 18, least: 13, weight: .semibold, color: face.lit == true ? white : paleBlue, context)
        }
        if bar, let level = face.level { self.bar(level, face, in: CGRect(x: 16, y: 101, width: 112, height: 5), context) }
        if !face.ownTitle {
            // Between the round corners at the bottom.
            let one = hasHint || bar, top: CGFloat = one ? 108 : 101
            text(face.name, in: CGRect(x: 15, y: top, width: 114, height: 134 - top), size: 19, least: 13, weight: .medium, color: quiet, lines: one ? 1 : 2, context)
        }
    }

    private static func draw(tile: CGRect, _ face: KeyFace, _ context: CGContext) {
        if case .windows(let heights) = face.symbol {
            windows(heights, trouble: face.tone == .problem, plain: face.lit.map { $0 ? 1 : 0.66 }, in: tile, context)
            return
        }
        if face.lit != nil, face.tone != .problem {
            // The whole key is the tile. A lamp that is on is yellow on either ground.
            let color = face.tone == .lit ? yellow : face.lit == true || face.tone == .on ? white : CGColor(gray: 0.70, alpha: 1)
            switch face.symbol {
            case .system(let name): symbol(name, in: tile.insetBy(dx: 4, dy: 2), color: color, context)
            case .fan(let speed, let count): fan(speed, of: count, in: tile.insetBy(dx: 6, dy: 2), color: color, context)
            case .toggle(let on): toggle(on, in: tile.insetBy(dx: 2, dy: 6), color: color, context)
            default: break
            }
            return
        }
        let shape = CGPath(roundedRect: tile, cornerWidth: 15, cornerHeight: 15, transform: nil)
        context.setFillColor(fill(face.tone))
        context.addPath(shape)
        context.fillPath()
        let inner = tile.insetBy(dx: 9, dy: 7)
        switch face.symbol {
        case .system(let name): symbol(name, in: inner, color: ink(face.tone), context)
        case .fan(let speed, let count): fan(speed, of: count, in: inner, color: ink(face.tone), context)
        case .toggle(let on): toggle(on, in: inner, color: ink(face.tone), context)
        default: break
        }
    }

    private static func severalWindows(_ face: KeyFace) -> Bool {
        if case .windows(let heights) = face.symbol { return heights.count > 1 }
        return false
    }

    // MARK: - Strip

    private static func draw(strip face: KeyFace, in context: CGContext) {
        context.setFillColor(page)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.saveGState()
        if face.link != .live { context.setAlpha(0.42) }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        ground(face, CGSize(width: 200, height: 100), round: false, context)
        plain(strip: face, context)
        context.endTransparencyLayer()
        context.restoreGState()
        link(face.link, at: CGPoint(x: 184, y: 78), size: 26, context)
        banner(face.banner, in: CGRect(x: 0, y: 28, width: 200, height: 72), face, context)
    }

    private static func plain(strip face: KeyFace, _ context: CGContext) {
        let quiet = face.lit == true ? white : soft
        text(face.name, in: CGRect(x: 10, y: 6, width: 180, height: 22), size: 17, least: 12, weight: .medium, color: quiet, context)
        if case .reading(let value, let unit) = face.symbol {
            if let icon = face.icon { symbol(icon, in: CGRect(x: 10, y: 34, width: 46, height: 34), color: soft, context) }
            text(value, in: CGRect(x: face.icon == nil ? 6 : 58, y: 28, width: face.icon == nil ? 188 : 136, height: 46), size: 42, least: 20, weight: .bold, color: white, context)
            text(unit.isEmpty ? face.state : unit, in: CGRect(x: 6, y: 76, width: 188, height: 20), size: 15, least: 11, weight: .medium, color: soft, context)
        } else {
            let wide = severalWindows(face)
            draw(tile: CGRect(x: 10, y: 32, width: wide ? 84 : 58, height: 47), face, context)
            let left: CGFloat = wide ? 98 : 74
            let width = 191 - left
            text(face.state, in: CGRect(x: left, y: face.hint == nil ? 40 : 34, width: width, height: 29), size: 25, least: 14, weight: .bold, color: white, context)
            if let hint = face.hint {
                text(hint, in: CGRect(x: left, y: 60, width: width, height: 22), size: 16, least: 12, weight: .semibold, color: face.lit == true ? white : paleBlue, context)
            }
            if let level = face.level { bar(level, face, in: CGRect(x: 12, y: 84, width: 176, height: 6), context) }
        }
    }

    // MARK: - Pieces

    private static func bar(_ level: Int, _ face: KeyFace, in rect: CGRect, _ context: CGContext) {
        func pill(_ rect: CGRect, _ color: CGColor) {
            guard rect.width > 0 else { return }
            let radius = min(rect.height, rect.width) / 2
            context.setFillColor(color)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        pill(rect, CGColor(gray: face.lit == true ? 0.10 : 0.36, alpha: 1))
        var part = rect
        part.size.width *= CGFloat(min(max(level, 0), 100)) / 100
        pill(part, face.tone == .off ? soft : fill(face.tone))
    }

    /// Each window with its blind down to where the shade is: pale blue glass below, slats above.
    /// `plain`: how bright, on a key that is blue itself when lit; the glass is dark there. Up to eight fit, more only
    /// count for the words.
    private static func windows(_ heights: [Int], trouble: Bool, plain: CGFloat? = nil, in rect: CGRect, _ context: CGContext) {
        let shown = Array(heights.prefix(8))
        let many = shown.count > 4
        let gap: CGFloat = many ? 4 : 6, rim: CGFloat = many ? 2 : 4
        let width = min((rect.width - gap * CGFloat(shown.count - 1)) / CGFloat(max(shown.count, 1)), rect.height * 1.15)
        let total = width * CGFloat(shown.count) + gap * CGFloat(shown.count - 1)
        for (index, height) in shown.enumerated() {
            let frame = CGRect(x: rect.midX - total / 2 + CGFloat(index) * (width + gap), y: rect.minY, width: width, height: rect.height)
            let outline = CGPath(roundedRect: frame, cornerWidth: many ? 3 : 5, cornerHeight: many ? 3 : 5, transform: nil)
            context.setFillColor(trouble ? red : CGColor(gray: plain ?? 0.62, alpha: 1))
            context.addPath(outline)
            context.fillPath()
            let glass = frame.insetBy(dx: rim, dy: rim)
            context.setFillColor(plain == nil ? blue : CGColor(srgbRed: 0.03, green: 0.10, blue: 0.28, alpha: 1))
            context.fill(glass)
            context.setFillColor(plain.map { CGColor(gray: $0 * 0.75, alpha: 1) } ?? paleBlue)
            context.fill(CGRect(x: glass.midX - 1, y: glass.minY, width: 2, height: glass.height))
            context.fill(CGRect(x: glass.minX, y: glass.midY - 1, width: glass.width, height: 2))
            let covered = glass.height * CGFloat(100 - min(max(height, 0), 100)) / 100
            guard covered > 0.5 else { continue }
            let blind = CGRect(x: glass.minX, y: glass.minY, width: glass.width, height: covered)
            context.setFillColor(CGColor(gray: plain ?? 0.88, alpha: 1))
            context.fill(blind)
            context.setFillColor(CGColor(gray: (plain ?? 0.88) * 0.7, alpha: 1))
            var y = blind.minY + 7
            while y < blind.maxY - 2 {
                context.fill(CGRect(x: blind.minX, y: y, width: blind.width, height: 1.5))
                y += 8
            }
            context.setFillColor(CGColor(gray: 0.35, alpha: 1))
            context.fill(CGRect(x: blind.minX, y: blind.maxY - 3, width: blind.width, height: 3))
        }
    }

    /// On: a filled switch with its knob cut out at the right. Off: an outline with the knob at the left.
    private static func toggle(_ on: Bool, in rect: CGRect, color: CGColor, _ context: CGContext) {
        let height = min(rect.height, rect.width * 0.58), line = height * 0.11
        let pill = CGRect(x: rect.midX - height / 1.16, y: rect.midY - height / 2, width: height / 0.58, height: height)
        let radius = height / 2 - line * 2
        let knob = CGRect(x: (on ? pill.maxX : pill.minX) + (on ? -height / 2 : height / 2) - radius, y: rect.midY - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(color)
        context.addPath(CGPath(roundedRect: pill, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
        if !on { context.addPath(CGPath(roundedRect: pill.insetBy(dx: line, dy: line), cornerWidth: height / 2 - line, cornerHeight: height / 2 - line, transform: nil)) }
        context.addEllipse(in: knob)
        context.fillPath(using: .evenOdd)
    }

    /// Three blades, and beside them one bar for each speed, as many filled as the fan runs at. Off, the blades are
    /// only outlines.
    private static func fan(_ speed: Int, of count: Int, in rect: CGRect, color: CGColor, _ context: CGContext) {
        let bars = count > 1
        let size = min(rect.height, rect.width - (bars ? 13 : 0))
        let hub = CGPoint(x: rect.minX + (bars ? size / 2 : rect.width / 2), y: rect.midY)
        for blade in 0..<3 {
            context.saveGState()
            context.translateBy(x: hub.x, y: hub.y)
            context.rotate(by: CGFloat(blade) * 2 * .pi / 3)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: -size * 0.08))
            path.addCurve(to: CGPoint(x: size * 0.10, y: -size * 0.5), control1: CGPoint(x: -size * 0.26, y: -size * 0.22), control2: CGPoint(x: -size * 0.16, y: -size * 0.5))
            path.addCurve(to: CGPoint(x: 0, y: -size * 0.08), control1: CGPoint(x: size * 0.34, y: -size * 0.48), control2: CGPoint(x: size * 0.22, y: -size * 0.16))
            context.addPath(path)
            context.setFillColor(color)
            context.setStrokeColor(color)
            context.setLineWidth(2)
            if speed > 0 { context.fillPath() } else { context.strokePath() }
            context.restoreGState()
        }
        context.setFillColor(color)
        context.fillEllipse(in: CGRect(x: hub.x - size * 0.09, y: hub.y - size * 0.09, width: size * 0.18, height: size * 0.18))
        guard bars else { return }
        let gap: CGFloat = 3
        let height = (rect.height - gap * CGFloat(count - 1)) / CGFloat(count)
        for step in 1...count {
            // The lowest speed is the lowest and shortest bar.
            let width = 5 + 5 * CGFloat(step) / CGFloat(count)
            let bar = CGRect(x: rect.maxX - 10, y: rect.maxY - CGFloat(step) * height - CGFloat(step - 1) * gap, width: width, height: height)
            if step <= speed {
                context.fill(bar)
            } else {
                context.setStrokeColor(color)
                context.setLineWidth(1)
                context.stroke(bar.insetBy(dx: 0.5, dy: 0.5))
            }
        }
    }

    /// Reconnecting: three dots. Offline: a triangle with a mark, for a connection that needs somebody to look.
    private static func link(_ link: KeyFace.Link, at center: CGPoint, size: CGFloat, _ context: CGContext) {
        switch link {
        case .live: return
        case .reconnecting:
            context.setFillColor(white)
            for offset in [-9.0, 0, 9.0] { context.fillEllipse(in: CGRect(x: center.x + offset - 3, y: center.y - 3, width: 6, height: 6)) }
        case .offline:
            symbol("wifi.exclamationmark", in: CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size), color: white, context)
        }
    }

    private static func banner(_ banner: KeyFace.Banner?, in rect: CGRect, _ face: KeyFace, _ context: CGContext) {
        guard let banner else { return }
        let words: (String, String, CGColor, CGColor)
        switch banner {
        case .waiting: words = ("ellipsis", "Waiting\u{2026}", CGColor(gray: 0.30, alpha: 1), white)
        case .sent: words = ("paperplane.fill", "Sent", blue, white)
        case .notSent: words = ("xmark", "Not sent", red, white)
        case .unsure: words = ("questionmark", "Not sure", red, white)
        case .confirm(let verb): words = ("hand.tap.fill", "Press again\nto \(verb)", yellow, ink)
        }
        let tall = rect.height > 100
        context.setFillColor(words.2)
        if tall, case .confirm = banner {
            context.fill(rect)
            symbol(words.0, in: CGRect(x: 47, y: 10, width: 50, height: 38), color: words.3, context)
            text(words.1, in: CGRect(x: 9, y: 50, width: 126, height: 52), size: 23, least: 15, weight: .bold, color: words.3, lines: 2, context)
            text(face.name, in: CGRect(x: 15, y: 101, width: 114, height: 33), size: 18, least: 13, weight: .medium, color: words.3, lines: 2, context)
        } else if tall {
            // Over the state, so the icon and the name stay in sight, and the border of a lit key too.
            let band = CGRect(x: 0, y: 62, width: 144, height: 38).insetBy(dx: face.lit == true ? border : 0, dy: 0)
            context.fill(band)
            symbol(words.0, in: CGRect(x: 10, y: 69, width: 24, height: 24), color: words.3, context)
            text(words.1, in: CGRect(x: 37, y: 66, width: 98, height: 30), size: 23, least: 15, weight: .bold, color: words.3, context)
        } else {
            context.fill(rect)
            symbol(words.0, in: CGRect(x: 10, y: rect.midY - 17, width: 34, height: 34), color: words.3, context)
            text(words.1, in: CGRect(x: 50, y: rect.minY + 6, width: 144, height: rect.height - 12), size: 22, least: 14, weight: .bold, color: words.3, lines: 2, context)
        }
    }

    // MARK: - Symbols and words

    /// In one color, with what is cut out of a filled symbol left open (a palette would paint the plug's holes too).
    static func symbol(_ name: String, in rect: CGRect, color: CGColor, _ context: CGContext) {
        if let own = OwnSymbol.named(name) { return own.draw(in: rect, color: color, context) }
        let style = NSImage.SymbolConfiguration(pointSize: 40, weight: .semibold).applying(.preferringMonochrome())
        guard let image = (NSImage(systemSymbolName: name, accessibilityDescription: nil)
                           ?? NSImage(systemSymbolName: "questionmark", accessibilityDescription: nil))?.withSymbolConfiguration(style),
              image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let place = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        image.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        context.setBlendMode(.sourceIn)
        context.setFillColor(color)
        context.fill(place.insetBy(dx: -4, dy: -4))
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Words centered in a box, made smaller until they fit, and only then cut with an ellipsis.
    private static func text(_ words: String, in rect: CGRect, size: CGFloat, least: CGFloat, weight: NSFont.Weight,
                             color: CGColor, lines: Int = 1, _ context: CGContext) {
        guard !words.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineHeightMultiple = 0.9
        var size = size
        var line = NSAttributedString()
        func box(_ wrapped: Bool) -> CGSize {
            line.boundingRect(with: CGSize(width: wrapped ? rect.width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        }
        var height: CGFloat = 0
        while true {
            let font = NSFont.systemFont(ofSize: size, weight: weight)
            line = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .white, .paragraphStyle: style])
            let longest = words.split(whereSeparator: \.isWhitespace).map { NSAttributedString(string: String($0), attributes: [.font: font]).size().width }.max() ?? 0
            let fits: Bool
            if lines == 1 {
                let full = box(false)
                height = full.height
                fits = full.width <= rect.width
            } else {
                let wrapped = box(true)
                height = wrapped.height
                fits = wrapped.height <= rect.height + 1 && wrapped.height <= font.boundingRectForFont.height * CGFloat(lines) * 1.1 && longest <= rect.width
            }
            if fits || size <= least { break }
            size -= 1
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        height = min(height, rect.height)
        let cut = NSMutableAttributedString(attributedString: line)
        if lines == 1 {
            style.lineBreakMode = .byTruncatingTail
            cut.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cut.length))
        }
        cut.draw(with: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height + 1),
                 options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()
    }

    static func picture(width: Int, height: Int, scale: CGFloat, _ draw: (CGContext) -> Void) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Top left is the start, as on a screen.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        draw(context)
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, nil)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
