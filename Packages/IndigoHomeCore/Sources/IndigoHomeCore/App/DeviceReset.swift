import Foundation

/// "Reset This Device's Connection" (Settings › Connection; round 4, security M2; round 5, security L3
/// and L4, correctness L3 and L7; round 6, security L4, correctness L1 and L3), in the order it has to
/// happen:
///
/// 1. The admin session is ended with the plugin (`admin_lock`) while the key, the pinned certificate and
///    the trust delegate's home host are still there to send it, waiting up to `adminLockWait` seconds
///    for the answer.
/// 2. The settings forget the key, its binding, the addresses, the route and every saved certificate.
/// 3. The store forgets the connection's questions (a refused key, changed certificates) and everything
///    the old house sent, and the trust delegate its home host.
/// 4. The People copy, Profile proofs and admin state go ("this device had an admin" stays: round 6,
///    security L1).
/// 5. The old house's copies kept on this device go: plans and plan images, drawings not finished, stylized plans, names, tags,
///    A/V systems and activities, Find's Recent list, and dashboards held only as copies of the house's shared ones.
///    Dashboards made or changed here and not shared stay: they are the person's own work.
/// 6. Notifications on this device are switched off (`HomeNotifications`), and what was shown goes.
/// 7. Features in testing are switched off (`TestingFeatures`): after the plans are forgotten, so switching
///    the plan editor off has no edit left to save to the old house.
///
/// Anyone may run it outside the demo house: it sends the key nowhere, because it deletes it.
@MainActor
public enum DeviceReset {
    /// How long the reset waits for the plugin to hear that the admin session ended.
    public static let adminLockWait: Double = 2.5

    /// Returns whether it ran (never inside the demo house).
    @discardableResult
    public static func run(settings: ServerSettings, indigo: IndigoStore, profiles: ProfileStore) async -> Bool {
        guard !settings.isDemoSession, !indigo.isDemo else { return false }
        await profiles.endAdminSessionWaiting(timeout: adminLockWait)
        // The demo house may have been entered while that was away.
        guard !settings.isDemoSession, !indigo.isDemo, settings.resetConnection() else { return false }
        indigo.resetConnectionState()
        profiles.resetForNewConnection()
        settings.forgetHouseCopies?()
        HomeNotifications.shared.reset()
        TestingFeatures.shared.reset()
        return true
    }

    /// Step 5 for one real house's session (`AppSession` sets it as `ServerSettings.forgetHouseCopies`).
    static func forgetHouseCopies(layout: LayoutStore?, screenSync: ScreenSync?) {
        layout?.forgetHouse()
        screenSync?.forgetHouseCopies()
        FloorplanImageLoader.shared.forgetCachedImages()
        StylizedPlanLoader.shared.forgetCached()
        DrawnPlans.shared.forgetHouse()
        DrawnPlanDrafts(demo: false).forgetHouse()
        DrawnPlanUpkeep.shared.forgetHouse()
        HouseNames.shared.forgetHouse()
        ThemeStore.shared.forgetHouse()
        LinkedGroupStore.shared.forgetHouse()
        TagStore.shared.forgetHouse()
        SystemStore.shared.forgetHouse()
        ActivityStore.shared.forgetHouse()
        FindRecents.clear()
    }
}
