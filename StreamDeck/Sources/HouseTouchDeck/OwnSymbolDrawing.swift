import CoreGraphics

/// Draws the app's own symbols (`ih.*`) from their outlines: this program has no asset catalog.
struct OwnSymbol {
    /// The shape, and what is cut out of it: the lights of a lit tree.
    let shape: CGPath
    let lights: CGPath?
    /// Where both of the symbol's shapes fit, so it stays in place and size when it lights up.
    let box: CGRect

    private static let all: [String: OwnSymbol] = {
        let paths = OwnSymbols.layers.mapValues { $0.map(path) }
        func bounds(_ name: String) -> CGRect { (paths[name] ?? []).reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) } }
        return Dictionary(uniqueKeysWithValues: paths.map { name, layers in
            let lights = CGMutablePath()
            layers.dropFirst().forEach { lights.addPath($0) }
            let off = name.hasSuffix(".lit") ? String(name.dropLast(4)) : name
            return (name, OwnSymbol(shape: layers[0], lights: lights.isEmpty ? nil : lights, box: bounds(off).union(bounds(off + ".lit"))))
        })
    }()

    static func named(_ name: String) -> OwnSymbol? { all[name] }

    func draw(in rect: CGRect, color: CGColor, _ context: CGContext) {
        let scale = min(rect.width / box.width, rect.height / box.height)
        context.saveGState()
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.midX, y: -box.midY)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(color)
        context.addPath(shape)
        context.fillPath()
        if let lights {
            context.setBlendMode(.clear)
            context.addPath(lights)
            context.fillPath()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Reads what scripts/make_symbols.py writes: straight lines, and circles made of two half arcs.
    static func path(_ text: String) -> CGPath {
        let path = CGMutablePath()
        var command: Character = "Z", numbers: [CGFloat] = [], number = ""
        func next() {
            if let value = Double(number) { numbers.append(value) }
            number = ""
        }
        func finish() {
            next()
            switch command {
            case "M" where numbers.count == 2: path.move(to: CGPoint(x: numbers[0], y: numbers[1]))
            case "L" where numbers.count == 2: path.addLine(to: CGPoint(x: numbers[0], y: numbers[1]))
            case "A" where numbers.count == 7:
                let from = path.currentPoint, to = CGPoint(x: numbers[5], y: numbers[6])
                let start: CGFloat = from.x < to.x ? .pi : 0
                path.addArc(center: CGPoint(x: (from.x + to.x) / 2, y: from.y), radius: numbers[0], startAngle: start, endAngle: start + (numbers[4] == 1 ? .pi : -.pi), clockwise: numbers[4] == 0)
            case "Z" where !path.isEmpty: path.closeSubpath()
            default: break
            }
            numbers = []
        }
        for character in text {
            if character.isLetter {
                finish()
                command = character
            } else if character == " " { next() } else { number.append(character) }
        }
        finish()
        return path
    }
}
