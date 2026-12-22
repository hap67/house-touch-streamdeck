import Foundation

/// A widget's label: the words naming what it shows, where they sit, and where the value sits.
/// Stored as settings beside the label itself, so older builds keep the widget as it was:
/// `shortName` (true: the short name of whatever it shows, following the device it is moved to),
/// `labelAt` (top, the default; bottom; hidden) and `valueAt` (top, middle, bottom; text faces only).
public enum WidgetLabel {
    public enum Place: String, CaseIterable, Sendable {
        case top, bottom, hidden
        public var words: String {
            switch self {
            case .top: return "Top"
            case .bottom: return "Bottom"
            case .hidden: return "Hidden"
            }
        }
    }

    public enum ValuePlace: String, CaseIterable, Sendable {
        case top, middle, bottom
        public var words: String { rawValue.capitalized }
    }

    public static func place(_ widget: ScreenWidget) -> Place {
        Place(rawValue: widget.string("labelAt", default: "top")) ?? .top
    }

    /// Where a text face's value sits; nil is the face's own default.
    public static func valuePlace(_ widget: ScreenWidget) -> ValuePlace? {
        widget.settings["valueAt"]?.string.flatMap(ValuePlace.init(rawValue:))
    }

    public static func usesShortName(_ widget: ScreenWidget) -> Bool {
        widget.bool("shortName", default: false)
    }

    /// The words shown: typed words first, then the short name when chosen, else the name.
    public static func title(_ widget: ScreenWidget, name: String, siblings: [String]) -> String {
        if let label = widget.label, !label.isEmpty { return label }
        if usesShortName(widget), let short = shortName(name, siblings: siblings) { return short }
        return name
    }

    /// The part of a name that tells it apart: after the last " - " ("Ecobee Main Floor Remote - Craft Room"
    /// is "Craft Room"), else after the words it shares with a sibling ("Office East Shade" beside
    /// "Office West Shade" is "East Shade"). Nil when that would be the whole name or nothing.
    public static func shortName(_ name: String, siblings: [String]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let dash = trimmed.range(of: " - ", options: .backwards) {
            let after = trimmed[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !after.isEmpty, after != trimmed { return after }
        }
        let words = trimmed.split(separator: " ")
        var shared = 0
        for sibling in siblings where sibling != name {
            let other = sibling.split(separator: " ")
            let common = zip(words, other).prefix { $0.lowercased() == $1.lowercased() }.count
            shared = max(shared, common)
        }
        guard shared > 0, shared < words.count else { return nil }
        return words[shared...].joined(separator: " ")
    }
}

/// How large words may be in a space: as large as they fit, wrapped at spaces onto as many lines as the
/// height holds, before anything shrinks; smaller only when even wrapped they don't fit, never below the
/// readable size; then cut short with "…". A word is broken only when it alone is wider than the line at
/// the readable size.
public struct TextFit: Equatable, Sendable {
    public var size: Double
    public var lines: Int
    /// A word alone was wider than the line, so it is broken inside.
    public var breaksWord: Bool
    /// Even at the readable size it didn't fit: the last line ends in "…".
    public var truncated: Bool

    public init(size: Double, lines: Int, breaksWord: Bool = false, truncated: Bool = false) {
        self.size = size
        self.lines = lines
        self.breaksWord = breaksWord
        self.truncated = truncated
    }

    /// What words take at one size, wrapped to the width.
    public struct Measure: Sendable {
        public var height: Double
        public var lineHeight: Double
        public var widestWord: Double
        public init(height: Double, lineHeight: Double, widestWord: Double) {
            self.height = height
            self.lineHeight = lineHeight
            self.widestWord = widestWord
        }
        var lines: Int { max(1, Int((height / max(lineHeight, 1)).rounded())) }
    }

    /// The largest size from `largest` down to `smallest` (in steps of `step`) at which the words fit.
    /// `maxLines` keeps a face with no spare height to one line.
    public static func choose(largest: Double, smallest: Double, width: Double, height: Double,
                              maxLines: Int? = nil, step: Double = 0.5,
                              measure: (Double) -> Measure) -> TextFit {
        let least = min(smallest, largest)
        let slack = 0.5
        func fits(_ m: Measure) -> Bool {
            m.widestWord <= width + slack && m.height <= height + slack && (maxLines.map { m.lines <= $0 } ?? true)
        }
        // Sizes largest first; the words fit at every size below one that fits, so a binary search finds the
        // largest in a few measures.
        let count = Int(((largest - least) / step).rounded(.down)) + 1
        func size(_ index: Int) -> Double { index == count - 1 ? least : largest - Double(index) * step }
        var low = 0, high = count - 1, found: (Double, Measure)? = nil
        while low <= high {
            let mid = (low + high) / 2
            let m = measure(size(mid))
            if fits(m) {
                found = (size(mid), m)
                high = mid - 1
            } else {
                low = mid + 1
            }
        }
        if let found { return TextFit(size: found.0, lines: found.1.lines) }
        let m = measure(least)
        let room = max(1, Int(((height + slack) / max(m.lineHeight, 1)).rounded(.down)))
        let allowed = min(room, maxLines ?? room)
        return TextFit(size: least, lines: min(m.lines, allowed), breaksWord: m.widestWord > width + slack,
                       truncated: m.lines > allowed)
    }
}
