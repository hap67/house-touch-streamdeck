import Foundation
import CoreGraphics

/// Storing a drawing. The drawing itself goes into its area of the shared layout, so it is saved, shared, kept for later
/// when offline, and asked about after a clash exactly as every other change to the plans is. Its picture goes to the
/// Indigo Mac first, under a name of its own, and the area names it as its image: that is what older apps, and devices
/// with the feature off, show.
extension LayoutStore {
    public enum DrawingSave: Equatable {
        case saved(UUID)
        /// Someone else changed this drawing, or chose another image for the plan, since it was opened here.
        case changedByOthers
        /// Not stored, with why. Nothing has changed.
        case refused(String)
    }

    /// What a drawing was when it was opened, to tell whether someone else has changed it since.
    public func drawing(in areaID: UUID) -> JSONValue? { area(areaID)?.drawing }

    /// Why the paper of this plan can't change size now, or nil when it can. Items are fractions of the paper: the shared
    /// ones move with it, in the same save; people's own are in saves of their own, which could arrive without this one.
    public func paperProblem(in areaID: UUID) -> String? {
        guard let area = area(areaID) else { return nil }
        if people.values.contains(where: {
            $0.placements[areaID.uuidString]?.isEmpty == false || $0.keptPlacements[areaID.uuidString]?.isEmpty == false
        }) {
            return "Someone has items of their own on this plan, which would end up in the wrong place. Take them off first."
        }
        if !area.keptPlacements.isEmpty {
            return "There are items on this plan from a newer version of the app, which would end up in the wrong place. Update the app first."
        }
        return nil
    }

    /// Stores a drawing as a plan's, or as a new plan. One change, on the plans as they are now: whatever others changed
    /// while it was being drawn stays.
    ///
    /// - `opened`: the drawing as it was when opened here; nil for a new plan.
    /// - `picture`: its picture's name on the Indigo Mac; nil where it couldn't be sent, and then the one older apps have
    ///   been showing stays.
    /// - `replacing`: the person has chosen to replace someone else's change of this drawing.
    ///
    /// Items placed on the plan stay where they are on the ground: they move from the paper of the drawing stored now,
    /// whoever made it, to this one's (`PaperMove`), or nothing is stored.
    @discardableResult
    public func saveDrawing(_ plan: DrawnPlan, picture: String?, in areaID: UUID, name: String? = nil,
                            opened: JSONValue?, replacing: Bool = false, using indigo: IndigoStore) -> DrawingSave {
        do { try plan.check() } catch { return .refused(error.localizedDescription) }
        if case .person(let person)? = editing {
            return .refused("\(Self.displayName(person))\u{2019}s items are being edited. Finish that first.")
        }
        if conflict != nil { return .refused("Someone else has changed the plans. Answer that question first.") }
        // An edit of the plan that was going on is saved and begun again, which takes in what others saved meanwhile:
        // sent on the old copy, an admin's save would replace it.
        let wasEditing = editing == .shared
        if wasEditing { endEditing(using: indigo) }
        func goOn() { if wasEditing { beginEditing(.shared) } }
        if conflict != nil { goOn(); return .refused("Someone else has changed the plans. Answer that question first.") }
        let new = area(areaID) == nil
        if new, name == nil {
            goOn()
            return .refused("This plan isn\u{2019}t there any more. Someone has deleted it.")
        }
        var items = PaperMove()
        if !new {
            // Only a plan that is a drawing: an image plan is never turned into one.
            guard let stored = area(areaID)?.storedDrawing else {
                goOn()
                return .refused("This plan isn\u{2019}t a drawing.")
            }
            if !replacing, !DrawnPlanFile.same(area(areaID)?.drawing, opened) { goOn(); return .changedByOthers }
            // What this build can't read it doesn't replace either.
            guard let old = try? DrawnPlanFile.read(stored) else {
                goOn()
                return .refused("This drawing was changed in a newer version of the app. Update the app first.")
            }
            items = PaperMove(from: old, to: plan)
            if !items.isNothing, let problem = paperProblem(in: areaID) { goOn(); return .refused(problem) }
            if !items.isNothing, let area = area(areaID), area.drawing == nil, !area.placements.isEmpty {
                // Placed on another image since: nothing says where on this paper that is.
                goOn()
                return .refused("Someone has given this plan another image, and what is placed on it would end up in the wrong place.")
            }
        }
        guard let placed = moved(area(areaID)?.placements ?? [], items) else {
            goOn()
            return .refused(PlanProblem.itemsOffPaper.localizedDescription)
        }
        beginEditing(.shared)
        guard editing == .shared else {
            let reason = editRefusal ?? "The plans can\u{2019}t be changed now."
            editRefusal = nil
            return .refused(reason)
        }
        if new { layout.areas.append(Area(id: areaID, name: name ?? "", darkMode: .invert)) }
        if let index = layout.areas.firstIndex(where: { $0.id == areaID }) {
            let shown = picture ?? layout.areas[index].storedDrawing.flatMap(DrawnPlanFile.picture)
            layout.areas[index].storedDrawing = DrawnPlanFile.write(plan, picture: shown)
            layout.areas[index].serverImage = shown
            layout.areas[index].imageName = nil
            layout.areas[index].imageURL = nil
            layout.areas[index].placements = placed
        }
        endEditing(using: indigo)
        goOn()
        return .saved(areaID)
    }

    /// The shared items moved with the paper; nil when one would be off it.
    private func moved(_ placements: [Placement], _ move: PaperMove) -> [Placement]? {
        guard !move.isNothing else { return placements }
        var off = false
        func shifted(_ x: Double, _ y: Double) -> CGPoint {
            let point = move.apply(CGPoint(x: x, y: y))
            // A hair outside is rounding, or an item that was on the edge.
            if !(-0.001...1.001).contains(point.x) || !(-0.001...1.001).contains(point.y) { off = true }
            return point
        }
        let result = placements.map { placement in
            var placement = placement
            let at = shifted(placement.x, placement.y)
            (placement.x, placement.y) = (at.x, at.y)
            if let x = placement.endX, let y = placement.endY {
                let end = shifted(x, y)
                (placement.endX, placement.endY) = (end.x, end.y)
            }
            placement.path = placement.path?.map { point in
                guard point.count == 2 else { return point }
                let at = shifted(point[0], point[1])
                return [at.x, at.y]
            }
            return placement.sanitized
        }
        return off ? nil : result
    }
}

// MARK: - The picture on the Indigo Mac

/// Sends drawings' pictures to the Indigo Mac, and takes away the ones nothing shows any more.
@MainActor
public struct DrawnPlanPictures {
    var upload: @MainActor (String, Data) async throws -> Void
    var list: @MainActor () async throws -> [CompanionPlugin.ImageInfo]
    var delete: @MainActor (String) async throws -> Void

    /// Nil without the plugin: there is nowhere to keep a picture.
    public init?(_ plugin: CompanionPlugin) {
        guard plugin.isAvailable else { return nil }
        self.init(upload: { try await plugin.uploadImage(name: $0, data: $1) }, list: { try await plugin.images() },
                  delete: { try await plugin.deleteImage($0) })
    }

    init(upload: @escaping @MainActor (String, Data) async throws -> Void,
         list: @escaping @MainActor () async throws -> [CompanionPlugin.ImageInfo],
         delete: @escaping @MainActor (String) async throws -> Void) {
        self.upload = upload
        self.list = list
        self.delete = delete
    }

    /// Draws and sends a plan's picture; its name, once the Indigo Mac has it.
    public func send(_ plan: DrawnPlan, of area: UUID) async throws -> String {
        let name = plan.pictureName(area)
        guard let data = await Task.detached(priority: .userInitiated, operation: { DrawnPlanPicture.png(plan) }).value else {
            throw CocoaError(.fileWriteUnknown)
        }
        // A person is waiting for it: the drawing is stored without its picture sooner than that.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await upload(name, data) }
            group.addTask { [patience] in
                try await Task.sleep(for: patience)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            try await group.next()
        }
        return name
    }

    var patience = Duration.seconds(20)

    /// How many pictures of one drawing stay. The last few, because a copy of the plans from a moment ago may still name
    /// one: on a device that is offline, or in a question about whose change to keep. The plugin holds 300 images in all.
    static let kept = 5

    /// Removes a drawing's older pictures. `named`: every picture the plans name, asked again before each one goes; nil
    /// while that isn't certain, and then nothing goes. What can't be removed now is next time.
    func tidy(_ area: UUID, named: () -> Set<String>?) async {
        guard let images = try? await list() else { return }
        let prefix = DrawnPlan.picturePrefix(area)
        let own = images.filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".png") }.sorted { $0.modified > $1.modified }
        for old in own.dropFirst(Self.kept) {
            guard let named = named() else { return }
            if !named.contains(old.name) { try? await delete(old.name) }
        }
    }

    /// Why a picture couldn't be sent, for the person: the plugin's own words where it gave any.
    static func reason(_ error: Error) -> String {
        switch error {
        case let error as CompanionPlugin.PluginError: return error.localizedDescription
        case is CocoaError: return "It couldn\u{2019}t be drawn."
        default: return "The Indigo Mac didn\u{2019}t answer."
        }
    }
}
