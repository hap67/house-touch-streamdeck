import Foundation

/// Lengths on a drawn plan: stored in meters, shown and typed in feet and inches.
public enum PlanLength {
    public static let inch = 0.0254
    public static let foot = 0.3048

    /// To a tenth of a millimeter, which holds every whole and half inch exactly (an inch is 25.4 mm): a length typed
    /// as 14 feet is still 14 feet after it has been stored, read and stored again.
    public static func rounded(_ meters: Double) -> Double {
        (meters * 10_000).rounded() / 10_000
    }

    /// "13′ 6½″", to the nearest half inch.
    public static func words(_ meters: Double) -> String {
        guard let (feet, halves) = parts(meters) else { return "\u{2013}" }
        let inches = (halves / 2 == 0 && halves % 2 == 1 ? "" : "\(halves / 2)") + (halves % 2 == 1 ? "\u{00BD}" : "") + "\u{2033}"
        if feet == 0 { return inches }
        return halves == 0 ? "\(feet)\u{2032}" : "\(feet)\u{2032} \(inches)"
    }

    /// "13 feet 6 and a half inches", for VoiceOver.
    public static func spoken(_ meters: Double) -> String {
        guard let (feet, halves) = parts(meters) else { return "unknown" }
        var words: [String] = []
        if feet > 0 { words.append(feet == 1 ? "1 foot" : "\(feet) feet") }
        if halves > 0 || feet == 0 {
            let whole = halves / 2
            switch (whole, halves % 2) {
            case (_, 0): words.append(whole == 1 ? "1 inch" : "\(whole) inches")
            case (0, _): words.append("half an inch")
            default: words.append("\(whole) and a half inches")
            }
        }
        return words.joined(separator: " ")
    }

    private static func parts(_ meters: Double) -> (feet: Int, halfInches: Int)? {
        guard meters.isFinite, abs(meters) < 100_000 else { return nil }
        let halves = Int((max(meters, 0) / inch * 2).rounded())
        return (halves / 24, halves % 24)
    }

    /// Reads what a person types: "14", "14 ft", "14' 6\"", "14 6", "13.5", "6 1/2 in", "4.2 m", "420 cm". A number
    /// by itself is feet, and a second one inches. Nil for anything else, and for a length below zero.
    public static func read(_ text: String) -> Double? {
        var text = text.lowercased()
        guard text.count <= 40 else { return nil }
        for (found, plain) in [("\u{2032}", "'"), ("\u{2019}", "'"), ("\u{2018}", "'"), ("''", "\""), ("\u{2033}", "\""),
                               ("\u{201D}", "\""), ("\u{201C}", "\""), ("\u{00BD}", " 1/2"), ("\u{00BC}", " 1/4"),
                               ("\u{00BE}", " 3/4"), (",", " "), ("-", " ")] {
            // A minus sign in front isn't a dash between feet and inches.
            if plain == " ", found == "-", text.trimmingCharacters(in: .whitespaces).hasPrefix("-") { return nil }
            text = text.replacingOccurrences(of: found, with: plain)
        }
        var values: [(number: Double, unit: String)] = []
        let scanner = Scanner(string: text)
        scanner.charactersToBeSkipped = .whitespaces
        while !scanner.isAtEnd {
            guard var number = number(scanner) else { return nil }
            // "6 1/2": a whole number and a fraction.
            let here = scanner.currentIndex
            if let more = fraction(scanner) { number += more } else { scanner.currentIndex = here }
            let unit = scanner.scanCharacters(from: .letters.union(CharacterSet(charactersIn: "'\""))) ?? ""
            values.append((number, unit))
        }
        guard !values.isEmpty, values.count <= 2 else { return nil }
        var meters = 0.0
        for (index, value) in values.enumerated() {
            let unit: Double
            switch value.unit {
            case "'", "f", "ft", "foot", "feet": unit = foot
            case "\"", "in", "inch", "inches": unit = inch
            case "m", "meter", "meters": unit = 1
            case "cm": unit = 0.01
            case "mm": unit = 0.001
            case "": unit = index == 0 ? foot : inch
            default: return nil
            }
            // Feet, then inches; nothing else goes together.
            if index == 1, unit != inch || ![foot].contains(values[0].unit.isEmpty ? foot : Self.unit(values[0].unit)) { return nil }
            meters += value.number * unit
        }
        return meters.isFinite && meters >= 0 && meters < 100_000 ? rounded(meters) : nil
    }

    private static func unit(_ word: String) -> Double { word.hasPrefix("f") || word == "'" ? foot : 0 }

    private static func number(_ scanner: Scanner) -> Double? {
        let here = scanner.currentIndex
        if let fraction = fraction(scanner) { return fraction }
        scanner.currentIndex = here
        guard let digits = scanner.scanCharacters(from: CharacterSet(charactersIn: "0123456789.")) else { return nil }
        return Double(digits.hasPrefix(".") ? "0" + digits : digits)
    }

    private static func fraction(_ scanner: Scanner) -> Double? {
        guard let top = scanner.scanCharacters(from: CharacterSet(charactersIn: "0123456789")).flatMap(Double.init),
              scanner.scanString("/") != nil,
              let bottom = scanner.scanCharacters(from: CharacterSet(charactersIn: "0123456789")).flatMap(Double.init),
              bottom > 0 else { return nil }
        return top / bottom
    }
}
