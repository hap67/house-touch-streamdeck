import SwiftUI

/// One tag in Indigo 2026.1's own tag library. A tag has no id: its name is its identity, and names follow
/// Indigo's grammar (lowercase letters in words joined by single hyphens: "kitchen-area"). `color` is the one
/// a person chose; `textColor` and `borderColor` are worked out by the Indigo server from it and are drawn as
/// given, so a tag looks the same here as in Indigo's own clients. Colors are six hex digits ("4A90D9").
public struct IndigoTag: Identifiable, Equatable, Hashable {
    public let name: String
    public let color: String
    public let textColor: String
    public let borderColor: String

    public var id: String { name }

    public init(name: String, color: String, textColor: String? = nil, borderColor: String? = nil) {
        self.name = name
        self.color = color
        self.textColor = textColor ?? Self.derivedText(color)
        self.borderColor = borderColor ?? Self.derivedBorder(color)
    }

    /// A record from the library refresh: `{"color": "4A90D9", "text_color": "...", "border_color": "..."}`.
    public init(name: String, record: JSONValue) {
        let color = record["color"]?.string ?? "8E8E93"
        self.init(name: name, color: color, textColor: record["text_color"]?.string, borderColor: record["border_color"]?.string)
    }

    public var fill: Color { Self.color(color) ?? Color(.systemGray4) }
    public var text: Color { Self.color(textColor) ?? .primary }
    public var border: Color { Self.color(borderColor) ?? Color(.separator) }

    /// "4A90D9", "#4A90D9" or the older spaced "4A 90 D9".
    public static func color(_ hex: String) -> Color? {
        guard let rgb = rgb(hex) else { return nil }
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    public static func rgb(_ hex: String) -> (Double, Double, Double)? {
        let digits = hex.filter(\.isHexDigit)
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    /// Only for tags made in the demo house, where there is no server to work them out.
    private static func derivedText(_ hex: String) -> String {
        guard let (r, g, b) = rgb(hex) else { return "000000" }
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.6 ? "000000" : "FFFFFF"
    }

    private static func derivedBorder(_ hex: String) -> String {
        guard let (r, g, b) = rgb(hex) else { return "808080" }
        return String(format: "%02X%02X%02X", Int(r * 178), Int(g * 178), Int(b * 178))
    }

    // MARK: Names

    /// Indigo's tag grammar, as its Web Server checks it: `^[a-z]+(-[a-z]+)*$`.
    public static func isValidName(_ name: String) -> Bool {
        name.range(of: "^[a-z]+(-[a-z]+)*$", options: .regularExpression) != nil
    }

    /// A name in Indigo's grammar made from any name: lowercase, letters only, every run of anything else
    /// one hyphen, none at either end. "Master Bedroom" → "master-bedroom", "TVs" → "tvs", "4K TVs" →
    /// "k-tvs". Accented letters lose their accents ("Café" → "cafe"). Nil when no letters are left ("123").
    public static func convert(_ name: String) -> String? {
        let plain = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US")).lowercased()
        var out = ""
        var gap = false
        for scalar in plain.unicodeScalars {
            if ("a"..."z").contains(scalar) {
                if gap && !out.isEmpty { out.append("-") }
                out.unicodeScalars.append(scalar)
                gap = false
            } else {
                gap = true
            }
        }
        return out.isEmpty ? nil : out
    }

    /// Colors offered for a new Indigo tag, each with its name (the owner is color-blind, so the name is
    /// always shown beside the swatch). No green: never red next to green.
    public static let palette: [(name: String, hex: String)] = [
        ("Blue", "2F6FD6"), ("Red", "C8332B"), ("Orange", "E8833A"), ("Yellow", "F2C744"),
        ("Purple", "7B5CD6"), ("Pink", "D45A9A"), ("Brown", "8B5E3C"), ("Gray", "8E8E93"),
    ]
}

/// An Indigo object that can carry Indigo tags, with the feed and command namespace its tag commands use
/// (`indigo.<namespace>.add_tag` on that object's own feed).
public enum IndigoTagTarget: Hashable {
    case device(Int)
    case variable(Int)
    case actionGroup(Int)
    case schedule(Int)

    public var objectID: Int {
        switch self {
        case .device(let id), .variable(let id), .actionGroup(let id), .schedule(let id): return id
        }
    }

    public var namespace: String {
        switch self {
        case .device: return "device"
        case .variable: return "variable"
        case .actionGroup: return "actionGroup"
        case .schedule: return "schedule"
        }
    }

    public var objectType: String {
        switch self {
        case .device: return "indigo.Device"
        case .variable: return "indigo.Variable"
        case .actionGroup: return "indigo.ActionGroup"
        case .schedule: return "indigo.Schedule"
        }
    }

    public var feed: IndigoStore.Feed {
        switch self {
        case .device: return .device
        case .variable: return .variable
        case .actionGroup: return .action
        case .schedule: return .schedule
        }
    }
}

extension IndigoObject {
    /// The names of the Indigo tags it carries (Indigo 2026.1 and later; empty before).
    public var indigoTags: [String] { raw["tags"]?.array?.compactMap(\.string) ?? [] }
    /// True when Indigo sent a `tags` field at all, which only 2026.1 and later do.
    public var reportsTags: Bool { raw["tags"] != nil }
}

/// Who may add tags to Indigo's library (and move the app's tags there): an admin. Without People (no
/// plugin, or one older than 0.10.0) there is no admin, so whoever may edit tags may.
@MainActor
public enum IndigoTagAuthority {
    public static func mayCreate(settings: ServerSettings, profiles: ProfileStore) -> Bool {
        settings.may(.editTags) && (profiles.isAdmin || !profiles.pluginHasPeople)
    }
}
