import Foundation

/// Where a window is in the app. One Place per window, kept through rotating, unfolding and resizing,
/// so changing the window's size never loses your spot.
public enum Place: Hashable, Codable {
    case rooms
    /// An Indigo device folder, shown as a room. 0 is devices in no folder.
    case room(Int)
    case plans
    case plan(UUID)
    case screens
    case screen(UUID)
    /// A smart dashboard: every device with its tags (`TagStore`).
    case smart(String)
    case alerts
    case devices
    case device(Int)
    case actions
    case variables
    case log
    /// Indigo's schedules, under Browse.
    case schedules
    /// Indigo's triggers, under Browse.
    case triggers
    case more
    case av
    case irTools
    /// Find and edit: everything that exists, as a list (owner, 24 November 2026).
    case find
    /// Every battery-powered device, grouped, lowest first (owner, 27 November 2026).
    case batteries

    public var title: String {
        switch self {
        case .rooms, .room: return "Folders"
        case .plans, .plan: return "Plans"
        case .screens, .screen: return "Dashboards"
        case .smart: return "Smart Dashboard"
        case .alerts: return "Alerts"
        case .devices, .device: return "Devices"
        case .actions: return "Action Groups"
        case .variables: return "Variables"
        case .log: return "Event Log"
        case .schedules: return "Schedules"
        case .triggers: return "Triggers"
        case .more: return "Browse"
        case .av: return "A/V"
        case .irTools: return "IR Tools"
        case .find: return "Find and Edit"
        case .batteries: return "Batteries"
        }
    }

    public var symbol: String {
        switch self {
        case .rooms, .room: return "square.split.bottomrightquarter"
        case .plans, .plan: return "map"
        case .screens, .screen: return "square.grid.2x2"
        case .smart: return "sparkles.rectangle.stack"
        case .alerts: return "bell"
        case .devices, .device: return "lightbulb"
        case .actions: return "play.circle"
        case .variables: return "number"
        case .log: return "list.bullet.rectangle"
        case .schedules: return "calendar.badge.clock"
        case .triggers: return "bolt.badge.clock"
        case .more: return "line.3.horizontal"
        case .av: return "tv"
        case .irTools: return "dot.radiowaves.left.and.right"
        case .find: return "magnifyingglass"
        case .batteries: return "battery.75percent"
        }
    }

    /// Text form for scene storage.
    public var stored: String {
        (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? ""
    }

    public init?(stored: String) {
        guard let data = stored.data(using: .utf8),
              let place = try? JSONDecoder().decode(Place.self, from: data) else { return nil }
        self = place
    }
}

extension Place {
    /// Where "Home" goes: the page the app opens on for the profile in use and this size of window, else
    /// the first plan the house starts on, else Folders (the app's usual start, as `AppShell` does it).
    @MainActor
    public static func home(profiles: ProfileStore, sizeClass: SizeClass, layout: LayoutStore) -> Place {
        if let start = profiles.layout(sizeClass).start.flatMap(Place.init(stored:)) { return start }
        if let area = layout.startAreaID { return .plan(area) }
        return .rooms
    }

    /// A navigation stack after pushing `target` on `path` (whose bottom page is `root`): back to the
    /// target if it is already there, else on top.
    public static func pushing(_ target: Place, on path: [Place], root: Place) -> [Place] {
        if target == root { return [] }
        if let index = path.firstIndex(of: target) { return Array(path[...index]) }
        return path + [target]
    }

    /// A navigation stack after going back from `page` (the topmost copy of it).
    public static func back(from page: Place, on path: [Place]) -> [Place] {
        guard let index = path.lastIndex(of: page) else { return Array(path.dropLast()) }
        return Array(path[..<index])
    }
}
