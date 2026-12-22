import Foundation
import Observation

/// Whether the app shows the demo house: a made-up house to look around in, where nothing is sent
/// anywhere. Chosen from the first screen or Settings ("Try the Demo House"), remembered between launches,
/// or forced with the launch argument `-IndigoHomeDemo` for simulator checks. Reachable from the app so
/// that someone without an Indigo server (Apple's TestFlight reviewer, an Indigo developer trying it) can
/// see what it does (17 November 2026).
@MainActor @Observable
public final class DemoSwitch {
    public static let shared = DemoSwitch()
    private static let key = "demoHouse"
    /// Set by the launch argument: the demo can't be left from inside the app.
    public let forced = ProcessInfo.processInfo.arguments.contains("-IndigoHomeDemo")
    public private(set) var on: Bool

    private init() {
        on = forced || UserDefaults.standard.bool(forKey: Self.key)
    }

    public func set(_ value: Bool) {
        guard !forced, value != on else { return }
        UserDefaults.standard.set(value, forKey: Self.key)
        on = value
    }
}

/// Everything one house needs (the real one, or the demo house), made together, so going into or out of
/// the demo house replaces them all at once instead of mixing the two.
@MainActor
public final class AppSession {
    public let indigo: IndigoStore
    public let plugin: CompanionPlugin
    public let layout: LayoutStore
    public let screens: ScreenStore
    public let alerts: AlertsModel
    public let avControl: AVControl
    public let screenSync: ScreenSync
    public let profiles: ProfileStore
    public let id = UUID()

    public init(settings: ServerSettings, demo: Bool) {
        let indigo = IndigoStore(settings: settings)
        if demo { DemoHouse.load(into: indigo) }
        let plugin = CompanionPlugin(indigo: indigo)
        // The demo house has a plan store of its own, which never reads or writes the real house's plan.
        let layout = LayoutStore(demo: indigo.isDemo)
        layout.installDemo(from: indigo)
        layout.plugin = indigo.isDemo ? nil : plugin
        FloorplanImageLoader.shared.plugin = plugin
        StylizedPlanLoader.shared.plugin = plugin
        self.indigo = indigo
        self.plugin = plugin
        self.layout = layout
        // The demo house keeps its screens apart from real ones, and starts with an example screen.
        let screens = ScreenStore(demo: indigo.isDemo)
        screens.installDemo(from: indigo)
        self.screens = screens
        let alerts = AlertsModel(indigo: indigo, layout: layout, plugin: indigo.isDemo ? nil : plugin)
        if indigo.isDemo { alerts.pluginAlerts = DemoHouse.alerts }
        self.alerts = alerts
        avControl = AVControl(indigo: indigo, plugin: plugin)
        screenSync = ScreenSync(store: screens, plugin: plugin)
        HouseNames.shared.start(plugin: plugin, indigo: indigo)
        ThemeStore.shared.start(plugin: plugin, demo: indigo.isDemo)
        LinkedGroupStore.shared.start(plugin: plugin, demo: indigo.isDemo)
        SystemStore.shared.start(plugin: plugin, indigo: indigo)
        ActivityStore.shared.start(plugin: plugin, indigo: indigo)
        TagStore.shared.start(plugin: plugin, indigo: indigo)
        let profiles = ProfileStore(plugin: plugin, settings: settings, demo: indigo.isDemo)
        profiles.installDemo(indigo: indigo, screens: screens, layout: layout)
        self.profiles = profiles
        // The demo house shows with the real house's settings, but can't change where the key goes or who
        // may change it (round 3, security H1): its admin PIN is 1234 and it is never a kiosk.
        settings.isDemoSession = demo
        FindRecents.demo = demo
        // "Use the Saved Key Here" binds the saved API key to a new address only during an admin session
        // of the real house (round 4). In the demo it is refused anyway.
        settings.mayRebindKey = { [weak profiles] in
            guard let profiles, !profiles.demo else { return false }
            return profiles.isAdmin
        }
        // "Trust the New Certificate" and "Forget Saved Certificate" are checked again in the store, whatever
        // the screen offered (security M2; round 3, H1), by the strict rule: being offline opens nothing
        // (round 5, security M1).
        indigo.mayTrustCertificate = { [weak profiles] in profiles?.mayChangeProtection ?? false }
        // Features in testing: checked again in their store, whatever the page offered. An edit of a plan
        // still running when the Mac's plan editor is switched off is ended as Done ends it, saved, because
        // the Done button goes with the editor.
        TestingFeatures.shared.start(demo: demo, mayChange: { [weak profiles] in
            profiles?.mayChangeTestingFeatures ?? false
        }, willSwitchOff: { [weak layout, weak indigo] feature in
            switch feature {
            case .macPlanEditor:
                if let layout, let indigo, layout.isEditing { layout.endEditing(using: indigo) }
            case .tagControl, .keeper, .weatherSources, .drawnPlans:
                // Nothing under way: its buttons, page or choices go; widgets, checks and plans stay. A drawing being made
                // closes, and is kept on this device (`DrawnPlanDrafts`).
                break
            case .notifications:
                HomeNotifications.shared.stop()     // this device's; Prowl is each person's, kept by the plugin
            }
        })
        HomeNotifications.shared.start(demo: demo)
        if demo { DemoKeeper.checks = DemoKeeper.samples }
        if demo { DemoDrawing.install(layout, on: DrawnPlans.isOn) }
        if demo { DemoTags.install(indigo: indigo, screens: screens, on: TestingFeatures.shared.isOn(.tagControl)) }
        // What "Reset This Device's Connection" forgets of the house this session shows (`DeviceReset`);
        // the demo house has nothing of the real house's, and can't reset.
        if demo {
            settings.forgetHouseCopies = nil
        } else {
            let sync = screenSync
            settings.forgetHouseCopies = { [weak layout, weak sync] in
                DeviceReset.forgetHouseCopies(layout: layout, screenSync: sync)
            }
        }
    }
}
