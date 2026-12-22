import Foundation
import CoreGraphics
import Observation

/// One opening of the drawing screen: the drawing as it was, the changes on a copy, its draft on this device, and Done.
/// Nothing is shared until Done, and it needs no edit of the plans to be open.
@MainActor
@Observable
public final class DrawnPlanSession: Identifiable {
    public enum Outcome: Equatable {
        /// Stored. `note` says what, if anything, isn't done yet.
        case saved(note: String?)
        case changedByOthers
        case failed(String)
    }

    public let area: UUID
    /// Of a new plan; an existing one keeps its own.
    public let name: String?
    public private(set) var editor: DrawnPlanEditor
    /// The changes of an earlier time were taken up again.
    public private(set) var resumed = false
    public private(set) var isSaving = false
    /// This device's drawing of the plan that was finished and then not kept, because someone else's was: to be asked about
    /// before anything else (`openLost`, `forgetLost`).
    public private(set) var lost: DrawnPlanDrafts.Draft?

    private let opened: JSONValue?
    private let start: DrawnPlan
    private let startTrace: PlanTrace?
    private let drafts: DrawnPlanDrafts
    private let isDemo: Bool
    /// The editor's revision when nothing is unsaved.
    private var keptRevision = 0
    /// Finished here a moment ago, and not yet seen in the plans Indigo holds: not this opening's to forget.
    private var onItsWay: DrawnPlanDrafts.Draft?
    /// The pictures to trace used in this opening, by file: Undo can bring one back.
    private var traces: [UUID: PlatformImage] = [:]
    /// The house this was opened in: after a reset nothing of it is kept or stored.
    private weak var layout: LayoutStore?
    private let house: Int

    public var isNew: Bool { name != nil }
    /// There is something to lose.
    public var hasChanges: Bool { resumed || editor.settled != start || editor.trace != startTrace }
    /// This device has been reset since this was opened: the plan is of a house it doesn't know any more.
    public var isOfAnotherHouse: Bool { layout?.generation != house }
    /// The picture to trace as it shows now.
    public var tracePicture: PlatformImage? { active.trace.flatMap { traces[$0.file] } }

    /// The Indigo Mac is looking for walls in the picture to trace.
    public private(set) var finding: PlanFinding?
    /// Why that came to nothing.
    public var findingProblem: String?
    /// What it found, being checked. Until it is added nothing of it is in the drawing, or kept.
    public private(set) var check: PlanCheck?
    /// What the picture said about the scale, for asking about it once what was found has been added.
    public var scaleHint: PlanScaleHint? {
        guard let offered, !editor.plan.measured, editor.trace?.file == offered.file, abs(editor.plan.frame.scale / offered.scale - 1) < 1e-9 else { return nil }
        return offered.hint
    }
    /// With the picture it was read in and the scale the drawing had then: under another picture, or none, or at another
    /// scale, it says nothing.
    private var offered: (hint: PlanScaleHint, file: UUID?, scale: Double)?
    private var findingTask: Task<Void, Never>?
    /// What is on the screen to be changed: the drawing, or what was found for it.
    public var active: DrawnPlanEditor { check?.editor ?? editor }

    /// Opens a plan's drawing, with the changes left unfinished on this device if there are any. Nil when the plan has no
    /// drawing this build can change.
    public convenience init?(opening area: UUID, in layout: LayoutStore) {
        guard let stored = layout.drawing(in: area), let plan = try? DrawnPlanFile.read(stored) else { return nil }
        self.init(area: area, name: nil, opened: stored, start: plan, in: layout)
        let offer = drafts.offer(for: area, stored: stored)
        if let offer {
            if offer.finished { lost = offer } else { take(offer) }
        } else if let draft = drafts.draft(of: area), draft.finished {
            onItsWay = draft
        }
    }

    /// Begins a new plan's drawing, or goes on with one that was left.
    public convenience init(name: String, draft: DrawnPlanDrafts.Draft? = nil, in layout: LayoutStore) {
        self.init(area: draft?.area ?? UUID(), name: name, opened: nil, start: DrawnPlan(), in: layout)
        if let draft { take(draft) }
    }

    private init(area: UUID, name: String?, opened: JSONValue?, start: DrawnPlan, in layout: LayoutStore) {
        self.area = area
        self.name = name
        self.opened = opened
        self.start = start
        self.layout = layout
        house = layout.generation
        isDemo = layout.isDemo
        let drafts = DrawnPlanDrafts(demo: layout.isDemo)
        self.drafts = drafts
        // Pictures left by an opening that ended without a word (a crash).
        drafts.tidyTraces(of: area)
        let picture = Self.picture(drafts.place(of: area), drafts, area)
        startTrace = picture?.trace
        editor = DrawnPlanEditor(plan: start, trace: picture?.trace)
        if let picture { traces[picture.trace.file] = picture.image }
    }

    /// A picture to trace that is still on this device.
    private static func picture(_ trace: PlanTrace?, _ drafts: DrawnPlanDrafts, _ area: UUID) -> (trace: PlanTrace, image: PlatformImage)? {
        guard let trace, let image = drafts.trace(trace.file, of: area).flatMap({ PlatformImage(data: $0) }) else { return nil }
        return (trace, image)
    }

    private func take(_ draft: DrawnPlanDrafts.Draft) {
        guard let drawing = draft.drawing else { return }
        let picture = Self.picture(draft.trace, drafts, area)
        if let picture { traces[picture.trace.file] = picture.image }
        editor = DrawnPlanEditor(plan: drawing, trace: picture?.trace)
        keptRevision = 0
        offered = nil
        // Compared with the drawing as it was when those changes were begun, so a change by someone else since is asked
        // about, not replaced.
        begunOn = draft.opened
        resumed = true
    }

    /// The drawing a resumed draft was made on, where that isn't the one opened now.
    private var begunOn: JSONValue?

    /// Takes the drawing that lost up again. Done then asks whose to keep.
    public func openLost() {
        guard let lost else { return }
        self.lost = nil
        take(lost)
    }

    public func forgetLost() {
        lost = nil
        drafts.remove(area)
        drafts.tidyTraces(of: area)
    }

    /// Back to the plan as it is stored (a new one: empty), the earlier changes forgotten.
    public func startOver() {
        stopFinding()
        offered = nil
        editor = DrawnPlanEditor(plan: start, trace: editor.trace)
        resumed = false
        begunOn = nil
        keptRevision = 0
        drafts.remove(area)
    }

    // MARK: The draft

    /// Keeps the drawing on this device as it is now. After every change.
    public func keepDraft() {
        guard lost == nil, !isOfAnotherHouse, editor.revision != keptRevision else { return }
        keptRevision = editor.revision
        drafts.keep(draft(finished: false))
    }

    private func draft(finished: Bool) -> DrawnPlanDrafts.Draft {
        .init(area: area, name: name, opened: resumed ? begunOn : opened, plan: editor.settled,
              trace: editor.trace, finished: finished)
    }

    /// Closed without Done, the changes kept for another time.
    public func keepForLater() {
        stopFinding()
        guard !isOfAnotherHouse else { return }
        keepDraft()
        drafts.tidyTraces(of: area)
    }

    /// Closed without Done, and the changes are not wanted.
    public func discard() {
        stopFinding()
        guard lost == nil, !isOfAnotherHouse else { return }
        if let onItsWay { drafts.keep(onItsWay) } else { drafts.remove(area, trace: isNew) }
        drafts.tidyTraces(of: area)
    }

    // MARK: The picture to trace

    /// Takes a picture to trace over. On a new, empty plan the paper takes its shape. It stays on this device, unless the
    /// person asks for its walls to be found (`findWalls`).
    public func trace(_ data: Data) async -> Bool {
        let decoded = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let image = FloorplanImageLoader.decode(data, isPDF: data.starts(with: Data("%PDF".utf8)))?.cg else { return nil }
            return FloorplanImageLoader.encode(image, type: "public.png")
        }.value
        guard let decoded, let image = PlatformImage(data: decoded), image.size.width > 0, image.size.height > 0 else { return false }
        guard !isOfAnotherHouse, let file = drafts.keepTrace(decoded, of: area) else { return false }
        traces[file] = image
        if check != nil {
            // What was found in the picture before came while this one was being read. It would put that one back.
            check = nil
            findingProblem = PlanCheck.Problem.pictureChanged.errorDescription
        }
        editor.takeTrace(file, shape: image.size.height / image.size.width, fitPaper: isNew)
        // At once: a picture no draft names is one nobody wants.
        keepDraft()
        return true
    }

    /// Its file goes when the drawing is closed, until when Undo can bring it back.
    public func removeTrace() {
        editor.changeTrace { $0 = nil }
    }

    // MARK: Find Walls

    /// Sends the picture to trace to the Indigo Mac, which looks for walls, doors and windows in it, and then has what was
    /// found checked (`check`). Only after the person has said yes to sending it. Drawing can go on meanwhile.
    public func findWalls(_ link: PlanFinding.Link) {
        guard finding == nil, check == nil, !isSaving, !isOfAnotherHouse, let trace = editor.trace,
              let picture = drafts.trace(trace.file, of: area) else { return }
        let finding = PlanFinding(link)
        self.finding = finding
        findingProblem = nil
        findingTask = Task { [weak self] in
            do {
                guard let sent = await Task.detached(priority: .userInitiated, operation: { PlanFinding.toSend(picture) }).value else {
                    throw FoundPlan.Problem.unreadable
                }
                let found = try await finding.find(sent)
                finding.state = .reading
                var straight: Data?
                if abs(found.turned) >= 0.05 {
                    straight = await Task.detached(priority: .userInitiated) { PlanFinding.turned(picture, by: found.turned) }.value
                    guard straight != nil else { throw FoundPlan.Problem.unreadable }
                }
                let words = await link.words(straight ?? picture)
                try Task.checkCancellation()
                try self?.take(found, words, straight, for: trace)
                self?.endFinding(finding, nil)
            } catch {
                self?.endFinding(finding, Task.isCancelled ? nil : error.localizedDescription)
            }
        }
    }

    private func endFinding(_ ended: PlanFinding, _ problem: String?) {
        guard finding === ended else { return }
        finding = nil
        findingTask = nil
        findingProblem = isOfAnotherHouse ? nil : problem
    }

    /// Stops looking, on the Indigo Mac too, and drops what was found and isn't added.
    public func stopFinding() {
        findingTask?.cancel()
        findingTask = nil
        finding = nil
        check = nil
    }

    func take(_ found: FoundPlan, _ words: [PlanWord], _ straight: Data?, for trace: PlanTrace) throws {
        guard !isOfAnotherHouse, editor.trace?.file == trace.file else { throw PlanCheck.Problem.pictureChanged }
        editor.cancelDrag()
        editor.stopWall()
        editor.selection = nil
        editor.movingTrace = false
        let file = UUID()
        let new = try PlanCheck(found, words: words, on: editor.settledState, straight: straight.map { ($0, file) })
        if let straight, let image = PlatformImage(data: straight) { traces[file] = image }
        check = new
    }

    /// What was found goes into the drawing, as it is now, as one step of Undo. The picture lies straight from then on.
    /// Returns a long wall to ask the length of, where the drawing has no real scale yet.
    public func addFound() -> Int? {
        guard let check, !isOfAnotherHouse else { return nil }
        check.editor.cancelDrag()
        check.editor.stopWall()
        let found = check.editor.settled
        if let straight = check.straight, let file = check.base.trace?.file, drafts.keepTrace(straight, of: area, as: file) == nil {
            check.editor.problem = "The straightened picture couldn\u{2019}t be kept on this device. Is its storage full?"
            return nil
        }
        guard editor.changeState({ state in
            state = check.base
            state.plan = found
            try found.check()
        }) else {
            check.editor.problem = editor.problem
            editor.problem = nil
            return nil
        }
        offered = check.scaleHint.map { ($0, check.base.trace?.file, editor.settled.frame.scale) }
        self.check = nil
        keepDraft()
        guard !editor.settled.measured else { return nil }
        let new = found.walls.filter { check.isNew(.wall($0.id)) }
        return (new.isEmpty ? found.walls : new).max { $0.length < $1.length }?.id
    }

    // MARK: Done

    /// Sends the picture, then stores the drawing.
    public func finish(in layout: LayoutStore, using indigo: IndigoStore, pictures: DrawnPlanPictures?, replacing: Bool = false) async -> Outcome {
        guard !isSaving else { return .failed("It is being saved already.") }
        guard !isOfAnotherHouse else { return .failed(Self.reset) }
        stopFinding()
        editor.cancelDrag()
        editor.stopWall()
        guard !editor.settled.walls.isEmpty else { return .failed("Nothing is drawn yet. Draw a wall first.") }
        isSaving = true
        defer { isSaving = false }
        if isNew, layout.area(area) == nil { editor.change { try $0.trimPaper() } }
        editor.problem = nil
        let plan = editor.settled
        let begun = resumed ? begunOn : opened
        if !isNew, plan == start, !replacing, let begun, DrawnPlanFile.same(layout.drawing(in: area), begun),
           pictures == nil || layout.drawing(in: area).flatMap(DrawnPlanFile.picture) == plan.pictureName(area) {
            drafts.keepPlace(editor.trace, of: area)
            discard()
            return .saved(note: nil)
        }
        var sent: String?, note: String?
        do {
            guard isDemo || pictures != nil else { throw CompanionPlugin.PluginError.unavailable("The House Touch plugin isn\u{2019}t answering.") }
            sent = try await pictures?.send(plan, of: area)
        } catch {
            note = "The plan is saved, but its picture couldn\u{2019}t be sent to the Indigo Mac: \(DrawnPlanPictures.reason(error)) "
                + "Until it has been, older versions of the app, and devices with this feature off, don\u{2019}t show these changes. "
                + "This device tries again by itself whenever the app connects."
        }
        // The upload takes a while.
        guard !isOfAnotherHouse else { return .failed(Self.reset) }
        drafts.keep(draft(finished: true))
        switch layout.saveDrawing(plan, picture: sent, in: area, name: name, opened: begun, replacing: replacing, using: indigo) {
        case .saved:
            drafts.keepPlace(editor.trace, of: area)
            if isDemo { drafts.remove(area) } else { drafts.owe(area, sent == nil) }
            drafts.tidyTraces(of: area)
            if sent != nil { DrawnPlanUpkeep.shared.sent(area) }
            return .saved(note: note)
        case .changedByOthers:
            drafts.keep(draft(finished: false))
            return .changedByOthers
        case .refused(let why):
            drafts.keep(draft(finished: false))
            return .failed(why)
        }
    }

    private static let reset = "This device has been reset, and doesn\u{2019}t know this plan\u{2019}s house any more."
}

extension DrawnPlanEditor {
    /// Lays a new picture to trace under the drawing. `fitPaper`: an empty plan's paper takes the picture's shape.
    func takeTrace(_ file: UUID, shape: Double, fitPaper: Bool) {
        changeStateForTrace { plan, trace in
            if fitPaper, plan.isEmpty, shape.isFinite, shape > 0 {
                let long = max(plan.paper.width, plan.paper.height)
                plan.paper = CGSize(width: max(PlanLength.rounded(shape > 1 ? long / shape : long), 1),
                                    height: max(PlanLength.rounded(shape > 1 ? long : long * shape), 1))
            }
            trace = PlanTrace(shape: shape, on: plan.paper, file: file)
        }
    }
}
