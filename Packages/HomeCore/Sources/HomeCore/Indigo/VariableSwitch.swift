import Foundation

/// A variable whose value is a true/false word ("true", "On", "YES", "1"), worked as a switch (owner, 18 December
/// 2026: a Guest Mode switch for the variable `guestMode`). Its other value is written in the same word style, so
/// "True" becomes "False" and "ON" becomes "OFF".
public enum VariableSwitch {
    private static let pairs: [(on: String, off: String)] = [("true", "false"), ("on", "off"), ("yes", "no"), ("1", "0")]

    /// True or false for a true/false word, nil for anything else (an empty value included).
    public static func isOn(_ value: String) -> Bool? {
        let word = value.trimmingCharacters(in: .whitespaces).lowercased()
        for pair in pairs {
            if word == pair.on { return true }
            if word == pair.off { return false }
        }
        return nil
    }

    /// The value that turns it the other way, in the same style; nil when the value isn't a true/false word.
    public static func flipped(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let word = trimmed.lowercased()
        guard let pair = pairs.first(where: { $0.on == word || $0.off == word }) else { return nil }
        let other = word == pair.on ? pair.off : pair.on
        if trimmed == trimmed.uppercased(), trimmed != trimmed.lowercased(), trimmed.count > 1 { return other.uppercased() }
        if let first = trimmed.first, first.isUppercase { return other.prefix(1).uppercased() + other.dropFirst() }
        return other
    }

    /// The value for on or off, in the style of the value it has now.
    public static func value(_ on: Bool, like now: String) -> String? {
        guard let current = isOn(now) else { return nil }
        return current == on ? now : flipped(now)
    }

    /// The variables House Touch keeps for itself, never worked from a widget or the list.
    public static func isAppVariable(_ name: String) -> Bool {
        name.hasPrefix("floorplan_") || name.hasPrefix("indigo_home_")
    }
}
