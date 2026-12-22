import Foundation

public enum BatteryLook {
    public static let lowLevel = 20

    /// The icon's shape drains with the level, so it reads without colour.
    public static func symbol(_ level: Int) -> String {
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
