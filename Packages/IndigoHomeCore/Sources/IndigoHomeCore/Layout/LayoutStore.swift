import SwiftUI
import Observation

/// Holds the floorplan layout in two layers:
/// - the shared plan (areas, images and items everyone sees), in the Indigo variable `floorplan_layout`;
/// - this person's own layer (extra items, hidden shared items), in `floorplan_user_<name>`.
/// Local caches let the app draw immediately at launch.
///
/// With the companion plugin installed, saves go through the plugin, which keeps each layer on the
/// Indigo Mac with a version number and refuses a save made against an older copy (someone else saved
/// in between); the app then asks which version to keep. The plugin mirrors every save into the same
/// variables, so reading still works over the variable feed. Without the plugin, saves go straight
/// into the variables as before.
@MainActor
@Observable
public final class LayoutStore {
    public static let variableName = "floorplan_layout"

    public static let personPrefix = "floorplan_user_"

    /// What's being edited: the shared plan, or one person's layer (by variable name).
    public enum Editing: Equatable {
        case shared
        case person(String)
    }

    /// An item as it should appear on the plan right now.
    public struct ShownPlacement: Identifiable {
        public let placement: Placement
        public let isPersonal: Bool
        /// A shared item this person has hidden (only shown while editing their items).
        public let isHidden: Bool
        public var id: UUID { placement.id }

        public init(placement: Placement, isPersonal: Bool, isHidden: Bool) {
            self.placement = placement
            self.isPersonal = isPersonal
            self.isHidden = isHidden
        }
    }

    public var layout: FloorplanLayout {
        didSet { placementIndex = nil }
    }
    /// Each device's first marker on any shared plan (in area order), built once per change of the layout:
    /// every list, widget and alert used to scan all plans for every device (review, 18 November 2026).
    @ObservationIgnored private var placementIndex: [Int: Placement]?
    /// Counts how often the index was built, for tests.
    @ObservationIgnored public private(set) var placementIndexBuilds = 0

    public var devicePlacements: [Int: Placement] {
        let current = layout                    // read every time, so a view using it follows changes
        if let placementIndex { return placementIndex }
        placementIndexBuilds += 1
        var index: [Int: Placement] = [:]
        for area in current.areas {
            for placement in area.placements where placement.kind == .device && index[placement.objectId] == nil {
                index[placement.objectId] = placement
            }
        }
        placementIndex = index
        return index
    }
    /// Everyone's personal layers, keyed by variable name (e.g. `floorplan_user_robin`).
    public private(set) var people: [String: PersonalLayout] = [:]
    public private(set) var editing: Editing?
    public var isEditing: Bool { editing != nil }

    /// True when the `floorplan_layout` variable exists in Indigo.
    public private(set) var sharedViaIndigo = false
    /// The person this device belongs to (a variable name), if set.
    public private(set) var owner: String?

    @ObservationIgnored private var lastRemoteJSON: String?
    @ObservationIgnored private var lastRemotePeople: [String: String] = [:]
    /// Per layer: someone else's copy that arrived from Indigo while this device was editing the layer, or
    /// waiting for the plugin's answer to a save of it; always the latest one seen. Taken in afterwards
    /// (`takePending`), unless a copy of this device's own replaced it in Indigo first.
    private var pending: [String: String] = [:]
    /// Undo and redo of the edit going on (see `undo`).
    private var history = PlanHistory()

    // What Indigo holds of each layer, as far as this device knows: what last arrived from Indigo, or what the
    // plugin said it saved. Handing a copy to the connection doesn't count. A layer that is exactly that isn't
    // sent (12 December 2026): before, Edit then Done sent the plan even when nothing had changed, which, from
    // an admin, replaced what someone else had saved meanwhile. Nil: nothing has arrived since launch.
    @ObservationIgnored private var storedShared: FloorplanLayout? { didSet { storedTurn += 1 } }
    /// Moves whenever more is known of the shared plan Indigo holds (`settledPlan`).
    public private(set) var storedTurn = 0
    @ObservationIgnored private var storedPeople: [String: PersonalLayout] = [:]
    /// Each layer as last read from the cache, taken in or saved: what an edit begun before Indigo's data
    /// arrives is compared with.
    @ObservationIgnored private var settledShared = FloorplanLayout()
    @ObservationIgnored private var settledPeople: [String: PersonalLayout] = [:]
    /// Per layer: the copy now on its way to the plugin, or waiting its turn.
    @ObservationIgnored private var inFlight: [String: SentCopy] = [:]
    /// Per layer, oldest first: copies sent that haven't come back from Indigo yet, so that one coming back
    /// isn't taken for someone else's.
    @ObservationIgnored private var awaiting: [String: [SentCopy]] = [:]
    private struct SentCopy {
        let json: String
        /// Which send it is: a change undone and done again is the same copy sent twice.
        let turn: Int
        /// The plugin said it saved it.
        var saved = false
    }
    @ObservationIgnored private var turns = 0
    /// Per layer: moves when the plugin kept someone else's copy, so saves queued behind that one are dropped.
    @ObservationIgnored private var keptCount: [String: Int] = [:]

    /// For tests: stands in for the plugin's save (layer, copy, base version, forced).
    @ObservationIgnored var pluginSaveForTests: ((String, String, Int, Bool) async throws -> CompanionPlugin.SaveResult)?
    /// For tests: stands in for writing a layer's variable (layer, copy, called if the sending fails later).
    @ObservationIgnored var variableSendForTests: ((String, String, @escaping @MainActor (String) -> Void) -> Bool)?

    /// The companion plugin, when the app has one (set at launch).
    @ObservationIgnored public var plugin: CompanionPlugin?
    /// Per layer: the stored version this device's copy is based on; nil when it isn't known (`base(for:)`).
    @ObservationIgnored private var baseVersions: [String: Int] = [:]
    /// Per layer: the JSON this device's copy is based on. A refused save whose "other" copy matches it
    /// isn't a real conflict (only the version number moved), so it's saved without asking.
    @ObservationIgnored private var baseJSON: [String: String] = [:] {
        didSet { if !unsentLayers.isEmpty { keepBases() } }
    }
    /// Saves run one after another, so each is based on the version the previous one produced.
    @ObservationIgnored private var saveChain: Task<Void, Never>?
    /// Moves on every `forgetHouse`: a plan save that was waiting (or on its way) when the house was
    /// forgotten drops its answer, so it can't mark the old house's plan unsent again (scrub D3).
    public private(set) var generation = 0

    /// A save the plugin refused because someone else saved in between.
    public struct SaveConflict: Identifiable {
        public let id = UUID()
        /// `floorplan_layout` or a person's variable name.
        public let layer: String
        public let mine: String
        public let theirs: String
        public let theirVersion: Int
        /// The plugin refused the save and left the choice to the person. False: the app asks by itself,
        /// before sending anything, and the plugin's clash rule hasn't been applied yet.
        public let refused: Bool

        public init(layer: String, mine: String, theirs: String, theirVersion: Int, refused: Bool) {
            self.layer = layer
            self.mine = mine
            self.theirs = theirs
            self.theirVersion = theirVersion
            self.refused = refused
        }
    }

    public private(set) var conflict: SaveConflict?
    /// The plugin's clash rule kept someone else's copy of a plan (plugin 0.16.0): its words, shown once
    /// with OK; the plan here already shows their copy.
    public var keptNotice: String?

    /// Layers saved on this device that the plugin didn't take (it refused, or didn't answer in time). A
    /// copy arriving from Indigo doesn't replace them silently: it is offered as a clash (Keep Mine / Use
    /// Theirs). Remembered across launches; cleared by a save that gets through or a clash settled
    /// (round-2 review, correctness L2: "your changes are kept on this device" wasn't true, the next
    /// update replaced them).
    public private(set) var unsentLayers: Set<String> = [] {
        didSet {
            guard unsentLayers != oldValue else { return }
            if unsentLayers.isEmpty { unsentReason = nil; unsentNeedsAdmin = false }
            if !isDemo { UserDefaults.standard.set(unsentLayers.sorted(), forKey: Self.unsentKey) }
            keptMine = keptMine.filter { unsentLayers.contains($0.key) }
            keepBases()
        }
    }
    private static let unsentKey = "layoutUnsentLayers"
    private static let basesKey = "layoutUnsentBases"
    /// Per waiting layer: Keep Mine was chosen and hasn't got through yet. False: the app had asked by itself, and
    /// the plugin hasn't judged it.
    @ObservationIgnored private var keptMine: [String: Bool] = [:] { didSet { if keptMine != oldValue { keepBases() } } }
    /// Per layer: the connection it was last sent on (`IndigoStore.freshRound`), so it isn't sent again by itself
    /// on the same one.
    @ObservationIgnored private var triedLayers: [String: Int] = [:]
    @ObservationIgnored private var keptBases: [String: String] = [:]

    /// Keeps the copy each waiting change was made on with its mark, so that after a relaunch the app still knows
    /// whether anyone else has changed the plan since. Not for a change kept over someone else's copy (Keep
    /// Mine): it wasn't made on that one, so after a relaunch it is asked about again.
    private func keepBases() {
        guard !isDemo else { return }
        let bases = baseJSON.filter { unsentLayers.contains($0.key) && keptMine[$0.key] == nil }
        guard bases != keptBases else { return }
        keptBases = bases
        UserDefaults.standard.set(bases, forKey: Self.basesKey)
    }
    /// Each layer's copy this device last sent (`write`), for `markArrived`.
    private var lastSent: [String: String] = [:]
    /// The plugin's last words about an unsent plan change (nil after a relaunch, or none given), for the
    /// status band's sheet (round-3 review, discoverability M2: the reason flashed once and was gone).
    public private(set) var unsentReason: String?
    /// The refusal was about permission or a PIN, so an admin can help (the sheet offers Unlock as Admin).
    public private(set) var unsentNeedsAdmin = false

    /// Drops unsent marks for personal layers that no longer exist here (round-3 review, threading L7: such
    /// a mark could never be sent or cleared, so the band stuck).
    private func pruneUnsent() {
        let gone = unsentLayers.filter { $0 != Self.variableName && people[$0] == nil }
        if !gone.isEmpty { unsentLayers.subtract(gone) }
    }

    /// A layer that was marked unsent turned out to have got through: its stored copy in Indigo is exactly
    /// what this device last sent (a save that timed out after the plugin had taken it; round-3 review,
    /// correctness M2). The copy becomes the base for the next save.
    ///
    /// Compared with what was last sent (`lastSent`), not what last arrived (round-4 review, correctness
    /// M1): a refused layer's unchanged copy arriving again used to look like "it got through", dropping the
    /// mark so the next copy replaced the change. Nothing sent since launch, nothing can have arrived.
    private func markArrived(_ layer: String, json: String) {
        guard unsentLayers.contains(layer), conflict?.layer != layer, lastSent[layer] == json else { return }
        // Undone since (`putBack`): it did get there, so now the undoing is what waits.
        if same(layer, json, self.json(of: layer)) { unsentLayers.remove(layer) }
        setStored(layer, json)
        baseVersions[layer] = nil           // published just after the copy itself: worked out at the next save
    }

    /// Sends what waits by itself when Indigo is back (owner, 12 December 2026), but only a change made on
    /// exactly the copy Indigo holds now. Where Indigo already holds the change, it only stops waiting; where it
    /// holds anything else, the app asks, and sends nothing first. Not forced, and no undo step.
    ///
    /// Call whenever the connection, Indigo's variables, an edit or a question may have changed. Once for each
    /// connection (`triedLayers`): what fails again waits for Send Again, or for the next one.
    /// `allowed`: plans may be edited on this device.
    public func sendWaiting(using indigo: IndigoStore, allowed: Bool) {
        guard allowed, !isDemo, !indigo.isDemo, let round = indigo.freshRound else { return }
        pruneUnsent()
        for layer in unsentLayers.sorted() {
            guard editing == nil, conflict == nil else { return }
            guard inFlight[layer] == nil, let mine = json(of: layer),
                  let held = indigo.variable(named: layer)?.value, !Self.isBlank(held) else { continue }
            _ = ownCopyArrived(layer, held)             // an earlier change of this device's, perhaps
            if same(layer, held, mine) {
                unsentLayers.remove(layer)
                setStored(layer, held)
                baseVersions[layer] = nil               // worked out at the next save
                keepHere(layer)
            } else if same(layer, held, baseJSON[layer]) {
                guard triedLayers[layer] != round else { continue }
                // The number of the copy Indigo holds, which is the one this change was made on. Not after a
                // Keep Mine the plugin hasn't judged: see `base(for:)`.
                if keptMine[layer] != false, let plugin, plugin.isAvailable {
                    baseVersions[layer] = max(plugin.version(of: layer), baseVersions[layer] ?? 0)
                }
                send(layer, mine, indigo, automatic: true)
            } else {
                offerClash(layer, mine: mine, theirs: held)
            }
        }
    }

    private func send(_ layer: String, _ json: String, _ indigo: IndigoStore, automatic: Bool = false) {
        if layer == Self.variableName { lastRemoteJSON = json } else { lastRemotePeople[layer] = json }
        write(json, layer: layer, using: indigo, automatic: automatic)
    }

    /// Sends the layers waiting as unsent again (the status band's "Send Again").
    public func retryUnsent(using indigo: IndigoStore) {
        pruneUnsent()
        for layer in unsentLayers {
            if let json = json(of: layer) { send(layer, json, indigo) }
        }
    }

    /// A copy from Indigo arrived for a layer whose change here wasn't sent: offered as a clash instead
    /// of replacing it. True when it was (the caller then leaves the layer alone).
    /// `mine` is only worked out when the layer is unsent (round-3 review, threading L6: the whole plan was
    /// encoded on every incoming change).
    private func offerClashIfUnsent(_ layer: String, theirs: String, mine: @autoclosure () -> String?) -> Bool {
        guard unsentLayers.contains(layer), let mine = mine() else { return false }
        if same(layer, theirs, mine) {
            unsentLayers.remove(layer)
            return false
        }
        // The waiting change was undone: there is nothing of this device's to ask about, theirs comes in.
        if same(layer, mine, baseJSON[layer]) {
            unsentLayers.remove(layer)
            return false
        }
        // Nobody else changed it since: nothing to ask, the change only waits to be sent (the status band).
        if same(layer, theirs, baseJSON[layer]) {
            withdrawQuestion(layer)
            return true
        }
        offerClash(layer, mine: mine, theirs: theirs)
        return true
    }

    /// Indigo holds the copy this change was made on again: the change a question was about has been undone. Use
    /// Theirs would bring back here what nobody has any more. This device's change goes on waiting.
    private func withdrawQuestion(_ layer: String) {
        if conflict?.layer == layer { conflict = nil }
    }

    /// Asks Keep Mine / Use Theirs. One question at a time: a layer that finds another layer's question
    /// waiting stays unsent, and asks when it is sent again.
    private func offerClash(_ layer: String, mine: String, theirs: String) {
        guard conflict == nil || conflict?.layer == layer else { return }
        endHistory(layer)
        conflict = SaveConflict(layer: layer, mine: mine, theirs: theirs, theirVersion: plugin?.version(of: layer) ?? 0,
                                refused: false)
    }

    /// Layers (`floorplan_layout` or a person's variable name) whose stored copy in Indigo this device
    /// couldn't read at all. Editing them here is refused until a readable copy arrives: this device's own
    /// copy is older, and saving it would replace everyone else's changes (16 November 2026).
    public private(set) var unreadableLayers: Set<String> = []
    /// Why an edit was just refused, for the person to read (nil when nothing to say).
    public var editRefusal: String?

    /// True for the demo house's plan store: it reads and writes only its own files (in "Layout Demo"),
    /// never the real house's cached plan, and never the Indigo variables or the plugin. Before this the
    /// demo house showed the real house's cached plans in its sidebar (polish batch 4, 17 November 2026).
    public let isDemo: Bool
    private var layoutFile: String { Self.layoutFile(demo: isDemo) }
    private var peopleFile: String { Self.peopleFile(demo: isDemo) }
    private static func layoutFile(demo: Bool) -> String { demo ? "Layout Demo/floorplan_layout.json" : "floorplan_layout.json" }
    private static func peopleFile(demo: Bool) -> String { demo ? "Layout Demo/floorplan_people.json" : "floorplan_people.json" }

    public init(demo: Bool = false) {
        isDemo = demo
        layout = Self.load(FloorplanLayout.self, file: Self.layoutFile(demo: demo)) ?? FloorplanLayout()
        people = demo ? [:] : (Self.load([String: PersonalLayout].self, file: Self.peopleFile(demo: demo)) ?? [:])
        settledShared = layout
        settledPeople = people
        let waiting = demo ? [] : Set(UserDefaults.standard.stringArray(forKey: Self.unsentKey) ?? [])
        unsentLayers = waiting
        keptBases = demo ? [:] : UserDefaults.standard.dictionary(forKey: Self.basesKey) as? [String: String] ?? [:]
        baseJSON = keptBases.filter { waiting.contains($0.key) }
    }

    /// "Reset This Device's Connection" (round 5, security L4): the old house's plans, everyone's own
    /// items and any plan change not yet sent are forgotten, here and in the cached files, so they don't
    /// show on a device that is no longer locked. The next house's plan arrives with its variables.
    public func forgetHouse() {
        guard !isDemo else { return }
        generation += 1
        saveChain?.cancel()
        saveChain = nil
        editing = nil
        history = PlanHistory()
        layout = FloorplanLayout()
        people = [:]
        sharedViaIndigo = false
        lastRemoteJSON = nil
        lastRemotePeople = [:]
        pending = [:]
        storedShared = nil
        storedPeople = [:]
        settledShared = layout
        settledPeople = [:]
        inFlight = [:]
        awaiting = [:]
        keptCount = [:]
        baseVersions = [:]
        baseJSON = [:]
        keptMine = [:]
        triedLayers = [:]
        lastSent = [:]
        conflict = nil
        unsentLayers = []
        unreadableLayers = []
        editRefusal = nil
        for file in [layoutFile, peopleFile] {
            if let url = Self.cacheURL(file) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// "floorplan_user_robin" → "Robin".
    public static func displayName(_ variable: String) -> String {
        let name = variable.hasPrefix(personPrefix) ? String(variable.dropFirst(personPrefix.count)) : variable
        return name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// People whose variables exist in Indigo, sorted by name.
    public var personVariables: [String] {
        lastRemotePeople.keys.sorted()
    }

    /// The person whose view is shown: the one being edited, else this device's owner.
    private var viewer: String? {
        if case .person(let name) = editing { return name }
        return owner
    }

    private var viewerLayer: PersonalLayout {
        viewer.flatMap { people[$0] } ?? PersonalLayout()
    }

    // MARK: - Start page

    /// The area this device opens on: its person's chosen start area if it still exists, else the first area.
    public var startAreaID: UUID? {
        if let id = owner.flatMap({ people[$0]?.startArea }), area(id) != nil { return id }
        return layout.areas.first?.id
    }

    /// The start area of the person being edited (nil while not editing a person).
    public var editedStartArea: UUID? {
        guard case .person(let name) = editing else { return nil }
        return people[name]?.startArea
    }

    /// While editing a person's layer: sets the area the app opens on for them (nil: the first area).
    public func setStartArea(_ id: UUID?) {
        guard case .person(let name) = editing else { return }
        var layer = people[name] ?? PersonalLayout()
        layer.startArea = id
        people[name] = layer
    }

    // MARK: - Editing

    public func beginEditing(_ target: Editing) {
        let layer = Self.layerName(target)
        if unreadableLayers.contains(layer) {
            let what = target == .shared ? "The shared plan" : "\(Self.displayName(layer))\u{2019}s items"
            editRefusal = "\(what) stored in Indigo couldn\u{2019}t be read on this device, so it still shows an "
                + "older copy. Editing that copy would replace everyone else\u{2019}s changes. Update the app, "
                + "or edit the plan on another device."
            return
        }
        editing = target
        history = PlanHistory()
        noteBase(Self.layerName(target))
    }

    /// Notes what an edit starts from, so a save can tell if someone else saved meanwhile. A change still
    /// waiting, or on its way, keeps the base it was made on.
    private func noteBase(_ layer: String) {
        guard !unsentLayers.contains(layer), conflict?.layer != layer, inFlight[layer] == nil else { return }
        awaiting[layer]?.removeAll { $0.saved }
        guard hasStored(layer) else {
            // Nothing has arrived from Indigo yet: this copy is from last time, and may be old.
            baseVersions[layer] = nil
            baseJSON[layer] = json(of: layer, shared: settledShared, people: settledPeople)
            return
        }
        guard let plugin, plugin.isAvailable else { baseVersions[layer] = nil; return }
        // The plugin's answer to a save can be ahead of the number it publishes.
        baseVersions[layer] = max(plugin.version(of: layer), baseVersions[layer] ?? 0)
    }

    public static func layerName(_ target: Editing) -> String {
        switch target {
        case .shared: return variableName
        case .person(let name): return name
        }
    }

    public func endEditing(using indigo: IndigoStore) {
        guard let target = editing else { return }
        save(using: indigo)
        cancelEditing(using: indigo)
    }

    /// Ends an edit without saving (a new plan that was cancelled), and takes in someone else's copy that
    /// arrived from Indigo meanwhile.
    public func cancelEditing(using indigo: IndigoStore) {
        guard let target = editing else { return }
        editing = nil
        history = PlanHistory()
        takePending(Self.layerName(target), indigo)
    }

    /// Saves the layer being edited, both locally and to Indigo, when it has changes Indigo doesn't hold.
    public func save(using indigo: IndigoStore) {
        history.endRun()
        guard let editing, !putBack(Self.layerName(editing)), needsSending(editing, indigo) else { return }
        save(editing, using: indigo)
    }

    /// A change that was still waiting has been undone (or put back by hand): the layer is exactly the copy the
    /// change was made on, and this device has nothing of its own to send. Sent all the same, over a save of
    /// someone else's made on that copy, it would put back just what theirs replaced, and the plugin locks the
    /// plan for that (`clash_rules.py`). True when nothing is to be sent.
    private func putBack(_ layer: String) -> Bool {
        guard unsentLayers.contains(layer), inFlight[layer] == nil, conflict?.layer != layer,
              same(layer, json(of: layer), baseJSON[layer]) else { return false }
        keepHere(layer)
        // After an answer that never came, the change may yet turn out to be in Indigo: then it is still to be
        // undone there (`markArrived`), so the layer goes on waiting until Indigo's copy says which.
        if pending[layer] != nil || awaiting[layer]?.contains(where: { !$0.saved }) != true {
            unsentLayers.remove(layer)
        }
        return true
    }

    /// Keeps a layer's copy in this device's files, as saved.
    private func keepHere(_ layer: String) {
        if layer == Self.variableName {
            settledShared = layout
            Self.store(layout, file: layoutFile)
        } else {
            settledPeople[layer] = people[layer]
            Self.store(people, file: peopleFile)
        }
    }

    // MARK: - Undo

    /// Undo goes back over this edit's own changes to a plan's items, newest first, to the start of the edit or
    /// to where someone else's copy of the layer last came in, whichever is later. A step is a change like any
    /// other: it is saved and shared at once, on the version this device's copy is based on.
    ///
    /// Someone else's copy ends what can be undone, so an old plan never goes back over their changes: when it
    /// arrives from Indigo during the edit (nothing can be undone while it is held back), when the app asks
    /// Keep Mine / Use Theirs, and when theirs is taken in.
    public func canUndo(in area: UUID) -> Bool { canStep(redo: false, in: area) }
    public func canRedo(in area: UUID) -> Bool { canStep(redo: true, in: area) }

    /// Someone else's copy of what is being edited has arrived, and waits for the edit to end.
    public var othersChanged: Bool { editing.map { pending[Self.layerName($0)] != nil } ?? false }

    private func canStep(redo: Bool, in area: UUID) -> Bool {
        guard let editing, !othersChanged, conflict?.layer != Self.layerName(editing) else { return false }
        return history.next(redo, in: area) != nil
    }

    @discardableResult
    public func undo(in area: UUID, using indigo: IndigoStore) -> Bool { step(redo: false, in: area, indigo) }
    @discardableResult
    public func redo(in area: UUID, using indigo: IndigoStore) -> Bool { step(redo: true, in: area, indigo) }

    private func step(redo: Bool, in area: UUID, _ indigo: IndigoStore) -> Bool {
        guard canStep(redo: redo, in: area), let step = history.next(redo, in: area) else { return false }
        switch step.change {
        case .items(let before, let after):
            let (from, to) = redo ? (before, after) : (after, before)
            // Changed some other way since (it shouldn't happen): taking the step back would undo that too.
            guard items(in: area) ?? [] == from ?? [] else {
                history.forget(area)
                return false
            }
            setItems(to, in: area)
        case .hidden(let id, let was):
            setHidden(id, redo ? !was : was)
        }
        history.moveNext(redo: redo, in: area)
        save(using: indigo)
        return true
    }

    /// The items of a plan in the layer being edited; nil when the layer has no list for it.
    private func items(in area: UUID) -> [Placement]? {
        switch editing {
        case .shared: return self.area(area)?.placements
        case .person(let name): return people[name]?.placements[area.uuidString]
        case nil: return nil
        }
    }

    private func setItems(_ items: [Placement]?, in area: UUID) {
        switch editing {
        case .shared: mutateArea(area) { $0.placements = items ?? [] }
        case .person(let name): people[name, default: PersonalLayout()].placements[area.uuidString] = items
        case nil: break
        }
    }

    private func setHidden(_ id: UUID, _ hidden: Bool) {
        guard case .person(let name) = editing else { return }
        if hidden {
            people[name, default: PersonalLayout()].hidden.insert(id)
        } else {
            people[name, default: PersonalLayout()].hidden.remove(id)
        }
    }

    /// Someone else's copy held back isn't what Indigo holds any more. Where this device's change replaced it, an
    /// undo would send the plan from before theirs, so what can be undone ends there.
    private func dropPending(_ layer: String) {
        if pending.removeValue(forKey: layer) != nil { endHistory(layer) }
    }

    /// Someone else's copy of a layer has come into the edit: what was done before it can't be undone over it.
    private func endHistory(_ layer: String) {
        if editing.map(Self.layerName) == layer { history = PlanHistory() }
    }

    private func save(_ target: Editing, using indigo: IndigoStore) {
        switch target {
        case .shared: saveShared(using: indigo)
        case .person(let name): savePerson(name, using: indigo)
        }
    }

    /// Whether a layer differs from the copy Indigo holds, as far as this device knows. An unchanged layer is
    /// never sent: on top of someone else's later save it would undo that (and the plugin would lock the plan).
    private func needsSending(_ target: Editing, _ indigo: IndigoStore) -> Bool {
        let layer = Self.layerName(target)
        if let going = inFlight[layer] { return going.json != json(of: layer) }
        if unsentLayers.contains(layer) || conflict?.layer == layer { return true }
        // Written into the variable and not seen back yet: it may not have got there.
        if let last = awaiting[layer]?.last, !last.saved, !same(layer, last.json, indigo.variable(named: layer)?.value) {
            return true
        }
        if hasStored(layer) {
            return target == .shared ? storedShared != layout : storedPeople[layer] != people[layer] ?? PersonalLayout()
        }
        // Nothing has arrived since launch. Indigo answering without such a variable: nobody has stored it.
        if Self.hasAnswered(indigo), indigo.variable(named: layer) == nil {
            return target == .shared ? !layout.areas.isEmpty : people[layer] ?? PersonalLayout() != PersonalLayout()
        }
        return target == .shared ? settledShared != layout
            : settledPeople[layer] ?? PersonalLayout() != people[layer] ?? PersonalLayout()
    }

    /// Takes in someone else's copy held back (`pending`), once nothing of this device's is in its way.
    private func takePending(_ layer: String, _ indigo: IndigoStore) {
        guard inFlight[layer] == nil, editing.map(Self.layerName) != layer,
              let json = pending.removeValue(forKey: layer) else { return }
        if layer == Self.variableName { applyRemote(json, indigo: indigo) } else { applyPerson(layer, json) }
    }

    // MARK: - What Indigo holds

    /// The shared plan Indigo holds, while this device shows exactly that: no change of its own waiting, on its way or
    /// in a question, and nobody else's held back. Nil otherwise. `storedTurn` moves when it may have changed.
    public var settledPlan: FloorplanLayout? {
        let layer = Self.variableName
        guard !isDemo, !unsentLayers.contains(layer), inFlight[layer] == nil, conflict?.layer != layer, pending[layer] == nil,
              let storedShared, storedShared == layout else { return nil }
        return storedShared
    }

    /// Connected, with Indigo's variables read: a variable that isn't there doesn't exist.
    private static func hasAnswered(_ indigo: IndigoStore) -> Bool { indigo.isConnected && !indigo.variables.isEmpty }

    /// Call when Indigo has connected and its variables have arrived. In a house with neither the plugin nor
    /// a variable for a layer, a change made before connecting has nowhere to go: it stays on this device and
    /// isn't shown as waiting.
    public func indigoAnswered(_ indigo: IndigoStore) {
        guard !isDemo, Self.hasAnswered(indigo), plugin?.isAvailable != true else { return }
        unsentLayers.subtract(unsentLayers.filter { indigo.variable(named: $0) == nil })
    }

    /// Whether the shared plan here is the one Indigo holds now (a change of this device's own may be on top), or
    /// Indigo has answered that there is none. False while it is last time's copy, or one this build can't read.
    public func hasReadPlan(_ indigo: IndigoStore) -> Bool {
        if isDemo { return true }
        guard indigo.freshRound != nil else { return false }
        guard let held = indigo.variable(named: Self.variableName)?.value, !Self.isBlank(held) else { return true }
        guard !unreadableLayers.contains(Self.variableName), pending[Self.variableName] == nil, let storedShared,
              let now = Self.decoded(FloorplanLayout.self, held) else { return false }
        return now == storedShared
    }

    private func hasStored(_ layer: String) -> Bool {
        layer == Self.variableName ? storedShared != nil : storedPeople[layer] != nil
    }

    /// Notes the copy of a layer Indigo holds; this device's next change is based on it.
    private func setStored(_ layer: String, _ json: String) {
        baseJSON[layer] = json
        if layer == Self.variableName {
            storedShared = Self.decoded(FloorplanLayout.self, json)
        } else {
            storedPeople[layer] = Self.isBlank(json) ? PersonalLayout() : Self.decoded(PersonalLayout.self, json)
        }
    }

    /// A layer's copy as this device has it, as it would be sent.
    private func json(of layer: String) -> String? { json(of: layer, shared: layout, people: people) }

    private func json(of layer: String, shared: FloorplanLayout, people: [String: PersonalLayout]) -> String? {
        layer == Self.variableName ? Self.encodedJSON(shared) : Self.encodedJSON(people[layer] ?? PersonalLayout())
    }

    /// True when two copies of a layer say the same (a field written out or left out at its default is the same).
    private func same(_ layer: String, _ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        if a == b || Self.sameContent(a, b) { return true }
        if layer == Self.variableName {
            guard let x = Self.decoded(FloorplanLayout.self, a) else { return false }
            return x == Self.decoded(FloorplanLayout.self, b)
        }
        guard let x = Self.decoded(PersonalLayout.self, a) else { return false }
        return x == Self.decoded(PersonalLayout.self, b)
    }

    /// The copy in a layer's variable, when someone else changed it since the copy this device's change is
    /// based on; nil when they didn't, or there is nothing to compare.
    private func newerCopy(_ layer: String, than mine: String, _ indigo: IndigoStore) -> String? {
        guard let held = indigo.variable(named: layer)?.value, !Self.isBlank(held),
              awaiting[layer]?.contains(where: { $0.json == held }) != true,
              !same(layer, held, baseJSON[layer]), !same(layer, held, mine) else { return nil }
        return held
    }

    private enum OwnCopy { case no, earlier, latest }

    /// A copy arrived from Indigo: whether it is one this device sent. Then whatever it held back from someone
    /// else before that has been replaced.
    private func ownCopyArrived(_ layer: String, _ json: String) -> OwnCopy {
        guard let copies = awaiting[layer], let index = copies.firstIndex(where: { $0.json == json }) else { return .no }
        let rest = Array(copies[(index + 1)...])
        awaiting[layer] = rest.isEmpty ? nil : rest
        dropPending(layer)
        // The plugin may already have said that a later one is saved.
        if !rest.contains(where: \.saved) { setStored(layer, json) }
        markArrived(layer, json: json)
        return rest.isEmpty ? .latest : .earlier
    }

    /// Whether this device's copy of a layer stays as it is although Indigo holds another one: it is being
    /// edited, or its change is waiting.
    private func staysAsItIs(_ layer: String) -> Bool {
        editing.map(Self.layerName) == layer || unsentLayers.contains(layer) || conflict?.layer == layer
    }

    // MARK: - Sync with Indigo: shared plan

    /// Call whenever the `floorplan_layout` variable's value changes (or appears/disappears).
    public func applyRemote(_ json: String?, indigo: IndigoStore) {
        guard !isDemo else { return }   // the demo house's plan never comes from Indigo
        guard let json else {
            sharedViaIndigo = false
            return
        }
        sharedViaIndigo = true
        let layer = Self.variableName
        switch ownCopyArrived(layer, json) {
        case .earlier: return               // a later one of this device's is on its way
        case .latest:
            lastRemoteJSON = json
            if staysAsItIs(layer) || storedShared == layout { return }
        case .no:
            guard json != lastRemoteJSON else {
                dropPending(layer)
                markArrived(layer, json: json)
                return
            }
        }
        if Self.isBlank(json) {
            pending[layer] = nil
            lastRemoteJSON = json
            // The variable was just created: seed it with whatever this device has.
            if !layout.areas.isEmpty { saveShared(using: indigo) }
            return
        }
        // Don't yank the plan out from under an edit in progress, or replace a save whose answer is still out.
        if editing == .shared || inFlight[layer] != nil {
            holdBack(layer, json)
            return
        }
        pending[layer] = nil
        lastRemoteJSON = json
        noticeLostSend(layer, json)
        // A change saved here that didn't get through isn't replaced without asking.
        if offerClashIfUnsent(layer, theirs: json, mine: Self.encodedJSON(layout)) { return }
        guard let decoded = Self.decoded(FloorplanLayout.self, json) else {
            // Unreadable as a whole (single items that can't be read are kept as they came). Keep showing
            // this device's copy, but don't take the stored copy as the base for an edit.
            unreadableLayers.insert(layer)
            return
        }
        unreadableLayers.remove(layer)
        awaiting[layer] = nil
        // Which version this copy is isn't known: it may be an older one, coming late behind the answer to a
        // save. Kept, that answer's number would let the next edit replace the newer copy without a word.
        baseVersions[layer] = nil
        baseJSON[layer] = json
        storedShared = decoded
        settledShared = decoded
        if decoded != layout {
            layout = decoded
            Self.store(layout, file: layoutFile)
        }
    }

    /// Someone else's copy of a layer arrived during an edit of it, or while a save of it is out. One that
    /// says the same as the copy the edit began from is no news.
    private func holdBack(_ layer: String, _ json: String) {
        guard same(layer, json, baseJSON[layer]) else {
            pending[layer] = json
            endHistory(layer)
            return
        }
        pending[layer] = nil
        withdrawQuestion(layer)
        if inFlight[layer] == nil { setStored(layer, json) }
    }

    /// A change written into the variable, and Indigo, asked afresh, still holds the copy from before: it was
    /// lost on the way without a word, so it waits like any other unsent one.
    private func noticeLostSend(_ layer: String, _ json: String) {
        guard let last = awaiting[layer]?.last, !last.saved, same(layer, json, baseJSON[layer]) else { return }
        awaiting[layer] = nil
        wait(layer, "Indigo didn\u{2019}t get the change.")
    }

    /// Marks a layer's change as waiting (the status band), with the reason.
    private func wait(_ layer: String, _ reason: String?) {
        unsentLayers.insert(layer)
        unsentReason = reason
        unsentNeedsAdmin = false
    }

    /// Writes the demo house's plan to its own file (nothing else; see `installDemo`).
    public func saveDemo() {
        guard isDemo else { return }
        Self.store(layout, file: layoutFile)
    }

    private func saveShared(using indigo: IndigoStore) {
        Self.store(layout, file: layoutFile)
        guard let json = Self.encodedJSON(layout) else { return }
        settledShared = layout
        lastRemoteJSON = json
        write(json, layer: Self.variableName, using: indigo)
    }

    /// Sends a layer to the plugin (with the version check) or, without the plugin, into its variable.
    /// Never forced past the version check. `again`: sent once already, on a number that had moved.
    /// `automatic`: nobody asked for it now (`sendWaiting`).
    private func write(_ json: String, layer: String, using indigo: IndigoStore, again: Bool = false,
                       automatic: Bool = false) {
        // The demo house's plan stays in its own file on this device: never the plugin, never a variable.
        guard !isDemo, !indigo.isDemo else { setStored(layer, json); return }
        // A question about this layer is waiting: the answer is about the change as it is now.
        if let asked = conflict, asked.layer == layer {
            conflict = SaveConflict(layer: layer, mine: json, theirs: asked.theirs, theirVersion: asked.theirVersion,
                                    refused: asked.refused)
            return
        }
        if let round = indigo.freshRound { triedLayers[layer] = round }
        guard let plugin, plugin.isAvailable else {
            writeVariable(json, layer: layer, using: indigo)
            return
        }
        // Made on a copy of unknown age, and Indigo holds another one.
        if baseVersions[layer] == nil, askAboutNewerCopy(layer, json, indigo) { return }
        turns += 1
        let turn = turns
        inFlight[layer] = SentCopy(json: json, turn: turn)
        lastSent[layer] = json
        awaiting[layer, default: []].append(SentCopy(json: json, turn: turn))
        let previous = saveChain
        let round = generation, kept = keptCount[layer]
        saveChain = Task { [weak self] in
            await previous?.value
            guard let self, round == self.generation, kept == self.keptCount[layer] else { return }
            let base = self.base(for: layer, plugin, indigo)
            do {
                let result = try await self.pluginSave(plugin, layer, json, base)
                guard round == self.generation else { return }
                guard kept == self.keptCount[layer] else {
                    self.droppedSaveAnswered(result, json, layer, indigo)
                    return
                }
                self.landed(layer, turn)
                switch result {
                case .saved(let version):
                    self.baseVersions[layer] = version
                    self.setStored(layer, json)
                    if let index = self.awaiting[layer]?.firstIndex(where: { $0.turn == turn }) {
                        self.awaiting[layer]?[index].saved = true
                    }
                    if self.conflict?.layer != layer { self.unsentLayers.remove(layer) }
                case .conflict(let version, let theirs):
                    self.forgetSent(layer, turn)
                    if Self.isBlank(theirs) || self.same(layer, theirs, self.baseJSON[layer]) {
                        // Nobody else changed anything since this copy: saved on that number without asking.
                        // Not forced, so someone else's save in between still counts. A later change already
                        // queued goes on it instead (this one after it would undo it). Once, not for ever.
                        self.baseVersions[layer] = version
                        if self.inFlight[layer] == nil {
                            if again {
                                self.wait(layer, nil)
                            } else {
                                self.write(json, layer: layer, using: indigo, again: true, automatic: automatic)
                            }
                        }
                    } else if self.inFlight[layer] == nil, self.same(layer, json, self.baseJSON[layer]) {
                        // Undone while the change itself was on its way: nothing of this device's to keep.
                        self.conflict = self.conflict.flatMap { $0.layer == layer ? nil : $0 }
                        self.unsentLayers.remove(layer)
                        self.baseVersions[layer] = version
                        self.take(theirs, layer: layer)
                    } else {
                        self.endHistory(layer)
                        self.wait(layer, nil)       // until it is answered
                        self.conflict = SaveConflict(layer: layer, mine: json, theirs: theirs, theirVersion: version,
                                                     refused: true)
                    }
                case .kept(let version, let theirs, let reason):
                    // Decided by the plugin (the Owner and admins first, between equals the first to answer):
                    // Keep Mine would be refused too, so theirs comes in and the reason is shown. A save queued
                    // behind this one was made on the same refused copy: it goes too.
                    self.dropSaves(layer)
                    self.unsentLayers.remove(layer)
                    self.baseVersions[layer] = version
                    self.take(theirs, layer: layer)
                    self.keptNotice = reason
                }
            } catch where round != self.generation {
                // The house was forgotten while this save was away: its answer belongs to no plan now.
                return
            } catch where kept != self.keptCount[layer] {
                return          // dropped since (Use Theirs): it isn't sent another way, and isn't waiting
            } catch where automatic && CompanionPlugin.neverReached(error) {
                // Indigo has just come back and its plugin may still be starting: nothing is written round it.
                self.landed(layer, turn)
                self.forgetSent(layer, turn)
                self.wait(layer, error.localizedDescription)
            } catch where CompanionPlugin.neverReached(error) {
                // The plugin isn't there (not connected, not installed, turned off): write the variable
                // directly so nothing is lost. The plugin takes it in as a new version when it sees the
                // variable change.
                self.landed(layer, turn)
                self.forgetSent(layer, turn)
                self.baseVersions[layer] = nil
                self.writeVariable(json, layer: layer, using: indigo)
            } catch {
                // A timeout or an error the plugin answered: it may have saved, or refused for a reason.
                // Writing the variable would skip the version check and overwrite everyone, so the edit
                // stays on this device, marked unsent: a copy arriving from Indigo is offered as a clash
                // instead of replacing it, and it goes out with the next save or "Send Again".
                self.landed(layer, turn)
                self.wait(layer, error.localizedDescription)
                self.unsentNeedsAdmin = Self.needsAdmin(error)
                // Turned down by the plugin itself: that copy isn't in Indigo and never will be.
                if CompanionPlugin.finalRefusal(error) != nil { self.forgetSent(layer, turn) }
                if indigo.variable(named: layer)?.value == json {
                    // The plugin took it before the answer was lost: Indigo already holds this copy.
                    _ = self.ownCopyArrived(layer, json)
                    self.markArrived(layer, json: json)
                }
                if self.unsentLayers.contains(layer), !automatic {
                    indigo.reportCommandProblem("The plan wasn\u{2019}t shared: \(error.localizedDescription) Your changes are kept on this device until they can be sent.")
                }
            }
            self.takePending(layer, indigo)
        }
    }

    /// A save's answer came: the layer isn't on its way any more, unless a later save of it is queued.
    private func landed(_ layer: String, _ turn: Int) {
        if inFlight[layer]?.turn == turn { inFlight[layer] = nil }
    }

    private func forgetSent(_ layer: String, _ turn: Int) {
        awaiting[layer]?.removeAll { $0.turn == turn && !$0.saved }
    }

    /// The version a save says it is based on. Unknown (the edit began before Indigo's data had arrived, or
    /// the last change went through the variable): the stored one only where the variable still holds the copy
    /// this change is based on, else 0, which the plugin takes only where nothing was ever stored. Never the
    /// published version for a copy that may be older: that replaced everyone's newer plan without a word.
    private func base(for layer: String, _ plugin: CompanionPlugin, _ indigo: IndigoStore) -> Int {
        if let known = baseVersions[layer] { return known }
        // Keep Mine over a copy the app asked about by itself: the plugin's rule is still to judge it.
        if keptMine[layer] == false { return 0 }
        guard let held = indigo.variable(named: layer)?.value, !Self.isBlank(held) else { return 0 }
        let mine = same(layer, held, baseJSON[layer]) || awaiting[layer]?.contains { $0.json == held } == true
        return mine ? plugin.version(of: layer) : 0
    }

    /// Asks instead of sending when Indigo holds a newer copy than the one this change was made on. Sent, the
    /// plugin would let an admin's replace it without a question, and a variable takes anything.
    private func askAboutNewerCopy(_ layer: String, _ json: String, _ indigo: IndigoStore) -> Bool {
        guard let theirs = newerCopy(layer, than: json, indigo) else { return false }
        wait(layer, nil)
        lastSent[layer] = nil           // this change hasn't gone anywhere, so it can't be what arrives
        offerClash(layer, mine: json, theirs: theirs)
        return true
    }

    /// Writes a layer straight into its variable. Handing it to the connection isn't proof that it arrived:
    /// it counts as stored when it comes back from Indigo, and as waiting when it couldn't be sent.
    private func writeVariable(_ json: String, layer: String, using indigo: IndigoStore) {
        guard let variable = indigo.variable(named: layer) else {
            // Indigo answering without such a variable (and no plugin to make it): there is nowhere to send
            // it, and nothing to wait for. Not connected yet: it isn't known, so the change waits.
            if Self.hasAnswered(indigo) { unsentLayers.remove(layer) } else { wait(layer, "Not connected to Indigo.") }
            return
        }
        if askAboutNewerCopy(layer, json, indigo) { return }
        let round = generation
        turns += 1
        let turn = turns
        let sent = sendVariable(variable.id, layer, json, indigo) { [weak self] reason in
            guard let self, round == self.generation, self.awaiting[layer]?.contains(where: { $0.turn == turn }) == true
            else { return }             // it came back after all, or was replaced
            self.forgetSent(layer, turn)
            self.wait(layer, reason)
            self.takePending(layer, indigo)
        }
        guard sent else {
            lastSent[layer] = nil
            wait(layer, "Not connected to Indigo.")
            return
        }
        lastSent[layer] = json
        // Already what the variable holds, with nothing of this device's before it on the way: no copy of it
        // will come back.
        if variable.value == json, awaiting[layer]?.isEmpty != false {
            setStored(layer, json)
            markArrived(layer, json: json)
        } else {
            awaiting[layer, default: []].append(SentCopy(json: json, turn: turn))
        }
    }

    private func pluginSave(_ plugin: CompanionPlugin, _ layer: String, _ json: String,
                            _ base: Int) async throws -> CompanionPlugin.SaveResult {
        if let pluginSaveForTests { return try await pluginSaveForTests(layer, json, base, false) }
        return try await plugin.saveLayout(name: layer, json: json, baseVersion: base)
    }

    /// The saves of a layer queued or on their way count no more: someone else's copy takes this device's place.
    private func dropSaves(_ layer: String) {
        keptCount[layer, default: 0] += 1
        inFlight[layer] = nil
    }

    /// The answer to a save dropped while it was away.
    private func droppedSaveAnswered(_ result: CompanionPlugin.SaveResult, _ json: String, _ layer: String,
                                     _ indigo: IndigoStore) {
        switch result {
        case .saved(let version):
            // Taken after all, over the copy the person chose: what this device has now goes on top of it.
            baseVersions[layer] = version
            setStored(layer, json)
            awaiting[layer, default: []].insert(SentCopy(json: json, turn: 0, saved: true), at: 0)
            if inFlight[layer] == nil, let now = self.json(of: layer), !same(layer, now, json) {
                write(now, layer: layer, using: indigo)
            }
        case .conflict(let version, let theirs), .kept(let version, let theirs, _):
            // Only for the copy this device has. A still newer one's number would let the next change replace
            // it without a question.
            if same(layer, theirs, baseJSON[layer]) { baseVersions[layer] = version }
        }
    }

    private func sendVariable(_ id: Int, _ layer: String, _ json: String, _ indigo: IndigoStore,
                              failed: @escaping @MainActor (String) -> Void) -> Bool {
        if let variableSendForTests { return variableSendForTests(layer, json, failed) }
        return indigo.updateVariable(id, value: json, failed: failed)
    }

    /// Settles a refused save: keep this device's version (in place of the copy the question showed), or take
    /// theirs. Neither is forced: a save made while the question was open hasn't been seen, so it leads to
    /// another question.
    public func resolveConflict(keepMine: Bool, using indigo: IndigoStore) {
        guard let conflict else { return }
        let layer = conflict.layer
        self.conflict = nil
        baseJSON[layer] = conflict.theirs           // seen now, whichever is kept
        if keepMine {
            // Stays unsent until it gets through.
            if same(layer, pending[layer], conflict.theirs) { pending[layer] = nil }
            // The latest change, which may be newer than the one the question was about. One already on its way
            // isn't sent twice: refused, it goes again on the version just seen.
            let mine = json(of: layer) ?? conflict.mine
            keptMine[layer] = conflict.refused
            if conflict.refused {
                baseVersions[layer] = conflict.theirVersion
            } else {
                if askAboutNewerCopy(layer, mine, indigo) { return }
                // Asked by the app alone: it goes out as what it is, a change made on an older copy, so the
                // plugin's rule decides (between equals the first to answer, and never over someone of higher
                // rank). On the version just seen it would look like an ordinary change and get round that.
                // Where the plugin leaves it to the person, it refuses, and it goes again on that version.
                baseVersions[layer] = plugin?.isAvailable == true ? baseVersions[layer] ?? 0 : nil
            }
            if inFlight[layer]?.json != mine { write(mine, layer: layer, using: indigo) }
        } else {
            unsentLayers.remove(layer)
            baseVersions[layer] = conflict.theirVersion
            dropSaves(layer)                        // a later change still on its way would undo the choice
            take(conflict.theirs, layer: layer)
        }
        takePending(layer, indigo)
    }

    /// Takes in a shared copy of a layer in place of this device's.
    private func take(_ json: String, layer: String) {
        endHistory(layer)
        awaiting[layer] = nil
        baseJSON[layer] = json
        if layer == Self.variableName {
            lastRemoteJSON = json
            if let theirs = Self.decoded(FloorplanLayout.self, json) {
                unreadableLayers.remove(layer)
                storedShared = theirs
                settledShared = theirs
                layout = theirs
                Self.store(layout, file: layoutFile)
            } else {
                unreadableLayers.insert(layer)
            }
        } else {
            lastRemotePeople[layer] = json
            if let theirs = Self.isBlank(json) ? PersonalLayout() : Self.decoded(PersonalLayout.self, json) {
                unreadableLayers.remove(layer)
                storedPeople[layer] = theirs
                settledPeople[layer] = theirs
                people[layer] = theirs
                Self.store(people, file: peopleFile)
            } else {
                unreadableLayers.insert(layer)
            }
        }
    }

    /// "Discard My Change" in the status band's sheet (round-3 review, discoverability M2): drops the plan
    /// changes waiting here and takes the copy stored in Indigo's variable instead. A layer with no shared
    /// copy at all can't go back to one: it stays as it is on this device, no longer marked as waiting, and
    /// the words returned say so (nil when every layer was replaced).
    @discardableResult
    public func discardUnsent(using indigo: IndigoStore) -> String? {
        var kept: [String] = []
        for layer in unsentLayers {
            let stored = indigo.variable(named: layer)?.value
            guard let stored, !Self.isBlank(stored) else { kept.append(layer); continue }
            pending[layer] = nil
            dropSaves(layer)                    // one sent again and not answered yet
            take(stored, layer: layer)
            baseVersions[layer] = nil           // worked out at the next save
        }
        unsentLayers = []
        guard !kept.isEmpty else { return nil }
        let what = kept.contains(Self.variableName) ? "the shared plan" : "these plan items"
        return "Nothing has been shared on the Indigo Mac yet, so there is no shared copy of \(what) to go back to. The change stays on this device only and is sent with the next change made here."
    }

    /// A refusal an admin can help with: not allowed (401, 403), or words about a PIN or permission.
    static func needsAdmin(_ error: Error) -> Bool {
        if case .refused(let status, let message)? = error as? CompanionPlugin.PluginError {
            if status == 401 || status == 403 { return true }
            let words = message.lowercased()
            return words.contains("pin") || words.contains("permission") || words.contains("admin") || words.contains("not allowed")
        }
        return false
    }

    // MARK: - Sync with Indigo: personal layers

    /// Call when this device's person changes (nil when not set).
    public func setOwner(_ variable: String?) {
        owner = variable
    }

    /// Call whenever any `floorplan_user_…` variable changes, appears or disappears.
    /// `values` maps each such variable's name to its value.
    public func applyRemotePeople(_ values: [String: String]) {
        guard !isDemo else { return }
        let previous = lastRemotePeople
        lastRemotePeople = values
        for (name, json) in values {
            if previous[name] == json {
                // Every person's copy comes each time. One held back that isn't this one is out of date.
                if pending[name] != json { dropPending(name) }
                _ = ownCopyArrived(name, json)
                markArrived(name, json: json)
            } else {
                applyPerson(name, json)
            }
        }
        pruneUnsent()
    }

    /// Takes in one person's items as they arrived from Indigo, as `applyRemote` does the shared plan.
    private func applyPerson(_ name: String, _ json: String) {
        switch ownCopyArrived(name, json) {
        case .earlier: return
        case .latest: if staysAsItIs(name) || storedPeople[name] == people[name] ?? PersonalLayout() { return }
        case .no: break
        }
        if editing == .person(name) || inFlight[name] != nil {
            holdBack(name, json)
            return
        }
        pending[name] = nil
        lastRemotePeople[name] = json       // also for one held back, so the copy after it counts as a change
        noticeLostSend(name, json)
        if offerClashIfUnsent(name, theirs: json, mine: people[name].flatMap(Self.encodedJSON)) { return }
        guard let decoded = Self.isBlank(json) ? PersonalLayout() : Self.decoded(PersonalLayout.self, json) else {
            // As for the shared plan: keep this copy, but don't edit it over the unreadable one.
            unreadableLayers.insert(name)
            return
        }
        unreadableLayers.remove(name)
        awaiting[name] = nil
        baseVersions[name] = nil            // as in `applyRemote`
        baseJSON[name] = json
        storedPeople[name] = decoded
        settledPeople[name] = decoded
        if people[name] != decoded {
            people[name] = decoded
            Self.store(people, file: peopleFile)
        }
    }

    private func savePerson(_ name: String, using indigo: IndigoStore) {
        var layer = people[name] ?? PersonalLayout()
        // Drop items for areas that no longer exist (an area this build couldn't read still exists).
        let areaIDs = layout.allAreaIDs
        layer.placements = layer.placements.filter { areaIDs.contains($0.key) && !$0.value.isEmpty }
        layer.keptPlacements = layer.keptPlacements.filter { areaIDs.contains($0.key) && !$0.value.isEmpty }
        people[name] = layer
        Self.store(people, file: peopleFile)
        guard let json = Self.encodedJSON(layer) else { return }
        settledPeople[name] = layer
        lastRemotePeople[name] = json
        write(json, layer: name, using: indigo)
    }

    // MARK: - Areas (shared plan)

    public func area(_ id: UUID) -> Area? {
        layout.areas.first { $0.id == id }
    }

    @discardableResult
    public func addArea(name: String, imageName: String?, imageURL: String?, serverImage: String? = nil,
                 darkMode: DarkModeStyle = .dim) -> UUID {
        let area = Area(name: name, imageName: imageName, imageURL: imageURL, serverImage: serverImage, darkMode: darkMode)
        layout.areas.append(area)
        return area.id
    }

    public func updateArea(_ updated: Area) {
        mutateArea(updated.id) { area in
            area.name = updated.name
            area.imageName = updated.imageName
            area.imageURL = updated.imageURL
            area.serverImage = updated.serverImage
            area.darkMode = updated.darkMode
            area.stylized = updated.stylized
            area.showInfo = updated.showInfo
        }
    }

    public func deleteArea(_ id: UUID) {
        layout.areas.removeAll { $0.id == id }
    }

    public func moveAreas(from source: IndexSet, to destination: Int) {
        layout.areas.move(fromOffsets: source, toOffset: destination)
    }

    // MARK: - What's on the plan

    public func shownPlacements(in areaID: UUID) -> [ShownPlacement] {
        let shared = area(areaID)?.placements ?? []
        let layer = viewerLayer
        let mine = layer.placements[areaID.uuidString] ?? []
        switch editing {
        case .shared:
            return shared.map { ShownPlacement(placement: $0, isPersonal: false, isHidden: false) }
        case .person:
            return shared.map { ShownPlacement(placement: $0, isPersonal: false, isHidden: layer.hidden.contains($0.id)) }
                + mine.map { ShownPlacement(placement: $0, isPersonal: true, isHidden: false) }
        case nil:
            return shared.filter { !layer.hidden.contains($0.id) }
                .map { ShownPlacement(placement: $0, isPersonal: false, isHidden: false) }
                + mine.map { ShownPlacement(placement: $0, isPersonal: true, isHidden: false) }
        }
    }

    public func placement(_ id: UUID, in areaID: UUID) -> Placement? {
        area(areaID)?.placements.first { $0.id == id }
            ?? viewerLayer.placements[areaID.uuidString]?.first { $0.id == id }
    }

    public func isPersonal(_ id: UUID, in areaID: UUID) -> Bool {
        viewerLayer.placements[areaID.uuidString]?.contains { $0.id == id } ?? false
    }

    /// Whether this item can be moved, relabelled or removed in the current edit mode.
    public func canEdit(_ id: UUID, in areaID: UUID) -> Bool {
        switch editing {
        case .shared: return area(areaID)?.placements.contains { $0.id == id } ?? false
        case .person: return isPersonal(id, in: areaID)
        case nil: return false
        }
    }

    /// Whether this object is already on the plan, as seen from the current edit mode.
    public func isPlaced(_ kind: Placement.Kind, _ objectId: Int, in areaID: UUID) -> Bool {
        let matches: (Placement) -> Bool = { $0.kind == kind && $0.objectId == objectId }
        let shared = area(areaID)?.placements ?? []
        if editing == .shared { return shared.contains(where: matches) }
        let layer = viewerLayer
        return shared.filter { !layer.hidden.contains($0.id) }.contains(where: matches)
            || (layer.placements[areaID.uuidString] ?? []).contains(where: matches)
    }

    /// Adds a device, scene or variable where `landing` says. `string`: it is drawn as string lights, whose two
    /// ends are stored.
    public func addPlacement(kind: Placement.Kind, objectId: Int, to areaID: UUID, landing: PlanLanding = PlanLanding(),
                             string: Bool = false) {
        let taken = landingSpots(in: areaID)
        mutatePlacements(in: areaID, personal: editing != .shared) { placements in
            if string {
                let ends = landing.line(length: 0.15, avoiding: taken)
                placements.append(Placement(kind: kind, objectId: objectId, x: ends.a.x, y: ends.a.y,
                                            endX: ends.b.x, endY: ends.b.y))
            } else {
                let spot = landing.spot(avoiding: taken)
                placements.append(Placement(kind: kind, objectId: objectId, x: spot.x, y: spot.y))
            }
        }
    }

    /// Where the items on a plan are, for a new one to keep clear of: a line counts at its middle.
    private func landingSpots(in areaID: UUID) -> [CGPoint] {
        shownPlacements(in: areaID).map(\.placement).map { item in
            if item.kind == .shadeGroup, let first = item.runPoints.first, let last = item.runPoints.last {
                return CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
            }
            guard let endX = item.endX, let endY = item.endY else { return CGPoint(x: item.x, y: item.y) }
            return CGPoint(x: (item.x + endX) / 2, y: (item.y + endY) / 2)
        }
    }

    public func updatePlacement(_ placement: Placement, in areaID: UUID) {
        mutatePlacements(in: areaID, personal: isPersonal(placement.id, in: areaID)) { placements in
            if let i = placements.firstIndex(where: { $0.id == placement.id }) {
                placements[i] = placement.sanitized
            }
        }
    }

    public func movePlacement(_ id: UUID, in areaID: UUID, to point: CGPoint) {
        mutatePlacements(in: areaID, personal: isPersonal(id, in: areaID)) { placements in
            if let i = placements.firstIndex(where: { $0.id == id }) {
                placements[i].x = Double(point.x).unitClamped(fallback: placements[i].x)
                placements[i].y = Double(point.y).unitClamped(fallback: placements[i].y)
            }
        }
    }

    /// Makes one ceiling fan with light out of two items (two wall switches): the fan keeps its place,
    /// and the light becomes the ring around it.
    public func combineFanAndLight(fan fanID: UUID, light lightID: UUID, in areaID: UUID) {
        let personal = isPersonal(fanID, in: areaID)
        guard canEdit(fanID, in: areaID), canEdit(lightID, in: areaID), fanID != lightID,
              personal == isPersonal(lightID, in: areaID),
              let light = placement(lightID, in: areaID) else { return }
        mutatePlacements(in: areaID, personal: personal) { placements in
            guard let i = placements.firstIndex(where: { $0.id == fanID }) else { return }
            placements[i].lightDevice = light.actingDeviceID
            placements[i].style = .fan
            placements.removeAll { $0.id == lightID }
        }
    }

    /// Splits a ceiling fan with light back into two items; the light goes just beside the fan.
    public func separateLight(_ fanID: UUID, in areaID: UUID) {
        guard let fan = placement(fanID, in: areaID), let lightDevice = fan.lightDevice else { return }
        mutatePlacements(in: areaID, personal: isPersonal(fanID, in: areaID)) { placements in
            guard let i = placements.firstIndex(where: { $0.id == fanID }) else { return }
            placements[i].lightDevice = nil
            placements.append(Placement(kind: .device, objectId: lightDevice,
                                        x: min(fan.x + 0.03, 1), y: fan.y, style: .light))
        }
    }

    /// Adds words to the plan (a room name or a note), ready to be dragged into place.
    public func addText(_ text: String, to areaID: UUID, landing: PlanLanding = PlanLanding()) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let spot = landing.spot(avoiding: landingSpots(in: areaID))
        mutatePlacements(in: areaID, personal: editing != .shared) { placements in
            placements.append(Placement(kind: .text, objectId: 0, x: spot.x, y: spot.y, label: words))
        }
    }

    /// Adds a group of shades as a short line; its shades are chosen, and its ends dragged to the windows,
    /// while editing.
    public func addShadeGroup(_ name: String, to areaID: UUID, landing: PlanLanding = PlanLanding()) {
        let words = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let ends = landing.line(length: 0.2, avoiding: landingSpots(in: areaID))
        mutatePlacements(in: areaID, personal: editing != .shared) { placements in
            placements.append(Placement(kind: .shadeGroup, objectId: 0, x: ends.a.x, y: ends.a.y, label: words,
                                        shades: [], path: [[ends.a.x, ends.a.y], [ends.b.x, ends.b.y]]))
        }
    }

    /// Copies an item (same device and settings) just beside the original, for one device shown in several
    /// places, such as four can lights on one switch. Returns the copy's ID.
    @discardableResult
    public func duplicatePlacement(_ id: UUID, in areaID: UUID) -> UUID? {
        guard canEdit(id, in: areaID), var copy = placement(id, in: areaID) else { return nil }
        copy.id = UUID()
        copy.x = min(copy.x + 0.04, 1)
        copy.y = min(copy.y + 0.02, 1)
        if let path = copy.path {
            copy.path = path.map { $0.count == 2 ? [min($0[0] + 0.04, 1), min($0[1] + 0.02, 1)] : $0 }
        }
        if let endX = copy.endX, let endY = copy.endY {
            copy.endX = min(endX + 0.04, 1)
            copy.endY = min(endY + 0.02, 1)
        }
        mutatePlacements(in: areaID, personal: isPersonal(id, in: areaID)) { $0.append(copy) }
        return copy.id
    }

    public func removePlacement(_ id: UUID, from areaID: UUID) {
        mutatePlacements(in: areaID, personal: isPersonal(id, in: areaID)) { placements in
            placements.removeAll { $0.id == id }
        }
    }

    /// While editing a person's layer: hides a shared item for them, or shows it again.
    public func toggleHidden(_ id: UUID) {
        guard case .person(let name) = editing else { return }
        let was = people[name]?.hidden.contains(id) ?? false
        setHidden(id, !was)
        if let area = layout.areas.first(where: { $0.placements.contains { $0.id == id } }) {
            history.record(.hidden(id, was: was), in: area.id)
        }
    }

    /// Every change to a plan's items goes through here, so it can be undone: one call is one step (typing in one
    /// field, a step for the lot).
    private func mutatePlacements(in areaID: UUID, personal: Bool, _ body: (inout [Placement]) -> Void) {
        let before = items(in: areaID)
        defer {
            if personal == (editing != .shared) { history.record(.items(before: before, after: items(in: areaID)), in: areaID) }
        }
        if personal {
            guard case .person(let name) = editing else { return }
            var layer = people[name] ?? PersonalLayout()
            var placements = layer.placements[areaID.uuidString] ?? []
            body(&placements)
            layer.placements[areaID.uuidString] = placements
            people[name] = layer
        } else {
            mutateArea(areaID) { body(&$0.placements) }
        }
    }

    private func mutateArea(_ id: UUID, _ body: (inout Area) -> Void) {
        guard let i = layout.areas.firstIndex(where: { $0.id == id }) else { return }
        body(&layout.areas[i])
    }

    // MARK: - Local cache

    private static func isBlank(_ json: String) -> Bool {
        json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True when two JSON texts hold the same data, whatever their key order or spacing.
    private static func sameContent(_ a: String, _ b: String?) -> Bool {
        guard let b else { return false }
        if a == b { return true }
        guard let x = try? JSONSerialization.jsonObject(with: Data(a.utf8)) as? NSObject,
              let y = try? JSONSerialization.jsonObject(with: Data(b.utf8)) as? NSObject else { return false }
        return x.isEqual(y)
    }

    private static func decoded<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static func encodedJSON<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// For tests: a folder of their own, so they never touch a real plan's cache.
    static var cacheFolderForTests: URL?

    static func cacheURL(_ file: String) -> URL? {
        guard let dir = cacheFolderForTests ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let url = dir.appending(path: file)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    private static func load<T: Decodable>(_ type: T.Type, file: String) -> T? {
        guard let url = cacheURL(file), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func store<T: Encodable>(_ value: T, file: String) {
        guard let url = cacheURL(file), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
