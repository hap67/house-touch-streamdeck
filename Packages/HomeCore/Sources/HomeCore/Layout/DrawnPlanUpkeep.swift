import Foundation

/// What is left to do after a drawing is stored, once it is certain what Indigo holds: forget its draft, send a picture
/// that couldn't be sent, and take old pictures away. Called whenever the plans, the connection or an edit may have changed.
@MainActor
public final class DrawnPlanUpkeep {
    public static let shared = DrawnPlanUpkeep()

    /// Plans whose pictures this device has added to since it last tidied.
    private var untidy: Set<UUID> = []
    /// Which picture was last tried on which connection (`IndigoStore.freshRound`): once on each.
    private var tried: [UUID: String] = [:]
    private var working = false
    private var again = false

    public init() {}

    func sent(_ area: UUID) { untidy.insert(area) }

    /// `pictures`: nil without the plugin. `allowed`: plans may be edited on this device.
    public func look(_ layout: LayoutStore, using indigo: IndigoStore, pictures: DrawnPlanPictures?, allowed: Bool) async {
        guard !working else { again = true; return }
        working = true
        defer { working = false }
        repeat {
            again = false
            guard let held = layout.settledPlan else { return }
            let drafts = DrawnPlanDrafts(demo: false)
            drafts.settle(with: held.areas, shown: Set(layout.layout.areas.map(\.id)))
            guard DrawnPlans.isOn, let pictures else { return }
            for area in drafts.owed() { await send(area, drafts, layout, indigo, pictures, allowed) }
            for area in untidy where layout.settledPlan != nil {
                untidy.remove(area)
                await pictures.tidy(area) {
                    layout.settledPlan.map { plan in
                        Set(plan.areas.flatMap { [$0.serverImage, $0.storedDrawing.flatMap(DrawnPlanFile.picture)] }.compactMap { $0 })
                    }
                }
            }
        } while again
    }

    /// Sends the picture this device owes, then names it in the plan: an ordinary change, made on the plan Indigo holds,
    /// and only where nobody is in the middle of anything.
    private func send(_ area: UUID, _ drafts: DrawnPlanDrafts, _ layout: LayoutStore, _ indigo: IndigoStore,
                      _ pictures: DrawnPlanPictures, _ allowed: Bool) async {
        guard let held = layout.settledPlan else { return }
        // Deleted, given another image, or changed in a newer version: no longer this device's to send.
        guard let stored = held.areas.first(where: { $0.id == area })?.drawing, let plan = try? DrawnPlanFile.read(stored),
              DrawnPlanFile.picture(stored) != plan.pictureName(area) else { return drafts.owe(area, false) }
        guard allowed, layout.editing == nil, let round = indigo.freshRound else { return }
        let name = plan.pictureName(area), this = "\(round) \(name)", house = layout.generation
        guard tried[area] != this else { return }
        tried[area] = this
        guard (try? await pictures.send(plan, of: area)) != nil, house == layout.generation else { return }
        guard layout.editing == nil, DrawnPlans.isOn,
              layout.settledPlan?.areas.first(where: { $0.id == area })?.drawing == stored else {
            tried[area] = nil               // when things are quiet again
            return
        }
        if case .saved = layout.saveDrawing(plan, picture: name, in: area, opened: stored, using: indigo) { untidy.insert(area) }
    }

    /// Reset This Device's Connection.
    func forgetHouse() {
        untidy = []
        tried = [:]
    }
}
