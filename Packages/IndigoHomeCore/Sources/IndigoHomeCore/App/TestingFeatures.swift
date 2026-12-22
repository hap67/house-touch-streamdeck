import Foundation
import Observation

/// An unfinished feature that can be tried from Settings › Testing › Features in Testing (owner, 12 December
/// 2026: "put a hidden UI behind the admin pin to enable"). To add one: a case here with its words, and
/// `TestingFeatures.shared.isOn(…)` where the feature shows itself. When it is finished, take the case out
/// and the checks with it; a stored value nobody knows any more does nothing.
public enum TestingFeature: String, CaseIterable, Identifiable, Sendable {
    /// The floorplan editor on the Mac (`PlanEditing.available`). iPhone and iPad always have it.
    case macPlanEditor
    /// On and Off for every device with a tag: the Tag On / Off widget, and the line on smart dashboards.
    case tagControl
    /// Checks on what the house's devices should be, report only: the Keeper tab of the Edit window.
    case keeper
    /// Alerts as notifications: at home from the app itself, away through Prowl (Settings › Notifications).
    case notifications
    /// One Web Page widget with a choice of sources (`WebSource`), in place of the two Windy widgets in Add Widget.
    case weatherSources
    /// New plans drawn in the app: walls, doors, windows, room names and a real scale (`DrawnPlan`).
    case drawnPlans

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .macPlanEditor: return "Floorplan editor on the Mac"
        case .tagControl: return "Turn a tag on or off"
        case .keeper: return "Keeper"
        case .notifications: return "Notifications"
        case .weatherSources: return "More weather sources"
        case .drawnPlans: return "Draw a floorplan"
        }
    }

    /// One line under the name.
    public var detail: String {
        switch self {
        case .macPlanEditor:
            return "Edit on plans: add devices and move them with the mouse. Changes are saved to the plans the whole family sees."
        case .tagControl:
            return "A Tag On / Off widget for dashboards, and On and Off on smart dashboards, for every light, switch, outlet and fan with a tag. Shades, doors and locks are left out. A device with this off shows the widget without its buttons."
        case .keeper:
            return "Checks on what devices should be and when, with what missed a command and what someone changed. In Edit\u{2026} \u{203A} Keeper. It only reports: it never sends anything to a device. A check runs on the Indigo Mac for the whole house, also when this is off."
        case .notifications:
            return "Alerts on this device while the app is open, and on your phone anywhere through Prowl, an app of another company. In Settings \u{203A} Notifications, each switched on there. Prowl belongs to a person, so it goes on when this is off."
        case .weatherSources:
            return "The Web Page widget gets a Source: forecasts and radar from the National Weather Service, RainViewer, Windy and Yr, or a site\u{2019}s own embed code. The two Windy widgets in Add Widget are then under it. A device with this off shows the same pages, at the size of the widget, and keeps every setting."
        case .drawnPlans:
            return "A new plan can be drawn in the app: walls, doors, windows and room names, to scale, over a picture to trace if you like. The Indigo Mac can look for the walls in that picture, for you to check (needs plugin 0.24.0). It is shared like any plan. A device with this off, or an older app, shows the drawing as a picture. Plans you have already stay as they are."
        }
    }

    /// Whether the feature means anything on this kind of device; the list leaves out the ones that don't.
    public var offeredHere: Bool {
        switch self {
        case .macPlanEditor:
            #if os(macOS)
            return true
            #else
            return false
            #endif
        case .tagControl, .keeper, .notifications, .weatherSources, .drawnPlans:
            return true
        }
    }

    /// The features listed on this device.
    public static var offered: [TestingFeature] { allCases.filter(\.offeredHere) }
}

/// Which features in testing are switched on, on this device only (UserDefaults, never shared). All are off
/// until switched on.
///
/// - **Who may change it:** `ProfileStore.mayChangeTestingFeatures` (an unlocked admin session; in a house with
///   no admin PIN, anyone on a device that isn't a kiosk; nobody until it is known whether there is an admin
///   PIN; never from inside the demo house), checked here as well as by the page.
/// - **The admin session ending** changes nothing: a feature stays on for this device until switched off.
/// - **In the demo house** the device's switched-on features work (so one can be tried on a made-up house),
///   but can't be changed there.
/// - **Reset This Device's Connection** switches them all off (`DeviceReset`).
/// - **`-IndigoHomeFeature macPlanEditor`** (several: commas between) turns a feature on for that run, in the
///   demo house only, and is never saved. For UI tests.
@MainActor @Observable
public final class TestingFeatures {
    public static let shared = TestingFeatures()
    static let key = "featuresInTesting"
    static let launchArgument = "-IndigoHomeFeature"

    /// The stored raw values, kept as they came: one this build doesn't know (from a newer or an older
    /// build) stays stored and does nothing.
    private var stored: Set<String>
    /// Features from the launch argument.
    private let launched: Set<TestingFeature>
    /// This window's house is the demo house; set with `start`.
    private var demo = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var mayChange: @MainActor () -> Bool = { false }
    @ObservationIgnored private var willSwitchOff: @MainActor (TestingFeature) -> Void = { _ in }

    init(defaults: UserDefaults = .standard, arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.defaults = defaults
        // Anything but a list of words (a damaged value) counts as none.
        stored = Set(defaults.stringArray(forKey: Self.key) ?? [])
        if let index = arguments.firstIndex(of: Self.launchArgument), index + 1 < arguments.count {
            launched = Set(arguments[index + 1].split(separator: ",").compactMap {
                TestingFeature(rawValue: $0.trimmingCharacters(in: .whitespaces))
            })
        } else {
            launched = []
        }
    }

    /// Set for each house's session (`AppSession`): who may change the list, and what has to be finished
    /// before a feature goes.
    func start(demo: Bool, mayChange: @escaping @MainActor () -> Bool,
               willSwitchOff: @escaping @MainActor (TestingFeature) -> Void) {
        self.demo = demo
        self.mayChange = mayChange
        self.willSwitchOff = willSwitchOff
    }

    /// Whether the feature works here now.
    public func isOn(_ feature: TestingFeature) -> Bool {
        feature.offeredHere && (stored.contains(feature.rawValue) || (demo && launched.contains(feature)))
    }

    /// Switches a feature on or off; refused (false) for anyone who may not.
    @discardableResult
    public func set(_ feature: TestingFeature, _ on: Bool) -> Bool {
        guard !demo, mayChange() else { return false }
        guard on != stored.contains(feature.rawValue) else { return true }
        // While it still works, so what it was doing can be finished and saved.
        if !on { willSwitchOff(feature) }
        if on { stored.insert(feature.rawValue) } else { stored.remove(feature.rawValue) }
        defaults.set(stored.sorted(), forKey: Self.key)
        return true
    }

    /// Reset This Device's Connection: everything off again. Open to anyone, as the reset is. The house's
    /// plans have been forgotten by then, so there is nothing to finish.
    func reset() {
        stored = []
        defaults.removeObject(forKey: Self.key)
    }
}
