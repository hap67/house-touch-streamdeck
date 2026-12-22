import SwiftUI
import Observation

/// Shares the screens kept on this device with the Indigo Mac, when the House Touch plugin is there.
///
/// Screens always live on the device first: they are read from local files, so opening one costs no
/// network traffic. This only runs when something changed: the plugin's version numbers arrive on
/// Indigo's variable feed, and a screen is fetched only when its number moved on. Without the plugin
/// nothing here does anything, and screens simply stay on the device.
@MainActor
@Observable
public final class ScreenSync {
    public struct Conflict: Identifiable, Equatable {
        public let id: UUID
        public let name: String
        /// False for a dashboard in a newer format than this build knows: only Use Theirs is offered.
        public let mayKeepMine: Bool

        public init(id: UUID, name: String, mayKeepMine: Bool = true) {
            self.id = id
            self.name = name
            self.mayKeepMine = mayKeepMine
        }
    }

    /// A screen changed both here and on another device: the owner chooses which to keep.
    public private(set) var conflict: Conflict?
    public private(set) var problem: String?
    /// Dashboards changed here that the Indigo Mac doesn't have yet.
    public private(set) var unsent: Set<UUID> = []

    @ObservationIgnored private let store: ScreenStore
    @ObservationIgnored private let plugin: CompanionPlugin
    @ObservationIgnored private var record: Record
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var again = false
    /// Counts changes made here to each dashboard, so a send knows whether more arrived while it was away.
    @ObservationIgnored private var edits: [String: Int] = [:]
    /// The dashboard being sent right now, if any.
    @ObservationIgnored private var sending: String?
    /// Moves on every `forgetHouseCopies`: a pass, fetch or Keep Mine / Use Theirs that was waiting on the
    /// plugin when the house was forgotten drops its answer, so it can't adopt a removed dashboard again
    /// or mark one as shared (round 6, correctness L3).
    @ObservationIgnored private var generation = 0
    /// Dashboards whose send or delete the plugin refused for good (`CompanionPlugin.finalRefusal`), one
    /// `ShareGate` each, as the other shared files do: a refused dashboard is not tried again by itself, only
    /// after the next change made to it here or when the plugin's version of it moves, and the rest of the
    /// pass carries on, so one refused dashboard no longer stops every other one being shared (scrub D1).
    @ObservationIgnored private var gates: [String: ShareGate] = [:]
    /// Set when a refusal was reported during the current pass, so the pass doesn't clear what it said.
    @ObservationIgnored private var refusalSaid = false
    /// Each refused dashboard's explanation, by key; one whose gate is still closed is shown again after a
    /// passing error (R4 re-scrub: the last refusal said may belong to a dashboard shared since).
    @ObservationIgnored private var refusalTexts: [String: String] = [:]
    private struct Superseded: Error {}
    private func check(_ round: Int) throws { if round != generation { throw Superseded() } }

    /// What this device knows about each screen's copy on the Indigo Mac.
    private struct Record: Codable {
        /// The Indigo Mac's version this device last matched, by screen ID.
        var synced: [String: Int] = [:]
        /// Screens changed here since then.
        var dirty: Set<String> = []
        /// Screens deleted here that the Indigo Mac hasn't been told about yet.
        var deleted: Set<String> = []
    }

    public init(store: ScreenStore, plugin: CompanionPlugin) {
        self.store = store
        self.plugin = plugin
        record = Self.load(folder: store.folderName)
        guard !store.isDemo else { return }
        // A damaged file was skipped when the dashboards were read; matched to the Indigo Mac's version,
        // it would never be fetched again. Forgetting the match makes the next pass fetch it.
        for id in store.damaged where store.screen(id) == nil {
            record.synced[id.uuidString] = nil
            record.dirty.remove(id.uuidString)
        }
        unsent = Set(record.dirty.compactMap(UUID.init(uuidString:)))
        store.onLocalChange = { [weak self] id, deleted in
            guard let self else { return }
            let key = id.uuidString
            self.gates[key] = nil
            if deleted {
                self.record.dirty.remove(key)
                // A dashboard deleted while its first send is away will be on the Indigo Mac when the
                // send comes back, so it is deleted there too (stability review, 16 November 2026).
                if self.record.synced[key] != nil || self.sending == key { self.record.deleted.insert(key) }
            } else {
                self.edits[key, default: 0] += 1
                self.record.dirty.insert(key)
            }
            self.persist()
            self.reconcile()
        }
        // A newer copy held back while a dashboard was being edited is fetched once the edit ends.
        store.onEditingEnded = { [weak self] in self?.reconcile() }
    }

    /// Brings this device and the Indigo Mac into step. Safe to call often: it does nothing unless a
    /// version number or a local change says there is work.
    public func reconcile() {
        guard !store.isDemo, plugin.isAvailable else { return }
        if busy { again = true; return }
        busy = true
        Task {
            repeat {
                again = false
                await pass()
            } while again
            busy = false
        }
    }

    public func resolve(keepMine: Bool) {
        guard let conflict else { return }
        self.conflict = nil
        let key = conflict.id.uuidString
        let round = generation
        Task {
            do {
                if keepMine, conflict.mayKeepMine, let screen = store.screen(conflict.id), !screen.isNewer {
                    let before = edits[key, default: 0]
                    let json = String(decoding: try screen.encoded(), as: UTF8.self)
                    let result = try await plugin.saveDoc(kind: "screens", id: key, json: json, baseVersion: 0, force: true)
                    try check(round)
                    if case .saved(let version) = result {
                        record.synced[key] = version
                        // Changed again while that was away: the next pass sends the newer copy.
                        if edits[key, default: 0] == before { record.dirty.remove(key) }
                    } else if case .kept(_, _, let reason) = result {
                        // Keep Mine refused by the plugin's clash rule: theirs comes in.
                        record.dirty.remove(key)
                        try await fetch(key, theirs: true, round: round)
                        problem = reason
                    }
                } else {
                    record.dirty.remove(key)
                    try await fetch(key, theirs: true, round: round)
                }
                persist()
            } catch is Superseded {
                return
            } catch {
                problem = error.localizedDescription
            }
            reconcile()
        }
    }

    // MARK: - One pass

    private func remoteVersions() -> [String: Int] {
        var found: [String: Int] = [:]
        for (key, version) in plugin.status?.versions ?? [:] where key.hasPrefix("doc.screens.") {
            found[String(key.dropFirst("doc.screens.".count))] = version
        }
        return found
    }

    private func pass() async {
        let remote = remoteVersions()
        let round = generation
        refusalSaid = false
        do {
            for key in record.deleted {
                guard Self.mayTry(gates[key], theirs: remote[key] ?? 0) else { continue }
                do {
                    try await plugin.deleteDoc(kind: "screens", id: key)
                } catch let error where Self.refusalStep(error) != .endPass {
                    try check(round)
                    if Self.refusalStep(error) == .skip { waiting(error); continue }
                    // Stays deleted here, and waiting, however often it is refused.
                    refused(key, error, theirs: remote[key] ?? 0, what: "a dashboard", deleting: true)
                    continue
                }
                try check(round)
                gates[key] = nil
                record.deleted.remove(key)
                record.synced[key] = nil
            }
            for id in store.screens.map(\.id) {
                // Read afresh each time round: an earlier send or fetch may have taken a while, and
                // the dashboard may have changed or gone meanwhile.
                guard let screen = store.screen(id) else { continue }
                let key = id.uuidString
                let synced = record.synced[key]
                if screen.isNewer, record.dirty.contains(key) || synced == nil {
                    // A newer format is never sent from here: whatever is marked is dropped, and theirs is taken.
                    record.dirty.remove(key)
                    if (remote[key] ?? 0) > (synced ?? 0) { try await fetch(key, round: round) }
                    continue
                }
                if record.dirty.contains(key) || synced == nil {
                    guard Self.mayTry(gates[key], theirs: remote[key] ?? 0) else { continue }
                    // Sent on top of the version this device last matched, and the plugin decides. The
                    // version numbers on Indigo's feed can lag behind a send this device just made, so
                    // comparing with them took its own earlier save for someone else's
                    // (stability review, 16 November 2026).
                    let before = edits[key, default: 0]
                    let json = String(decoding: try screen.encoded(), as: UTF8.self)
                    sending = key
                    defer { sending = nil }
                    let result: CompanionPlugin.SaveResult
                    do {
                        result = try await plugin.saveDoc(kind: "screens", id: key, json: json, baseVersion: synced ?? 0)
                    } catch let error where Self.refusalStep(error) != .endPass {
                        try check(round)
                        if Self.refusalStep(error) == .skip { waiting(error); continue }
                        // The change stays here, unsent ("Not yet shared"), however often it is refused.
                        refused(key, error, theirs: remote[key] ?? 0, what: "the dashboard \u{201C}\(screen.name)\u{201D}", deleting: false)
                        continue
                    }
                    try check(round)
                    gates[key] = nil
                    switch result {
                    case .saved(let version):
                        record.synced[key] = version
                        // A change made while the send was away is still to be sent: it stays marked,
                        // and the next pass sends it.
                        if edits[key, default: 0] == before { record.dirty.remove(key) } else { again = true }
                    case .conflict:
                        if conflict == nil { conflict = Conflict(id: screen.id, name: screen.name, mayKeepMine: !screen.isNewer) }
                    case .kept(_, _, let reason):
                        // The plugin's clash rule kept the shared copy: it replaces this one, and we say why.
                        record.dirty.remove(key)
                        try await fetch(key, theirs: true, round: round)
                        problem = reason
                        refusalSaid = true
                    }
                } else if (remote[key] ?? 0) > (synced ?? 0) {
                    try await fetch(key, round: round)
                }
            }
            // Screens made on another device.
            let mine = Set(store.screens.map { $0.id.uuidString })
            for (key, theirs) in remote where !mine.contains(key) && theirs > (record.synced[key] ?? 0)
                && !record.deleted.contains(key) {
                try await fetch(key, round: round)
            }
            // A pass that went through clears an earlier passing error (a timeout); while a dashboard stays
            // refused, its explanation is what shows.
            if !refusalSaid { problem = Self.stillRefusedText(gates: gates, texts: refusalTexts) }
        } catch is Superseded {
            // The house was forgotten while this pass waited: its record is already the new, empty one.
            again = false
            return
        } catch {
            problem = error.localizedDescription
        }
        persist()
    }

    /// What one dashboard's failed send or delete does to the pass (R4 re-scrub). No single dashboard's
    /// refusal ends the pass, so the other dashboards are still sent and other devices' are still fetched.
    enum RefusalStep: Equatable {
        /// A final refusal (403 not allowed, 413 too large or too many, any other final 4xx): the same
        /// thing sent again gets the same answer, so its gate closes until a change here or their version moves.
        case closeGate
        /// A 401 (a Profile PIN or admin session needed, a proof run out): clears up by itself once someone
        /// unlocks, so the dashboard stays ungated, still unsent, and is retried on the 30-second retry.
        case skip
        /// Not the plugin's answer (no connection, a timeout, a server error): the plugin can't be reached,
        /// so the pass ends and is tried again later.
        case endPass
    }

    nonisolated static func refusalStep(_ error: Error) -> RefusalStep {
        guard case .refused(let status, _)? = error as? CompanionPlugin.PluginError else { return .endPass }
        return status == 401 ? .skip : .closeGate
    }

    /// Says a 401 for one dashboard without gating it; the pass carries on.
    private func waiting(_ error: Error) {
        refusalSaid = true
        problem = error.localizedDescription
    }

    /// Whether a dashboard's send or delete may be tried now: always, unless the plugin refused it and its
    /// version there hasn't moved since (`ShareGate`).
    nonisolated static func mayTry(_ gate: ShareGate?, theirs: Int) -> Bool {
        guard let gate else { return true }
        return gate.step(dirty: true, theirs: theirs, synced: 0) == .send
    }

    /// Records a final refusal for one dashboard and says so. The change or deletion is kept here as it
    /// is, never replaced by the shared copy: a repeated refusal (after the plugin's version moved) only
    /// waits again, from that version (scrub D1, review: taking theirs in is the owner's decision).
    private func refused(_ key: String, _ error: Error, theirs: Int, what: String, deleting: Bool) {
        let message = CompanionPlugin.finalRefusal(error) ?? error.localizedDescription
        gates[key] = Self.gate(after: gates[key], message: message, theirs: theirs)
        refusalSaid = true
        problem = Self.refusedText(message, what: what, deleting: deleting)
        refusalTexts[key] = problem
    }

    /// The explanation of a dashboard that is still refused (the first by key, so it doesn't change from
    /// pass to pass), or nil when none is.
    nonisolated static func stillRefusedText(gates: [String: ShareGate], texts: [String: String]) -> String? {
        for key in gates.keys.sorted() where gates[key]?.isRefused == true {
            if let text = texts[key] { return text }
        }
        return nil
    }

    /// A dashboard's gate after a refusal at the plugin's version `theirs`: refused, waiting for the next
    /// change here or for that version to move, the first time and every time after.
    nonisolated static func gate(after gate: ShareGate?, message: String, theirs: Int) -> ShareGate {
        var gate = gate ?? ShareGate()
        _ = gate.refused(message, theirs: theirs)
        return gate
    }

    /// What to show while a dashboard's change or deletion waits refused (dashboards have no "discard").
    nonisolated static func refusedText(_ message: String, what: String, deleting: Bool) -> String {
        let sentence = message.hasSuffix(".") || message.hasSuffix("!") ? message : message + "."
        let kept = deleting ? "It is deleted on this device only." : "It is kept on this device only and is sent again with the next change made to it here."
        return "The Indigo Mac didn\u{2019}t accept \(deleting ? "deleting" : "this change to") \(what): \(sentence) \(kept)"
    }

    /// Takes the Indigo Mac's copy of one screen (or removes ours if it was deleted there). `theirs` is
    /// the owner's Use Theirs, which replaces even a dashboard open in an editor.
    private func fetch(_ key: String, theirs: Bool = false, round: Int) async throws {
        guard let id = UUID(uuidString: key) else { return }
        let doc = try await plugin.doc(kind: "screens", id: key)
        try check(round)
        // Changed or deleted here while the fetch was away, or open in an editor: ours is kept and the
        // version this device matched stays where it was, so the next save is checked against theirs and
        // asks Keep Mine or Use Theirs instead of quietly overwriting it (stability review, 16 November 2026).
        if record.dirty.contains(key) || record.deleted.contains(key) { return }
        if !theirs && store.editing.contains(id) { return }
        if doc.json.isEmpty {
            store.remove(id)
        } else if var screen = ScreenDocument(data: Data(doc.json.utf8)) {
            screen.id = id
            store.adopt(screen)
            store.replaceInEditors(screen)
        }
        record.synced[key] = doc.version
    }

    /// "Reset This Device's Connection" (round 5, security L4). Dashboards this device holds only as copies
    /// of the old house's shared ones (matched to the Indigo Mac, nothing changed here since) are removed:
    /// they are the house's, and come back from its plugin if the device connects to it again. Dashboards
    /// made here and never shared, or changed here and not yet sent, are the person's own work and stay;
    /// what this device remembered about sharing is forgotten, so they count as new for the next house
    /// with a plugin. Returns how many were removed.
    @discardableResult
    public func forgetHouseCopies() -> Int {
        guard !store.isDemo else { return 0 }
        generation += 1
        again = false
        var removed = 0
        for screen in store.screens {
            let key = screen.id.uuidString
            if record.synced[key] != nil, !record.dirty.contains(key) {
                store.remove(screen.id)
                removed += 1
            }
        }
        record = Record()
        gates = [:]
        conflict = nil
        problem = nil
        refusalTexts = [:]
        edits = [:]
        persist()
        return removed
    }

    // MARK: - The record file

    private static func url(folder: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("shared.plist")
    }

    private static func load(folder: String) -> Record {
        guard let data = try? Data(contentsOf: url(folder: folder)),
              let record = try? PropertyListDecoder().decode(Record.self, from: data) else { return Record() }
        return record
    }

    /// Whether anything here is still waiting to reach the Indigo Mac.
    /// A change the plugin refused for good isn't retried by itself (`ShareGate`).
    public var hasUnsent: Bool {
        record.dirty.union(record.deleted).contains { gates[$0]?.isRefused != true }
    }

    private func persist() {
        let waiting = Set(record.dirty.compactMap(UUID.init(uuidString:)))
        if waiting != unsent { unsent = waiting }
        let url = Self.url(folder: store.folderName)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListEncoder().encode(record).write(to: url, options: .atomic)
    }
}
