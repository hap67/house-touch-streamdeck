import SwiftUI
import Observation

/// One step of an activity. The plugin runs them; see `av/activities.py` for what each kind means.
public struct ActivityStep: Codable, Identifiable, Equatable {
    /// This app's own handle on the step, for lists. The plugin ignores it.
    public var uid = UUID()
    /// "command", "wait", "waitFor" or "actionGroup".
    public var kind: String
    public var device: Int?
    /// As a Remote Button stores it: "power:on", "input:HDMI_1", "send:HOME".
    public var command: String?
    /// Send even when the device is already there.
    public var always: Bool?
    public var ms: Int?
    /// "on" or "connected".
    public var what: String?
    public var timeoutMs: Int?
    /// An Indigo action group.
    public var group: Int?
    /// The dashboard or remote an "open" step shows, on the device that started the activity.
    public var screen: String?

    public var id: UUID { uid }

    public enum CodingKeys: String, CodingKey {
        case uid, kind, device, command, always, ms, what, timeoutMs, screen
        case group = "id"
    }

    public init(kind: String) { self.kind = kind }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        uid = (try? box.decode(UUID.self, forKey: .uid)) ?? UUID()
        kind = (try? box.decode(String.self, forKey: .kind)) ?? "wait"
        device = try? box.decode(Int.self, forKey: .device)
        command = try? box.decode(String.self, forKey: .command)
        always = try? box.decode(Bool.self, forKey: .always)
        ms = try? box.decode(Int.self, forKey: .ms)
        what = try? box.decode(String.self, forKey: .what)
        timeoutMs = try? box.decode(Int.self, forKey: .timeoutMs)
        group = try? box.decode(Int.self, forKey: .group)
        screen = try? box.decode(String.self, forKey: .screen)
    }
}

/// A named list of steps, such as "Watch Apple TV". It belongs to an A/V system (`AVSystem`), which
/// remembers which of its activities is current; activities made before systems belong to the system
/// made from their room.
public struct Activity: Codable, Identifiable, Equatable {
    public var id = UUID().uuidString
    public var name = "New Activity"
    public var room = ""
    /// The A/V system it belongs to (`AVSystem.id`); nil for activities made before systems.
    public var system: String? = nil
    /// The display it shows on: nil is the system's display, 0 is none (music only).
    public var video: Int? = nil
    /// The device the remote's volume and mute go to: nil is the system's receiver or speakers, else the
    /// display (as Roomie does it).
    public var volume: Int? = nil
    public var icon = ""
    /// The room's "off": running it leaves the room with no current activity.
    public var off = false
    /// The pause between steps, in milliseconds.
    public var gapMs = 200
    public var steps: [ActivityStep] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? box.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? box.decode(String.self, forKey: .name)) ?? "Activity"
        room = (try? box.decode(String.self, forKey: .room)) ?? ""
        icon = (try? box.decode(String.self, forKey: .icon)) ?? ""
        off = (try? box.decode(Bool.self, forKey: .off)) ?? false
        gapMs = (try? box.decode(Int.self, forKey: .gapMs)) ?? 200
        steps = (try? box.decode([ActivityStep].self, forKey: .steps)) ?? []
        system = try? box.decodeIfPresent(String.self, forKey: .system)
        video = try? box.decodeIfPresent(Int.self, forKey: .video)
        volume = try? box.decodeIfPresent(Int.self, forKey: .volume)
    }

    public var symbol: String { icon.isEmpty ? (off ? "power" : "play.circle") : icon }
}

/// The house's activities: one small file on the device, shared through the plugin (document kind
/// `activities`), like the names. What is running and current comes live from the plugin's variable.
@MainActor
@Observable
public final class ActivityStore {
    public static let shared = ActivityStore()
    public static let statusVariable = "indigo_home_activities"

    public private(set) var activities: [Activity] = []
    /// The last activity that couldn't be run, in words.
    public private(set) var problem: String?
    /// Sharing the activities through the plugin went wrong, or another device changed them at the same
    /// time. Kept apart from `problem` (as `SystemStore` does) and cleared by the next successful sync
    /// (round-2 review, startup L4: a sync problem stayed up for good).
    public private(set) var syncProblem: String?
    /// The demo house and practice have no plugin: the last one started stands in as current.
    private var pretend: [String: String] = [:]

    @ObservationIgnored private var plugin: CompanionPlugin?
    @ObservationIgnored private weak var indigo: IndigoStore?
    @ObservationIgnored private var demo = false
    @ObservationIgnored private var syncedVersion = 0
    @ObservationIgnored private var dirty = false

    private struct File: Codable { var activities: [Activity] = [] }

    public struct Status: Decodable {
        public struct Running: Decodable { public let id: String; public let step: Int; public let of: Int }
        public struct Last: Decodable { public let id: String; public let name: String; public let failed: [String] }
        public var current: [String: String] = [:]
        public var running: [String: Running] = [:]
        public var last: [String: Last] = [:]
        /// Which activity each A/V system is in, worked out by the plugin from the equipment.
        public var systems: [String: SystemState]? = nil

        public init(current: [String: String] = [:], running: [String: Running] = [:], last: [String: Last] = [:]) {

            self.current = current

            self.running = running

            self.last = last

        }

    }

    private init() {}

    public func start(plugin: CompanionPlugin, indigo: IndigoStore) {
        // A fetch or send begun for the other house drops its answer (round-2 review, startup L3).
        inflight?.cancel()
        inflight = nil
        generation += 1
        gate.clear()
        syncProblem = nil
        self.plugin = plugin
        self.indigo = indigo
        demo = indigo.isDemo
        syncedVersion = demo ? 0 : UserDefaults.standard.integer(forKey: "activitiesSyncedVersion")
        dirty = demo ? false : UserDefaults.standard.bool(forKey: "activitiesDirty")
        if let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) {
            activities = file.activities
        } else {
            // No file, or one that can't be read: what this device remembers sharing is gone, so the
            // shared copy is fetched before anything is sent. Otherwise the next change here would
            // replace everyone's activities with a near-empty list (stability review, 16 November 2026).
            activities = []
            syncedVersion = 0
            dirty = false
        }
        if demo && activities.isEmpty { activities = Self.demoActivities(indigo) }
        // `-IndigoHomeRunActivity <name>`: the demo house starts that activity (simulator checks).
        let arguments = ProcessInfo.processInfo.arguments
        if demo, let index = arguments.firstIndex(of: "-IndigoHomeRunActivity"), index + 1 < arguments.count,
           let wanted = activities.first(where: { $0.name == arguments[index + 1] }) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                self.run(wanted)
            }
        }
    }

    /// The demo house's activities, in its two Great Room systems (`SystemStore.demoSystems`): watching
    /// the Apple TV, listening to music with the TV off (no display), the projector, and an off for each.
    private static func demoActivities(_ indigo: IndigoStore) -> [Activity] {
        func id(_ name: String) -> Int { indigo.devices.values.first { $0.name == name }?.id ?? 0 }
        let receiver = id("Great Room Receiver"), tv = id("Office TV"), appleTV = id("Office Apple TV")
        let projector = id("Great Room Projector")
        func step(_ device: Int, _ command: String) -> ActivityStep {
            var step = ActivityStep(kind: "command")
            step.device = device
            step.command = command
            return step
        }
        func make(_ name: String, _ system: String, icon: String = "", off: Bool = false, _ steps: [ActivityStep]) -> Activity {
            var activity = Activity()
            activity.id = "demo-" + name.lowercased().replacingOccurrences(of: " ", with: "-")
            activity.name = name
            activity.room = "Great Room"
            activity.system = system
            activity.icon = icon
            activity.off = off
            activity.steps = steps
            return activity
        }
        let tvSystem = SystemStore.demoTVSystem, projectorSystem = SystemStore.demoProjectorSystem
        let watch = make("Watch Apple TV", tvSystem, icon: "appletv", [
            step(receiver, "power:on"), step(receiver, "input:MPLAY"), step(tv, "power:on"), step(tv, "input:HDMI_1"),
            step(appleTV, "power:on")])
        var music = make("Listen to Music", tvSystem, icon: "music.note", [
            step(receiver, "power:on"), step(receiver, "input:MPLAY"), step(appleTV, "power:on"), step(tv, "power:off")])
        music.video = 0
        let off = make("Great Room Off", tvSystem, off: true, [
            step(tv, "power:off"), step(receiver, "power:off"), step(appleTV, "power:off")])
        var film = make("Projector Film", projectorSystem, icon: "film", [step(projector, "send:Power")])
        film.volume = projector
        let projectorOff = make("Projector Off", projectorSystem, off: true, [step(projector, "send:Power")])
        return [watch, music, off, film, projectorOff]
    }

    // MARK: What is happening

    public var status: Status {
        guard let text = indigo?.variable(named: Self.statusVariable)?.value else { return Status() }
        if let read = readStatus, read.text == text { return read.status }
        let status = (try? JSONDecoder().decode(Status.self, from: Data(text.utf8))) ?? Status()
        readStatus = (text, status)
        return status
    }
    /// Read again only when the variable's text changes.
    @ObservationIgnored private var readStatus: (text: String, status: Status)?

    /// What an activity takes over from: its A/V system, or (with none) its room, as the plugin keys it.
    public func scope(_ activity: Activity) -> String {
        SystemStore.shared.system(for: activity)?.id ?? activity.room
    }

    /// The activity last started in a scope, where there is no plugin to say (the demo house, practice).
    public func pretendCurrent(_ scope: String) -> String? { pretend[scope] }

    /// Whether this is the activity its system is in now. With a system, the equipment's state decides
    /// (`SystemStore.state`), however it got there; an off activity is current while the system is off.
    public func isCurrent(_ activity: Activity) -> Bool {
        if let system = SystemStore.shared.system(for: activity) {
            return SystemStore.shared.state(system).activity == activity.id
        }
        if !activity.off, pretend[activity.room] == activity.id { return true }
        return status.current[activity.room] == activity.id
    }

    /// "2 of 5" while it runs.
    public func progress(_ activity: Activity) -> String? {
        guard let run = status.running[scope(activity)], run.id == activity.id else { return nil }
        return "\(run.step) of \(run.of)"
    }

    /// What went wrong the last time it ran, if anything.
    public func failures(_ activity: Activity) -> [String] {
        guard let last = status.last[scope(activity)], last.id == activity.id else { return [] }
        return last.failed
    }

    /// Activities of no system (written by a build before systems, for a room no system was made from).
    public var withoutSystem: [Activity] { activities.filter { SystemStore.shared.system(for: $0) == nil } }

    public var rooms: [String] {
        var seen: [String] = []
        for activity in activities where !activity.room.isEmpty && !seen.contains(activity.room) { seen.append(activity.room) }
        return seen
    }

    public func activity(_ id: String) -> Activity? { activities.first { $0.id == id } }

    /// Where running this activity takes the device it was started on: its first "open" step whose
    /// dashboard still exists.
    public func destination(_ activity: Activity, among screens: [ScreenDocument]) -> Place? {
        for step in activity.steps where step.kind == "open" {
            if let id = step.screen.flatMap(UUID.init(uuidString:)), screens.contains(where: { $0.id == id }) {
                return .screen(id)
            }
        }
        return nil
    }

    // MARK: Running

    public func run(_ activity: Activity) {
        guard let plugin, OperateRules.check(.operateAV, indigo: plugin.indigo) else { return }
        let practice = UserDefaults.standard.bool(forKey: "practiceMode")
        if demo || practice || !plugin.isAvailable {
            if demo || practice {
                // Only a pretend run shows as running: without the plugin nothing ran (review, 18 November 2026).
                let scope = scope(activity)
                let inSystem = SystemStore.shared.system(for: activity) != nil
                pretend[scope] = activity.off && !inSystem ? nil : activity.id
            } else {
                problem = "Activities need the House Touch plugin on the Indigo Mac."
            }
            if demo || practice {
                // Shown as if it ran: each command's change, so the remote follows (the TV goes off for music).
                let control = AVControl(indigo: plugin.indigo, plugin: plugin)
                for step in activity.steps where step.kind == "command" {
                    guard let device = step.device, let command = step.command else { continue }
                    let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
                    let head = parts.first ?? "", tail = parts.count > 1 ? parts[1] : ""
                    switch head {
                    case "power" where tail == "on" || tail == "off": control.send(device, "power", tail == "on")
                    case "input": control.send(device, "power", true); control.send(device, "input", tail)
                    case "send": control.send(device, "send", tail)
                    default: break
                    }
                }
            }
            return
        }
        Task {
            do {
                // The plugin runs what it has: make sure it has this device's latest first.
                await sendIfDirty()
                problem = nil
                try await plugin.activityRun(id: activity.id)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    public func clearProblem() { problem = nil }

    // MARK: Editing

    public func save(_ activity: Activity) {
        if let index = activities.firstIndex(where: { $0.id == activity.id }) {
            activities[index] = activity
        } else {
            activities.append(activity)
        }
        changed()
    }

    public func delete(_ id: String) {
        activities.removeAll { $0.id == id }
        changed()
    }

    public func move(from source: IndexSet, to destination: Int) {
        activities.move(fromOffsets: source, toOffset: destination)
        changed()
    }

    private func changed() {
        write()
        edits += 1
        dirty = true
        gate.clear()        // a new change is worth sending again, even after a refusal
        if !demo { UserDefaults.standard.set(true, forKey: "activitiesDirty") }   // the demo house never touches the real house's sharing state
        reconcile()
    }

    private func write() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(File(activities: activities)).write(to: url, options: .atomic)
    }

    private var url: URL { Self.fileURL(demo: demo) }

    private static func fileURL(demo: Bool) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(demo ? "Activities Demo" : "Activities", isDirectory: true)
            .appendingPathComponent("activities.json")
    }

    /// "Reset This Device's Connection" (round 6, security L4): the real house's activities are its own,
    /// shared through its plugin, so they go from this device with what it remembered about sharing them,
    /// and a fetch or send under way drops its answer. They come back from the plugin when the device
    /// connects to that house again. Never touches the demo house's.
    public func forgetHouse() {
        inflight?.cancel()
        inflight = nil
        generation += 1
        gate.clear()
        edits = 0
        problem = nil
        syncProblem = nil
        try? FileManager.default.removeItem(at: Self.fileURL(demo: false))
        UserDefaults.standard.removeObject(forKey: "activitiesSyncedVersion")
        UserDefaults.standard.removeObject(forKey: "activitiesDirty")
        guard !demo else { return }
        activities = []
        pretend = [:]
        syncedVersion = 0
        dirty = false
    }

    // MARK: Sharing through the plugin

    /// A change made here that hasn't reached the plugin yet: tried again every 30 seconds and when the
    /// app comes back to the front (`HouseSyncRetry`).
    /// A change the plugin refused for good isn't retried by itself (`ShareGate`).
    public var hasUnsent: Bool { dirty && !demo && !gate.isRefused }

    /// The change waiting here was refused by the plugin (in its words), or nil.
    public var refusal: String? { refusalShown }
    @ObservationIgnored private var gate = ShareGate() {
        didSet { if refusalShown != gate.refusal { refusalShown = gate.refusal } }
    }
    private var refusalShown: String?
    /// Moves on every `start`, so an answer for the house that was left is dropped.
    @ObservationIgnored private var generation = 0

    /// "Discard My Change": drops the refused change and takes the shared copy again.
    public func discardUnsent() {
        guard !demo else { return }
        gate.clear()
        syncProblem = nil
        guard plugin != nil else {
            settle(syncedVersion)
            syncProblem = ShareGate.noSharedCopyText(what: "activities")
            return
        }
        // Whether there is a shared copy is the plugin's own answer, not its status, which can be missing
        // for a moment (round-4 review, correctness L5). With none, the change stays here and says so.
        settle(0)
        let round = generation
        Task {
            await inflight?.value
            guard round == generation, await fetch(round), round == generation else { return }
            if syncedVersion == 0 { syncProblem = ShareGate.noSharedCopyText(what: "activities") }
        }
    }

    /// Brings this device and the Indigo Mac into step. Does nothing without the plugin.
    public func reconcile() {
        guard let plugin, !demo, plugin.isAvailable, inflight == nil else { return }
        let theirs = plugin.status?.versions["doc.activities.all"] ?? 0
        guard gate.step(dirty: dirty, theirs: theirs, synced: syncedVersion) != .none else { return }
        let round = generation
        inflight = Task {
            // Round again while changes keep arriving during a send, so none is left behind marked
            // as shared (found by the stability review, 16 November 2026).
            var rounds = 0
            var failed = false
            repeat {
                rounds += 1
                failed = !(dirty ? await send(round, theirs: theirs) : await fetch(round))
            } while dirty && rounds < 5 && !failed && round == generation && !gate.isRefused
            if round == generation { inflight = nil }
        }
    }

    /// The send or fetch under way, if any.
    @ObservationIgnored private var inflight: Task<Void, Never>?
    /// Counts changes made on this device, so a send knows whether more arrived while it was away.
    @ObservationIgnored private var edits = 0

    /// Before running an activity: wait for anything under way, then send this device's latest.
    private func sendIfDirty() async {
        await inflight?.value
        if dirty {
            reconcile()
            await inflight?.value
        }
    }

    /// False when it failed (or belongs to a house that has since been left).
    private func fetch(_ round: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let doc = try await plugin.doc(kind: "activities", id: "all")
            guard round == generation, !Task.isCancelled else { return false }
            // A change made here while the fetch was away is not thrown away by it: the next round
            // sends it, and the plugin says if it clashes.
            guard edits == before else { return true }
            if !doc.json.isEmpty { take(doc.json) }
            settle(doc.version)
            if !gate.isRefused { syncProblem = nil }
            return true
        } catch {
            guard round == generation else { return false }
            syncProblem = error.localizedDescription
            return false
        }
    }

    private func send(_ round: Int, theirs: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let json = String(decoding: try JSONEncoder().encode(File(activities: activities)), as: UTF8.self)
            let result = try await plugin.saveDoc(kind: "activities", id: "all", json: json, baseVersion: syncedVersion)
            guard round == generation, !Task.isCancelled else { return false }
            gate.clear()
            switch result {
            case .saved(let version):
                syncProblem = nil
                settle(version, stillDirty: edits != before)
            case .conflict(let version, let theirJSON):
                take(theirJSON)
                settle(version)
                syncProblem = "Activities were changed on another device at the same time. Theirs were kept; check yours."
            case .kept(let version, let theirJSON, let reason):
                take(theirJSON)
                settle(version)
                syncProblem = reason
            }
            return true
        } catch {
            guard round == generation else { return false }
            if let message = CompanionPlugin.finalRefusal(error) {
                if gate.refused(message, theirs: theirs) {
                    gate.clear()
                    settle(0)
                    if await fetch(round) { syncProblem = ShareGate.replacedText(message, what: "activities") }
                } else {
                    syncProblem = ShareGate.refusedText(message, what: "activities")
                }
            } else {
                syncProblem = error.localizedDescription
            }
            return false
        }
    }

    private func take(_ json: String) {
        guard let file = try? JSONDecoder().decode(File.self, from: Data(json.utf8)) else { return }
        activities = file.activities
        write()
    }

    private func settle(_ version: Int, stillDirty: Bool = false) {
        syncedVersion = version
        dirty = stillDirty
        guard !demo else { return }
        UserDefaults.standard.set(version, forKey: "activitiesSyncedVersion")
        UserDefaults.standard.set(stillDirty, forKey: "activitiesDirty")
    }
}
