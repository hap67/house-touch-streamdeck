import Foundation

/// The Batteries page's groups (owner, 27 November 2026: "what needs charged or a battery replaced at a glance",
/// grouped, never from a fixed list, since other plugins add other kinds of devices). Each device's group,
/// first that applies: the group a person chose for it; what it is (confirmed with "What is this?", else the
/// app's guess) where that says something (shades and blinds, doors and windows, locks, motion sensors); else
/// the model name Indigo gives it ("Protect Sensor", "Weather Station"), so a new plugin's devices make their
/// own group by themselves; else "Other".
public enum BatteryGroups {
    public static let other = "Other"

    /// The group for a kind of device that says enough by itself, or nil.
    public static func group(for style: DeviceStyle) -> String? {
        switch style {
        case .shade, .blind: "Shades and Blinds"
        case .door, .window, .garage: "Doors and Windows"
        case .lock: "Locks"
        case .motion: "Motion Sensors"
        default: nil
        }
    }

    /// A device's group. `chosen` is the person's choice; `style` what the device is or is guessed to be.
    public static func group(chosen: String?, style: DeviceStyle, model: String) -> String {
        if let chosen, !chosen.isEmpty { return chosen }
        if let kind = group(for: style) { return kind }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? other : name
    }

    /// Groups in order: the one with the lowest battery first, so what needs attention comes up; ties by name.
    /// Within a group, lowest battery first.
    public static func arrange(_ items: [(group: String, level: Int, id: Int, name: String)]) -> [(name: String, ids: [Int])] {
        let grouped = Dictionary(grouping: items, by: \.group)
        return grouped.map { name, members in
            (name: name, members: members.sorted { $0.level != $1.level ? $0.level < $1.level
                                                     : $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
        .sorted { a, b in
            let (la, lb) = (a.members.first?.level ?? 100, b.members.first?.level ?? 100)
            return la != lb ? la < lb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        .map { (name: $0.name, ids: $0.members.map(\.id)) }
    }
}
