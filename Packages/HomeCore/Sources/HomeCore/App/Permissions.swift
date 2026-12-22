import Foundation

/// What a person may do in the app. Every editing check goes through `ServerSettings.may(_:)`, and every
/// tap on a lock, garage door, shade or A/V device through `OperateRules` (in `ControlRules.swift`), so
/// that per-profile permissions live in one place. The names are the People interface's
/// (`Docs/Developer/People-API.md`); a Profile lists the ones it has.
///
/// During the alpha nothing is enforced unless Settings › Testing › "Use profile permissions (1.0)" is on
/// (owner, 16 November 2026: permissions are for released versions); then `may` still also needs
/// "Allow editing".
public enum Permission: String, CaseIterable, Sendable, Identifiable {
    /// Edit floorplans and add to the sidebar's sections (a plan's Edit button, the sections' + buttons).
    case editLayout
    /// Make, change and delete dashboards.
    case editDashboards
    /// Make and change activities.
    case editActivities
    /// Make, give and delete tags, categories and smart dashboards.
    case editTags
    /// The family's names for devices, which folders are rooms, hidden variables.
    case editNames
    /// A device's own settings (address, pairing, remote setup).
    case deviceSettings
    /// Add equipment to Indigo from the app.
    case addDevices
    /// Make, change and delete profiles.
    case manageProfiles
    /// Lock and unlock locks.
    case operateLocks
    /// Open and close garage doors.
    case operateGarage
    /// Move shades and blinds.
    case operateShades
    /// TVs, receivers, Apple TVs, IR devices and activities.
    case operateAV
    /// Open Settings beyond This Device and About.
    case openSettings
    /// Switch this device to another profile.
    case switchProfiles
    /// Change my own layout on each device: Edit Sidebar, My Setup and the sidebar's order (owner, 18
    /// November 2026: grantable without full editing).
    case editOwnLayout
    /// Turn schedules and triggers on and off, Run Now and Skip (owner, 18 November 2026: grantable
    /// without full editing).
    case manageSchedules

    public var id: String { rawValue }

    /// The groups the admin sees, in order.
    public enum Group: String, CaseIterable, Identifiable {
        case everyday, editing, devices, operating, app
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .everyday: return "Without full editing"
            case .editing: return "Editing"
            case .devices: return "Devices"
            case .operating: return "Operating"
            case .app: return "App"
            }
        }
        public var permissions: [Permission] {
            switch self {
            case .everyday: return [.editOwnLayout, .manageSchedules]
            case .editing: return [.editDashboards, .editLayout, .editActivities, .editTags, .editNames]
            case .devices: return [.deviceSettings, .addDevices]
            case .operating: return [.operateLocks, .operateGarage, .operateShades, .operateAV]
            case .app: return [.openSettings, .switchProfiles, .manageProfiles]
            }
        }
        public var footer: String {
            switch self {
            case .everyday: return "Each can be given without the editing permissions. My own layout: Edit Sidebar, My Setup and the sidebar\u{2019}s order on each device. Schedules and triggers: on and off, Run Now and Skip. With profile permissions on, neither needs \u{201C}Allow editing\u{201D} on the device."
            case .editing: return "Editing also needs \u{201C}Allow editing\u{201D} on the device."
            case .devices: return "Changing how equipment is set up, and adding new equipment to Indigo."
            case .operating: return "Without these, the things still show, but a tap says it isn\u{2019}t allowed. Lights and action groups always work."
            case .app: return "Without Open Settings, Settings shows only This Device and About. Managing profiles still needs the admin PIN."
            }
        }
    }

    /// A plain name for the admin's switches.
    public var label: String {
        switch self {
        case .editDashboards: return "Dashboards"
        case .editLayout: return "Plans"
        case .editActivities: return "Activities"
        case .editTags: return "Tags"
        case .editNames: return "Names and folders"
        case .deviceSettings: return "Device settings"
        case .addDevices: return "Add devices"
        case .operateLocks: return "Locks"
        case .operateGarage: return "Garage doors"
        case .operateShades: return "Shades and blinds"
        case .operateAV: return "A/V"
        case .openSettings: return "Open Settings"
        case .switchProfiles: return "Switch profiles"
        case .manageProfiles: return "Manage profiles"
        case .editOwnLayout: return "Change my own layout"
        case .manageSchedules: return "Manage schedules and triggers"
        }
    }

    public var symbol: String {
        switch self {
        case .editDashboards: return "square.grid.2x2"
        case .editLayout: return "map"
        case .editActivities: return "play.rectangle"
        case .editTags: return "tag"
        case .editNames: return "character.cursor.ibeam"
        case .deviceSettings: return "gearshape.2"
        case .addDevices: return "plus.square"
        case .operateLocks: return "lock"
        case .operateGarage: return "door.garage.closed"
        case .operateShades: return "blinds.horizontal.closed"
        case .operateAV: return "tv"
        case .openSettings: return "gearshape"
        case .switchProfiles: return "person.2"
        case .manageProfiles: return "person.badge.key"
        case .editOwnLayout: return "sidebar.squares.left"
        case .manageSchedules: return "calendar.badge.clock"
        }
    }

    /// What a refused tap says the person can't do: "operate locks".
    public var refusalWords: String {
        switch self {
        case .operateLocks: return "use locks"
        case .operateGarage: return "open or close garage doors"
        case .operateShades: return "move shades"
        case .operateAV: return "use A/V"
        case .editOwnLayout: return "change their own layout"
        case .manageSchedules: return "manage schedules and triggers"
        default: return label.lowercased()
        }
    }

    /// What a new Profile starts with: a normal adult's, everything but managing profiles and adding
    /// devices (BACKLOG, "Protected profiles": "nearly all of them except managing profiles and maybe
    /// deleting devices").
    public static let standard: [Permission] = allCases.filter { $0 != .manageProfiles && $0 != .addDevices }

    /// Granted without "Allow editing" on the device once profile permissions are on: the two that can be
    /// given without full editing.
    public var withoutAllowEditing: Bool { self == .editOwnLayout || self == .manageSchedules }

    /// The Profile format these permissions belong to (`permissionSet` in the People interface). A Profile
    /// written before 2 is read as having `editOwnLayout` (everyone could change their own setup before)
    /// and, when it had `editLayout`, `manageSchedules` (schedules were behind it).
    public static let currentSet = 2
}

/// Answers "does the profile in use grant this?" for code that has no `ProfileStore` at hand
/// (`ServerSettings.may`, `OperateRules`). Set once by the session; reads go through the store, so
/// views that ask are redrawn when the profile, its permissions or the admin session change.
@MainActor
public enum PermissionGate {
    public static weak var store: ProfileStore?

    public static func grants(_ permission: Permission) -> Bool {
        store?.grants(permission) ?? true
    }

    /// The profile in use, for a refusal's wording.
    public static var profileName: String? { store?.active?.name }
}

extension ServerSettings {
    /// Whether this permission is granted now. "Allow editing" first; then, only with "Use profile
    /// permissions (1.0)" on, the profile in use (an admin session or no profile grants everything).
    ///
    /// The two that can be given without full editing (`withoutAllowEditing`) need only the profile once
    /// permissions are on. "Change my own layout" also counts with permissions off, because the Indigo Mac
    /// always refuses a Device Config save from a profile without it.
    public func may(_ permission: Permission) -> Bool {
        if useProfilePermissions && permission.withoutAllowEditing { return PermissionGate.grants(permission) }
        guard allowEditing else { return false }
        guard useProfilePermissions else {
            return permission != .editOwnLayout || PermissionGate.grants(.editOwnLayout)
        }
        return PermissionGate.grants(permission)
    }
}
