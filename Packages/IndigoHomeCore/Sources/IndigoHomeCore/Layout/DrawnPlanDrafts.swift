import Foundation
import CoreGraphics

/// The picture laid under a drawing to trace over: where it lies on the paper. The picture itself and its place stay on
/// this device and are never shared. The one exception is asked about each time: Find Walls has the Indigo Mac look at
/// the picture, which keeps nothing of it (`PlanFinding`).
public struct PlanTrace: Equatable, Codable, Sendable {
    /// In meters on the paper, from its top left. The height follows from the picture's shape.
    public var x: Double
    public var y: Double
    public var width: Double
    /// Height over width.
    public var shape: Double
    /// How strongly it shows, 0 to 1.
    public var strength: Double
    /// Its file on this device. Another picture is another file, so that Undo and Cancel bring back the one before.
    public let file: UUID

    public var height: Double { width * shape }

    /// As large as fits on the paper, in the middle.
    public init(shape: Double, on paper: CGSize, file: UUID = UUID()) {
        self.file = file
        let shape = shape.isFinite && shape > 0 ? min(max(shape, 0.02), 50) : 1
        self.shape = shape
        width = min(paper.width, paper.height / shape)
        x = (paper.width - width) / 2
        y = (paper.height - width * shape) / 2
        strength = 0.5
    }

    /// The paper or the scale changed: it goes along with the drawing.
    mutating func follow(from old: DrawnPlan.Frame, to new: DrawnPlan.Frame) {
        guard old != new else { return }
        let by = new.scale / old.scale
        x = (x - old.origin.x) * by + new.origin.x
        y = (y - old.origin.y) * by + new.origin.y
        width *= by
    }

    /// Read back from a file: anything that can't be drawn counts as no picture.
    var isUsable: Bool {
        [x, y, width, shape, strength].allSatisfy(\.isFinite) && abs(x) < 10_000 && abs(y) < 10_000
            && (0.01...10_000).contains(width) && (0.02...50).contains(shape) && (0...1).contains(strength)
    }
}

/// Drawings being made, kept in files on this device after every change, so a call, a crash or a closed window loses
/// nothing, and a drawing whose save lost a clash can be taken up again. One for each plan; never shared.
@MainActor
public struct DrawnPlanDrafts {
    public struct Draft: Codable, Equatable, Identifiable {
        public let area: UUID
        /// Of a new plan, not among the plans yet.
        public var name: String?
        /// The stored drawing it was begun on.
        public var opened: JSONValue?
        var plan: JSONValue
        public var trace: PlanTrace?
        /// Done was chosen, and the drawing handed to the plans. Kept until the plans Indigo holds have been seen to have
        /// it: where they turn out to have another, it lost a clash.
        public var finished: Bool
        public var saved: Date

        public var id: UUID { area }
        public var drawing: DrawnPlan? { try? DrawnPlanFile.read(plan) }

        public init(area: UUID, name: String?, opened: JSONValue?, plan: DrawnPlan, trace: PlanTrace?,
                    finished: Bool = false, saved: Date = Date()) {
            self.area = area
            self.name = name
            self.opened = opened
            self.plan = DrawnPlanFile.write(plan, picture: nil)
            self.trace = trace
            self.finished = finished
            self.saved = saved
        }
    }

    private let folder: String

    /// The demo house's are apart, like its plans.
    public init(demo: Bool) { folder = demo ? "Layout Demo/Drawn Plans" : "Drawn Plans" }

    private func file(_ area: UUID, _ kind: String) -> URL? { LayoutStore.cacheURL("\(folder)/\(area.uuidString).\(kind)") }

    public func keep(_ draft: Draft) {
        guard let url = file(draft.area, "json"), let data = try? JSONEncoder().encode(draft) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public func draft(of area: UUID) -> Draft? {
        guard let url = file(area, "json"), let data = try? Data(contentsOf: url),
              var draft = try? JSONDecoder().decode(Draft.self, from: data), draft.area == area, draft.drawing != nil else { return nil }
        if draft.trace?.isUsable == false { draft.trace = nil }
        return draft
    }

    /// Forgets a plan's draft. The picture to trace stays for the next time, unless `trace`: then nothing of the plan is
    /// left here.
    public func remove(_ area: UUID, trace: Bool = false) {
        delete(area, "json")
        guard trace else { return }
        delete(area, "trace.json")
        delete(area, "owed")
        tidyTraces(of: area)
    }

    private func delete(_ area: UUID, _ kind: String) {
        if let url = file(area, kind) { try? FileManager.default.removeItem(at: url) }
    }

    /// A draft worth offering when a plan's drawing is opened: changes left behind, or (`finished`) handed over and then
    /// lost to someone else's.
    public func offer(for area: UUID, stored: JSONValue?) -> Draft? {
        guard let draft = draft(of: area), let drawing = draft.drawing else { return nil }
        let shown = stored.flatMap { try? DrawnPlanFile.read($0) } == drawing
        return shown && (draft.finished || draft.trace == place(of: area)) ? nil : draft
    }

    /// Drawings of new plans that aren't among the plans, newest first: not finished, or `finished` and lost.
    public func unstored(_ plans: Set<String>) -> [Draft] {
        areas().compactMap(draft(of:)).filter { $0.name != nil && !plans.contains($0.area.uuidString) }
            .sorted { $0.saved > $1.saved }
    }

    private func files() -> [String] {
        guard let folder = file(UUID(), "json")?.deletingLastPathComponent().path else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }

    /// The plans something is kept of.
    private func areas() -> Set<UUID> {
        Set(files().compactMap { $0.split(separator: ".").first.flatMap { UUID(uuidString: String($0)) } })
    }

    /// The plans Indigo holds have been read. A finished drawing that is there has arrived, and its draft goes; what is
    /// left of a plan that has been deleted goes too, the picture to trace with it. Drawings that never became a plan
    /// stay. `shown`: the plans this device has.
    func settle(with held: [Area], shown: Set<UUID>) {
        for area in areas() {
            let draft = draft(of: area)
            if let plan = held.first(where: { $0.id == area }) {
                if draft != nil, offer(for: area, stored: plan.drawing) == nil { remove(area) }
            } else if !shown.contains(area), draft?.name == nil {
                remove(area, trace: true)
            }
        }
    }

    // MARK: A picture still to be sent

    /// This device stored a drawing without its picture, and is the one to send it (`DrawnPlanUpkeep`).
    func owe(_ area: UUID, _ owed: Bool) {
        if owed { file(area, "owed").map { try? Data().write(to: $0) } } else { delete(area, "owed") }
    }

    func owed() -> Set<UUID> {
        Set(files().filter { $0.hasSuffix(".owed") }.compactMap { UUID(uuidString: String($0.dropLast(5))) })
    }

    // MARK: The picture to trace

    /// Keeps a picture in a file of its own, and gives the file's name; nil when it couldn't be kept.
    public func keepTrace(_ picture: Data, of area: UUID, as id: UUID = UUID()) -> UUID? {
        guard let url = file(area, "\(id.uuidString).trace"), (try? picture.write(to: url, options: .atomic)) != nil else { return nil }
        return id
    }

    public func trace(_ id: UUID, of area: UUID) -> Data? { file(area, "\(id.uuidString).trace").flatMap { try? Data(contentsOf: $0) } }

    /// Deletes the pictures neither the draft nor the finished plan has any more. Not while the plan is being drawn:
    /// Undo may want one back.
    public func tidyTraces(of area: UUID) {
        let used = Set([draft(of: area)?.trace?.file, place(of: area)?.file].compactMap { $0 }.map { "\(area.uuidString).\($0.uuidString).trace" })
        for name in files() where name.hasPrefix(area.uuidString) && name.hasSuffix(".trace") && !used.contains(name) {
            delete(area, String(name.dropFirst(area.uuidString.count + 1)))
        }
    }

    /// Where the picture lay when the drawing was last finished.
    public func keepPlace(_ trace: PlanTrace?, of area: UUID) {
        guard let url = file(area, "trace.json") else { return }
        guard let trace, let data = try? JSONEncoder().encode(trace) else { return delete(area, "trace.json") }
        try? data.write(to: url, options: .atomic)
    }

    public func place(of area: UUID) -> PlanTrace? {
        guard let url = file(area, "trace.json"), let data = try? Data(contentsOf: url),
              let trace = try? JSONDecoder().decode(PlanTrace.self, from: data), trace.isUsable else { return nil }
        return trace
    }

    /// Reset This Device's Connection.
    public func forgetHouse() {
        guard let url = file(UUID(), "json")?.deletingLastPathComponent() else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
