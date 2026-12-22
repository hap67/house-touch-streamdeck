import SwiftUI
import Observation

/// Where an A/V system is, for getting there: a folder, a plan or a dashboard. Navigation only.
public struct SystemPlace: Codable, Equatable, Hashable {
    /// "folder", "plan" or "dashboard".
    public var kind: String
    public var id: String

    public init(kind: String, id: String) {
        self.kind = kind
        self.id = id
    }

    public var place: Place? {
        switch kind {
        case "folder": return Int(id).map { .room($0) }
        case "plan": return UUID(uuidString: id).map { .plan($0) }
        case "dashboard": return UUID(uuidString: id).map { .screen($0) }
        default: return nil
        }
    }
}

/// An A/V system: the equipment that works together in one place, such as "Great Room TV" (owner,
/// 18 November 2026, notes 12, 31 and 32). One display or none, a receiver or speakers, and sources (an
/// Apple TV, a cable box: any A/V device, IR included). Several systems may share a room (the owner's
/// office has two). Activities and remote dashboards belong to a system; a profile's remote button opens
/// one. The plugin keeps the shared copy (document kind `systems`, see `av/systems.py`) and works out
/// which activity each system is in.
public struct AVSystem: Codable, Identifiable, Equatable {
    public var id = UUID().uuidString
    public var name = "New System"
    /// The screen, or 0 for none.
    public var display = 0
    /// The receiver or speakers, or 0 (the display's own speakers).
    public var audio = 0
    public var sources: [Int] = []
    public var place: SystemPlace? = nil
    /// Made from the activities of this room (`migrated`): those activities belong here.
    public var fromRoom = ""
    public var migrated = false
    /// Roles a migration guessed from names ("display"): shown as "check this".
    public var guessed: [String]? = nil
    public var extra: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, display, audio, sources, place, fromRoom, migrated, guessed
    }

    public init(name: String = "New System") { self.name = name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decode(String.self, forKey: .name)) ?? "A/V"
        display = (try? c.decode(Int.self, forKey: .display)) ?? 0
        audio = (try? c.decode(Int.self, forKey: .audio)) ?? 0
        sources = (try? c.decode([Int].self, forKey: .sources)) ?? []
        place = try? c.decodeIfPresent(SystemPlace.self, forKey: .place)
        fromRoom = (try? c.decode(String.self, forKey: .fromRoom)) ?? ""
        migrated = (try? c.decode(Bool.self, forKey: .migrated)) ?? false
        guessed = try? c.decodeIfPresent([String].self, forKey: .guessed)
        extra = UnknownKeys.read(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(display, forKey: .display)
        try c.encode(audio, forKey: .audio)
        try c.encode(sources, forKey: .sources)
        try c.encodeIfPresent(place, forKey: .place)
        if !fromRoom.isEmpty { try c.encode(fromRoom, forKey: .fromRoom) }
        if migrated { try c.encode(true, forKey: .migrated) }
        try c.encodeIfPresent(guessed, forKey: .guessed)
        try UnknownKeys.write(extra, to: encoder)
    }

    /// Every device: display, then receiver or speakers, then sources.
    public var equipment: [Int] {
        var found: [Int] = []
        for id in [display, audio] + sources where id > 0 && !found.contains(id) { found.append(id) }
        return found
    }

    /// The display an activity shows on: its own choice (0 is none, for music), else the system's.
    public func video(_ activity: Activity?) -> Int {
        if let activity, let chosen = activity.video { return chosen }
        return display
    }

    /// Where an activity's volume and mute go: its own choice, else the receiver or speakers, else the
    /// display it shows on (as `av/systems.py` decides it).
    public func volume(_ activity: Activity?) -> Int {
        if let chosen = activity?.volume, chosen > 0 { return chosen }
        if audio > 0 { return audio }
        let shown = video(activity)
        return shown > 0 ? shown : display
    }
}

/// What the plugin publishes for one system, in `indigo_home_activities` under "systems".
public struct SystemState: Decodable, Equatable {
    public var activity: String?
    /// "running", "ran", "matched", "off" or "none".
    public var how: String
    /// False when the answer leans on IR equipment's last-sent state.
    public var sure: Bool
    public var video: Int
    public var volume: Int
    public var ir: [Int]

    public init(activity: String? = nil, how: String = "none", sure: Bool = true, video: Int = 0, volume: Int = 0, ir: [Int] = []) {
        self.activity = activity
        self.how = how
        self.sure = sure
        self.video = video
        self.volume = volume
        self.ir = ir
    }

    private enum CodingKeys: String, CodingKey { case activity, how, sure, video, volume, ir }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activity = try? c.decodeIfPresent(String.self, forKey: .activity)
        how = (try? c.decode(String.self, forKey: .how)) ?? "none"
        sure = (try? c.decode(Bool.self, forKey: .sure)) ?? true
        video = (try? c.decode(Int.self, forKey: .video)) ?? 0
        volume = (try? c.decode(Int.self, forKey: .volume)) ?? 0
        ir = (try? c.decode([Int].self, forKey: .ir)) ?? []
    }
}

/// The house's A/V systems: one small file on the device, shared through the plugin (document kind
/// `systems`), like the activities. Which activity each is in comes live from the plugin's variable.
@MainActor
@Observable
public final class SystemStore {
    public static let shared = SystemStore()

    public private(set) var systems: [AVSystem] = []
    /// The last volume, power or "Something not on?" command that failed, in words.
    public private(set) var problem: String?
    /// Sharing the systems through the plugin went wrong, or another device changed them at the same
    /// time. Cleared by the next successful sync. Kept apart from `problem` so a failed volume press
    /// doesn't stop the sync, and a sync error doesn't show as a remote's problem.
    public private(set) var syncProblem: String?

    public static let clashMessage = "Another device changed the systems at the same time. Check yours."

    @ObservationIgnored private var plugin: CompanionPlugin?
    @ObservationIgnored private weak var indigo: IndigoStore?
    @ObservationIgnored private var demo = false
    @ObservationIgnored private var syncedVersion = 0
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var inflight: Task<Void, Never>?
    @ObservationIgnored private var edits = 0
    /// The shared copy as last synced, to tell on a clash what the other device changed.
    @ObservationIgnored private var base: [AVSystem] = []
    /// Systems changed or deleted here since the last sync, each with the edit count when it happened.
    @ObservationIgnored private var edited: [String: Int] = [:]
    @ObservationIgnored private var deleted: [String: Int] = [:]

    /// This device's file. `base`, `edited` and `deleted` stay on the device; the plugin gets `Shared`.
    private struct File: Codable {
        var systems: [AVSystem] = []
        var base: [AVSystem]? = nil
        var edited: [String: Int]? = nil
        var deleted: [String: Int]? = nil
    }

    private struct Shared: Codable { var systems: [AVSystem] = [] }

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
        syncedVersion = demo ? 0 : UserDefaults.standard.integer(forKey: "systemsSyncedVersion")
        dirty = demo ? false : UserDefaults.standard.bool(forKey: "systemsDirty")
        if let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) {
            systems = file.systems
            base = file.base ?? file.systems
            edited = file.edited ?? [:]
            deleted = file.deleted ?? [:]
        } else {
            // Nothing here: fetch the shared copy before sending anything (as ActivityStore does).
            systems = []
            base = []
            edited = [:]
            deleted = [:]
            syncedVersion = 0
            dirty = false
        }
        edits = (Array(edited.values) + Array(deleted.values)).max() ?? 0
        if demo && systems.isEmpty { systems = Self.demoSystems(indigo) }
    }

    /// The demo house: two systems in the Great Room, one with a music-only activity (see
    /// `ActivityStore.demoActivities`).
    public static let demoTVSystem = "sys-great-room"
    public static let demoProjectorSystem = "sys-great-room-projector"

    private static func demoSystems(_ indigo: IndigoStore) -> [AVSystem] {
        func id(_ name: String) -> Int { indigo.devices.values.first { $0.name == name }?.id ?? 0 }
        var tv = AVSystem(name: "Great Room TV")
        tv.id = demoTVSystem
        tv.display = id("Office TV")
        tv.audio = id("Great Room Receiver")
        tv.sources = [id("Office Apple TV")].filter { $0 > 0 }
        if let folder = indigo.devices.values.first(where: { $0.name == "Great Room Receiver" })?.folderId {
            tv.place = SystemPlace(kind: "folder", id: String(folder))
        }
        var projector = AVSystem(name: "Great Room Projector")
        projector.id = demoProjectorSystem
        projector.display = id("Great Room Projector")
        projector.place = tv.place
        return [tv, projector]
    }

    // MARK: Finding

    public func system(_ id: String?) -> AVSystem? {
        guard let id, !id.isEmpty else { return nil }
        return systems.first { $0.id == id }
    }

    /// The system an activity belongs to: the one it names, else the migrated system of its room.
    public func system(for activity: Activity) -> AVSystem? {
        if let named = system(activity.system) { return named }
        return systems.first { $0.migrated && $0.fromRoom == activity.room }
    }

    public func activities(of system: AVSystem) -> [Activity] {
        ActivityStore.shared.activities.filter { self.system(for: $0)?.id == system.id }
    }

    /// The system a remote dashboard belongs to: the one it names, else (dashboards made before systems)
    /// the migrated system named after one of the folders it lists.
    public func system(of screen: ScreenDocument) -> AVSystem? {
        if let named = system(screen.system) { return named }
        guard screen.remote, let indigo else { return nil }
        let names = (screen.rooms ?? []).compactMap { indigo.deviceFolders[$0] }
        return systems.first { $0.migrated && names.contains($0.fromRoom) }
    }

    /// A system's remote dashboards, among those shown.
    public func remotes(of system: AVSystem, among screens: [ScreenDocument]) -> [ScreenDocument] {
        screens.filter { $0.remote && self.system(of: $0)?.id == system.id }
    }

    // MARK: Which activity, video and volume

    /// What the plugin says about a system now; in the demo house and practice, worked out here from the
    /// activity last started.
    public func state(_ system: AVSystem) -> SystemState {
        let activities = ActivityStore.shared
        if !demo, !UserDefaults.standard.bool(forKey: "practiceMode"), let known = activities.status.systems?[system.id] {
            return known
        }
        let current = activities.pretendCurrent(system.id).flatMap { activities.activity($0) }
        let ir = system.equipment.filter { AVDevice(indigo?.devices[$0])?.isIR ?? false }
        guard let current else { return SystemState(how: "none", sure: true, video: 0, volume: system.volume(nil), ir: ir) }
        return SystemState(activity: current.id, how: current.off ? "off" : "matched", sure: true,
                           video: current.off ? 0 : system.video(current),
                           volume: system.volume(current.off ? nil : current), ir: ir)
    }

    public func currentActivity(_ system: AVSystem) -> Activity? {
        state(system).activity.flatMap { ActivityStore.shared.activity($0) }
    }

    /// Whether the remote's video controls should show: the current activity has a display and that
    /// display isn't known to be off. IR displays only know what was last sent, so they never count as
    /// known to be off. With no activity current, the system's own display decides.
    public func showsVideo(_ system: AVSystem) -> Bool {
        let state = state(system)
        let display: Int
        if state.activity != nil, state.how != "off" {
            display = state.video
        } else {
            display = system.display
        }
        guard display > 0 else { return false }
        guard let av = AVDevice(indigo?.devices[display]) else { return true }
        if av.twoWay && (!av.power || !av.screenOn) { return false }
        if state.how == "off" { return false }
        return true
    }

    /// The device the remote's volume goes to now.
    public func volumeDevice(_ system: AVSystem) -> AVDevice? {
        let id = state(system).volume
        return AVDevice(indigo?.devices[id > 0 ? id : system.volume(nil)])
    }

    /// The system's IR equipment.
    public func irDevices(_ system: AVSystem) -> [AVDevice] {
        system.equipment.compactMap { AVDevice(indigo?.devices[$0]) }.filter(\.isIR)
    }

    // MARK: "Something not on?"

    /// The guided "Something not on?" for a system, from its equipment and the activity it is in now
    /// (`FixIt`). The display is the one the current activity shows on (else the system's); the sound
    /// goes where its volume goes; everything else is a source.
    public func fixIt(_ system: AVSystem) -> FixIt {
        let current = currentActivity(system)
        let active = current.flatMap { $0.off ? nil : $0 }
        let shown = system.video(active)
        let displayID = shown > 0 ? shown : system.display
        let volumeID = system.volume(active)
        let audioID = volumeID > 0 && volumeID != displayID ? volumeID : (system.audio != displayID ? system.audio : 0)
        var order: [Int] = []
        for id in [displayID, audioID] + system.equipment where id > 0 && !order.contains(id) { order.append(id) }
        let devices: [FixIt.Device] = order.compactMap { id in
            guard let av = AVDevice(indigo?.devices[id]) else { return nil }
            let role: FixIt.Device.Role = id == displayID ? .display : id == audioID ? .audio : .source
            let wanted = Self.wantedInput(av, in: active)
            return FixIt.Device(id: id, name: av.name, role: role, reportsState: av.twoWay, isOn: av.power,
                                shouldBeOn: Self.shouldBeOn(id, in: active, of: system),
                                input: av.input, wantedInput: wanted?.code, wantedInputName: wanted?.name ?? "",
                                canPress: av.twoWay || Self.pressButton(av) != nil)
        }
        return FixIt(systemName: system.name, devices: devices)
    }

    /// Whether an activity has a device on: its last power step says so; any other command means it is
    /// in use; a device the activity doesn't mention is on only as its display or where its volume goes.
    /// With no activity (or the system off) nothing should be on.
    public static func shouldBeOn(_ id: Int, in activity: Activity?, of system: AVSystem) -> Bool {
        guard let activity, !activity.off else { return false }
        let commands = activity.steps.filter { $0.kind == "command" && $0.device == id }.compactMap(\.command)
        if let last = commands.last(where: { $0.hasPrefix("power:") }) { return last == "power:on" }
        if !commands.isEmpty { return true }
        return id == system.video(activity) || id == system.volume(activity)
    }

    /// The input an activity chooses on a device: an "input:" step (a code, named from the device's own
    /// list), or for IR the last input button it presses (HDMI 1, Input, AV…).
    public static func wantedInput(_ av: AVDevice, in activity: Activity?) -> (code: String, name: String)? {
        guard let activity else { return nil }
        let commands = activity.steps.filter { $0.kind == "command" && $0.device == av.id }.compactMap(\.command)
        if let step = commands.last(where: { $0.hasPrefix("input:") }) {
            let code = String(step.dropFirst("input:".count))
            return (code, av.inputs.first { $0.code == code }?.name ?? code)
        }
        guard av.isIR else { return nil }
        let inputWords = ["hdmi", "input", "av", "video", "component", "composite", "source", "usb", "dvi", "vga", "aux"]
        if let step = commands.last(where: { command in
            guard command.hasPrefix("send:") else { return false }
            let button = command.dropFirst("send:".count).lowercased()
            return inputWords.contains { button.hasPrefix($0) }
        }) {
            let button = String(step.dropFirst("send:".count))
            return (button, button)
        }
        return nil
    }

    /// Carries out what a fix-it step asks for.
    public func perform(_ effects: [FixIt.Effect], system: AVSystem, control: AVControl) {
        for effect in effects {
            switch effect {
            case .press(let id, let actual):
                if let av = AVDevice(indigo?.devices[id]) { pressPower(av, actual: actual, control: control) }
            case .believe(let id, let on):
                if let av = AVDevice(indigo?.devices[id]) { believe(av, on: on) }
            case .power(let id, let on):
                control.send(id, "power", on)
            case .input(let id, let code):
                control.send(id, "input", code)
            case .send(let id, let button):
                control.send(id, "send", button)
            case .log(let fixed, let steps):
                logFixIt(system, fixed: fixed, steps: steps)
            }
        }
    }

    /// The person says an IR device is `on`: House Touch believes them. Nothing is sent to it.
    public func believe(_ av: AVDevice, on: Bool) {
        guard let indigo, OperateRules.check(.operateAV, indigo: indigo) else { return }
        if demo || indigo.settings.practiceMode || plugin?.isAvailable != true {
            indigo.fake(av.id) { raw in raw["onState"] = .bool(on) }
            return
        }
        guard let plugin else { return }
        problem = nil
        Task {
            do {
                let (data, status) = try await plugin.request("ir_believe", body: ["device": av.id, "power": on])
                try plugin.check(data, status)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// "Fix-it on <system>: …" in Indigo's log, for the owner to read. Nothing in the demo house.
    public func logFixIt(_ system: AVSystem, fixed: Bool, steps: [String]) {
        guard let indigo, !demo, !indigo.settings.practiceMode, let plugin, plugin.isAvailable else { return }
        Task {
            _ = try? await plugin.request("fixit_log", body: ["system": system.id, "name": system.name,
                                                             "fixed": fixed, "steps": steps])
        }
    }

    // MARK: Commands

    /// The remote's volume and mute: to the device the current activity names. Through the plugin when
    /// it is there (it routes and logs); here otherwise (the demo house, practice).
    public func volume(_ system: AVSystem, _ command: String, value: Any? = nil, control: AVControl) {
        guard let indigo, OperateRules.check(.operateAV, indigo: indigo) else { return }
        guard let av = volumeDevice(system) else {
            problem = "\u{201C}\(system.name)\u{201D} has nothing to send the volume to."
            return
        }
        if demo || indigo.settings.practiceMode || plugin?.isAvailable != true {
            guard let (name, routed) = Self.route(av, command, value) else {
                problem = "\(av.name) has no \(command == "mute" ? "mute" : "volume") control."
                return
            }
            control.send(av.id, name, routed)
            return
        }
        guard let plugin else { return }
        problem = nil
        Task {
            do {
                var body: [String: Any] = ["system": system.id, "command": command]
                if let value { body["value"] = value }
                let (data, status) = try await plugin.request("system_volume", body: body)
                try plugin.check(data, status)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// What a volume command means on one device, as `systems.volume_route` decides it in the plugin.
    public static func route(_ av: AVDevice, _ command: String, _ value: Any?) -> (String, Any?)? {
        if av.hasVolume { return (command, value) }
        if av.isAppleTV {
            switch command {
            case "volumeUp": return ("send", "VOLUME_UP")
            case "volumeDown": return ("send", "VOLUME_DOWN")
            default: return nil
            }
        }
        if av.isIR {
            let names: [String: [String]] = ["volumeUp": ["volume up", "vol up", "volumeup", "vol +", "volume +"],
                                             "volumeDown": ["volume down", "vol down", "volumedown", "vol -", "volume -"],
                                             "mute": ["mute", "mute toggle"]]
            for wanted in names[command] ?? [] {
                if let button = av.buttons.first(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == wanted }) {
                    return ("send", button)
                }
            }
        }
        return nil
    }

    /// Whether the volume device has a mute and a level the remote can show.
    public static func hasMute(_ av: AVDevice) -> Bool { route(av, "mute", nil) != nil }

    /// One Power press for an IR device ("Something not on?"). Without `actual` it brings the device to
    /// where House Touch believes it is; with `actual` (what the person sees it doing) the belief is set
    /// to that first and the press switches it the other way (see `IRDevice.press_power` in the plugin).
    public func pressPower(_ av: AVDevice, actual: Bool? = nil, control: AVControl) {
        guard let indigo, OperateRules.check(.operateAV, indigo: indigo) else { return }
        if demo || indigo.settings.practiceMode || plugin?.isAvailable != true {
            guard let actual else {
                if let button = Self.pressButton(av) { control.send(av.id, "send", button) }
                return
            }
            // As the plugin does it: believed `actual`, one press, believed the other way.
            guard let button = Self.pressButton(av, toward: !actual) else { return }
            indigo.fake(av.id) { raw in
                var states = raw["states"]?.object ?? [:]
                states["lastSent"] = .string(button)
                states["lastSentAt"] = .number(Date().timeIntervalSince1970)
                raw["states"] = .object(states)
                raw["onState"] = .bool(!actual)
            }
            return
        }
        guard let plugin else { return }
        problem = nil
        Task {
            do {
                var body: [String: Any] = ["device": av.id]
                if let actual { body["actual"] = actual }
                let (data, status) = try await plugin.request("ir_power", body: body)
                try plugin.check(data, status)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// The button a press sends: Power On or Power Off to match what is believed, else the toggle.
    public static func pressButton(_ av: AVDevice) -> String? { pressButton(av, toward: av.power) }

    /// The button that turns it `on` (or off): the separate code, else the toggle.
    public static func pressButton(_ av: AVDevice, toward on: Bool) -> String? {
        let lower = Dictionary(av.buttons.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        return lower[on ? "power on" : "power off"] ?? lower["power"] ?? lower["power toggle"]
    }

    public func clearProblem() { problem = nil }
    public func clearSyncProblem() { syncProblem = nil }

    // MARK: Editing

    public func save(_ system: AVSystem) {
        if let index = systems.firstIndex(where: { $0.id == system.id }) {
            systems[index] = system
        } else {
            systems.append(system)
        }
        edits += 1
        edited[system.id] = edits
        deleted[system.id] = nil
        changed()
    }

    public func delete(_ id: String) {
        systems.removeAll { $0.id == id }
        edits += 1
        deleted[id] = edits
        edited[id] = nil
        changed()
    }

    private func changed() {
        write()
        dirty = true
        gate.clear()        // a new change is worth sending again, even after a refusal
        if !demo { UserDefaults.standard.set(true, forKey: "systemsDirty") }
        reconcile()
    }

    private func write() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = File(systems: systems, base: base, edited: edited, deleted: deleted)
        try? JSONEncoder().encode(file).write(to: url, options: .atomic)
    }

    /// A sync clash, merged by id: the other device's list, with the systems changed here since the last
    /// sync put back over theirs (or added again), and those deleted here left out. `clashed` is true
    /// when that overrode a change the other device made (both changed one system, they changed one
    /// deleted here, or they deleted one changed here), so the person is asked to check.
    public static func merge(mine: [AVSystem], theirs: [AVSystem], base: [AVSystem],
                             edited: Set<String>, deleted: Set<String>) -> (systems: [AVSystem], clashed: Bool) {
        let before = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var clashed = false
        for id in deleted {
            if let theirsNow = theirs.first(where: { $0.id == id }), let was = before[id], theirsNow != was { clashed = true }
        }
        var result = theirs.filter { !deleted.contains($0.id) }
        for system in mine where edited.contains(system.id) {
            let was = before[system.id]
            if let index = result.firstIndex(where: { $0.id == system.id }) {
                if let was, result[index] != was, result[index] != system { clashed = true }
                result[index] = system
            } else {
                // Not in theirs: new here (no earlier copy), or deleted there after it was synced.
                if was != nil { clashed = true }
                result.append(system)
            }
        }
        return (result, clashed)
    }

    private var url: URL { Self.fileURL(demo: demo) }

    private static func fileURL(demo: Bool) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(demo ? "Systems Demo" : "Systems", isDirectory: true)
            .appendingPathComponent("systems.json")
    }

    /// "Reset This Device's Connection" (round 6, security L4): the real house's A/V systems go from this
    /// device with what it remembered about sharing them, and a fetch or send under way drops its answer
    /// (so nothing of the old house is sent to the next house's plugin). They come back from the plugin
    /// when the device connects to that house again. Never touches the demo house's.
    public func forgetHouse() {
        inflight?.cancel()
        inflight = nil
        generation += 1
        gate.clear()
        problem = nil
        syncProblem = nil
        try? FileManager.default.removeItem(at: Self.fileURL(demo: false))
        UserDefaults.standard.removeObject(forKey: "systemsSyncedVersion")
        UserDefaults.standard.removeObject(forKey: "systemsDirty")
        guard !demo else { return }
        systems = []
        base = []
        edited = [:]
        deleted = [:]
        edits = 0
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
            settle(syncedVersion, sentAt: edits)
            syncProblem = ShareGate.noSharedCopyText(what: "the A/V systems")
            return
        }
        // Whether there is a shared copy is the plugin's own answer, not its status, which can be missing
        // for a moment (round-4 review, correctness L5). With none, the change stays here and says so.
        settle(0, sentAt: edits)
        let round = generation
        Task {
            await inflight?.value
            guard round == generation, await fetch(round), round == generation else { return }
            if syncedVersion == 0 { syncProblem = ShareGate.noSharedCopyText(what: "the A/V systems") }
        }
    }

    public func reconcile() {
        guard let plugin, !demo, plugin.isAvailable, inflight == nil else { return }
        let theirs = plugin.status?.versions["doc.systems.all"] ?? 0
        guard gate.step(dirty: dirty, theirs: theirs, synced: syncedVersion) != .none else { return }
        let round = generation
        inflight = Task {
            var rounds = 0
            var clashed = false
            var failed = false
            repeat {
                rounds += 1
                if dirty {
                    switch await send(round, theirs: theirs) {
                    case .some(true): clashed = true
                    case .some(false): break
                    case nil: failed = true
                    }
                } else {
                    failed = !(await fetch(round))
                }
            } while dirty && rounds < 5 && !failed && round == generation && !gate.isRefused
            guard round == generation else { return }
            // Said after the merge has been sent, so the successful send doesn't clear it at once.
            if clashed && syncProblem == nil { syncProblem = Self.clashMessage }
            inflight = nil
        }
    }

    /// False when it failed (or belongs to a house that has since been left).
    private func fetch(_ round: Int) async -> Bool {
        guard let plugin else { return false }
        do {
            let before = edits
            let doc = try await plugin.doc(kind: "systems", id: "all")
            guard round == generation, !Task.isCancelled else { return false }
            guard edits == before else { return true }
            if !doc.json.isEmpty, let file = try? JSONDecoder().decode(Shared.self, from: Data(doc.json.utf8)) {
                systems = file.systems
                base = file.systems
                write()
            }
            settle(doc.version, sentAt: before)
            return true
        } catch {
            guard round == generation else { return false }
            syncProblem = error.localizedDescription
            return false
        }
    }

    /// Sends this device's systems. Returns true when a clash overrode another device's change, false
    /// when it went without one, nil when it failed.
    private func send(_ round: Int, theirs theirVersion: Int) async -> Bool? {
        guard let plugin else { return nil }
        do {
            let before = edits
            let sent = systems
            let json = String(decoding: try JSONEncoder().encode(Shared(systems: sent)), as: UTF8.self)
            let result = try await plugin.saveDoc(kind: "systems", id: "all", json: json, baseVersion: syncedVersion)
            guard round == generation, !Task.isCancelled else { return nil }
            gate.clear()
            switch result {
            case .saved(let version):
                base = sent
                settle(version, sentAt: before, stillDirty: edits != before)
                write()
                return false
            case .conflict(let version, let theirJSON):
                // Merged by id (the plugin's first start makes systems from the activities, which may cross
                // systems made here): what changed here since the last sync wins, deletions stay deleted,
                // and the result is sent again.
                let theirs = (try? JSONDecoder().decode(Shared.self, from: Data(theirJSON.utf8)))?.systems ?? []
                let merged = Self.merge(mine: systems, theirs: theirs, base: base,
                                        edited: Set(edited.keys), deleted: Set(deleted.keys))
                systems = merged.systems
                base = theirs
                syncProblem = nil
                syncedVersion = version
                UserDefaults.standard.set(version, forKey: "systemsSyncedVersion")
                dirty = merged.systems != theirs
                UserDefaults.standard.set(dirty, forKey: "systemsDirty")
                if !dirty { edited = [:]; deleted = [:] }
                write()
                return merged.clashed
            case .kept(let version, let theirJSON, let reason):
                // The plugin's clash rule kept the stored copy (someone of higher rank, or first): theirs
                // replaces this device's, with no merge, since sending a merge again would only be refused.
                let theirs = (try? JSONDecoder().decode(Shared.self, from: Data(theirJSON.utf8)))?.systems ?? systems
                systems = theirs
                base = theirs
                syncedVersion = version
                UserDefaults.standard.set(version, forKey: "systemsSyncedVersion")
                dirty = false
                UserDefaults.standard.set(false, forKey: "systemsDirty")
                edited = [:]; deleted = [:]
                syncProblem = reason
                write()
                return false
            }
        } catch {
            guard round == generation else { return nil }
            if let message = CompanionPlugin.finalRefusal(error) {
                if gate.refused(message, theirs: theirVersion) {
                    gate.clear()
                    settle(0, sentAt: edits)
                    if await fetch(round) { syncProblem = ShareGate.replacedText(message, what: "the A/V systems") }
                } else {
                    syncProblem = ShareGate.refusedText(message, what: "the A/V systems")
                }
            } else {
                syncProblem = error.localizedDescription
            }
            return nil
        }
    }

    /// The shared copy and this device agree up to edit number `sentAt`.
    private func settle(_ version: Int, sentAt: Int, stillDirty: Bool = false) {
        syncedVersion = version
        dirty = stillDirty
        if !gate.isRefused { syncProblem = nil }
        edited = edited.filter { $0.value > sentAt }
        deleted = deleted.filter { $0.value > sentAt }
        guard !demo else { return }
        UserDefaults.standard.set(version, forKey: "systemsSyncedVersion")
        UserDefaults.standard.set(stillDirty, forKey: "systemsDirty")
    }
}
