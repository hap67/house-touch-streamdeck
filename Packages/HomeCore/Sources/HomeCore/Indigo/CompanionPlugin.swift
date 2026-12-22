import Foundation
import Observation

/// The House Touch companion plugin on the Indigo Mac (`Server/Indigo Home.indigoPlugin`).
///
/// The plugin publishes what it holds in the Indigo variable `indigo_home_changes`, which arrives
/// over the normal variable feed, so the app knows the plugin is there (and when anything changed)
/// without asking. Saves and floorplan images go through the plugin's web requests, on the same
/// address and API key as the WebSocket connection (local server or Reflector).
@MainActor
@Observable
public final class CompanionPlugin {
    public nonisolated static let pluginID = "com.5th-imperium.indigohome.server"
    /// House Touch AV, the separate A/V plugin (27 November 2026). The app still talks only to this plugin,
    /// which forwards requests for that plugin's devices to it.
    public nonisolated static let avPluginID = "com.5th-imperium.indigohome.av"

    /// This app's build number, to compare with the plugin's `minimumApp`.
    public nonisolated static let appBuild = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0

    /// When the plugin on the Indigo Mac needs a newer app than this one: the build it needs.
    public var appUpdateNeeded: Int? {
        guard let needed = status?.minimumApp, Self.appBuild > 0, Self.appBuild < needed else { return nil }
        return needed
    }
    public static let changesVariable = "indigo_home_changes"

    public struct Status: Decodable, Equatable {
        public var plugin: String
        public var versions: [String: Int]
        /// Stylized plans by area ID (plugin 0.2 and later).
        public var stylized: [String: StylizedStatus]?
        /// Today's sunrise and sunset at the house (plugin 0.2.7 and later).
        public var sun: SunTimes?
        /// The oldest app build this plugin fully supports (plugin 0.10.2 and later); an older app says to update.
        public var minimumApp: Int?
        /// Schedules whose next run is being skipped: schedule id to that run (plugin 0.11.0 and later,
        /// which always publishes it, so nil means a plugin that can't skip).
        public var skips: [Int: Date]?
        /// Schedules' "not before / not after" windows, read by the plugin from Indigo's database (Indigo's
        /// feed leaves them out): schedule id to the window. Only schedules that have one are listed.
        public var scheduleWindows: [Int: ScheduleWindow]?
        /// The plugin's modules and the household's choices (`PluginModules.swift`); nil for an older plugin,
        /// when everything counts as on.
        public var modules: PluginModulesStatus?

        private enum CodingKeys: String, CodingKey {
            case plugin, versions, stylized, sun, minimumApp, skips, scheduleWindows, modules
        }

        /// Only `plugin` must be there. Everything else is read leniently, one entry at a time, so one odd
        /// field (a version written as text, a half-written stylized entry) can't make the whole status
        /// unreadable and the plugin seem to be missing (16 November 2026).
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            plugin = try c.decode(String.self, forKey: .plugin)
            let rawVersions = (try? c.decode([String: JSONValue].self, forKey: .versions)) ?? [:]
            versions = rawVersions.compactMapValues(\.int)
            if let rawStylized = try? c.decode([String: JSONValue].self, forKey: .stylized) {
                stylized = rawStylized.compactMapValues { value in
                    guard let state = value["state"]?.string else { return nil }
                    return StylizedStatus(state: state, message: value["message"]?.string ?? "")
                }
            } else {
                stylized = nil
            }
            sun = try? c.decodeIfPresent(SunTimes.self, forKey: .sun)
            minimumApp = try? c.decodeIfPresent(Int.self, forKey: .minimumApp)
            if let rawSkips = try? c.decode([String: JSONValue].self, forKey: .skips) {
                var found: [Int: Date] = [:]
                for (key, value) in rawSkips {
                    if let id = Int(key), let seconds = value.double { found[id] = Date(timeIntervalSince1970: seconds) }
                }
                skips = found
            } else {
                skips = nil
            }
            if let rawWindows = try? c.decode([String: JSONValue].self, forKey: .scheduleWindows) {
                var found: [Int: ScheduleWindow] = [:]
                for (key, value) in rawWindows {
                    let window = ScheduleWindow(notBefore: value["notBefore"]?.int, notAfter: value["notAfter"]?.int)
                    if let id = Int(key), !window.isEmpty { found[id] = window }
                }
                scheduleWindows = found
            } else {
                scheduleWindows = nil
            }
            if let rawModules = try? c.decode(JSONValue.self, forKey: .modules),
               case .object(let rawStates)? = rawModules["states"] {
                modules = PluginModulesStatus(chosen: rawModules["chosen"]?.bool ?? true,
                                              states: rawStates.compactMapValues(\.string))
            } else {
                modules = nil
            }
        }
    }

    /// Sunrise and sunset as Indigo works them out for the house's location.
    public struct SunTimes: Decodable, Equatable {
        public var date: String
        public var sunrise: Double
        public var sunset: Double

        /// How dark it is outside, 0 (day) to 1 (night). It brightens from 30 minutes before sunrise to
        /// 30 minutes after, and darkens over the hour before sunset.
        public func darkness(at now: Date) -> Double {
            // Use today's times even if these are from an earlier day (sunrise moves only minutes a day).
            let calendar = Calendar.current
            let rise = Date(timeIntervalSince1970: sunrise), set = Date(timeIntervalSince1970: sunset)
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: rise),
                                               to: calendar.startOfDay(for: now)).day ?? 0
            let shift = TimeInterval(days) * 86_400
            let t = now.timeIntervalSince1970
            let dawnStart = rise.timeIntervalSince1970 + shift - 30 * 60, dawnEnd = dawnStart + 60 * 60
            let duskEnd = set.timeIntervalSince1970 + shift, duskStart = duskEnd - 60 * 60
            func ease(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }
            if t <= dawnStart || t >= duskEnd { return 1 }
            if t < dawnEnd { return 1 - ease((t - dawnStart) / (dawnEnd - dawnStart)) }
            if t > duskStart { return ease((t - duskStart) / (duskEnd - duskStart)) }
            return 0
        }

        public init(date: String, sunrise: Double, sunset: Double) {
            self.date = date
            self.sunrise = sunrise
            self.sunset = sunset
        }
    }

    /// Where an area's stylized plan is up to on the Indigo Mac.
    public struct StylizedStatus: Decodable, Equatable {
        /// "ready", "queued", "settingUp", "running" or "failed".
        public var state: String
        public var message: String

        public var isWorking: Bool { ["queued", "settingUp", "running"].contains(state) }
        public var isFailed: Bool { state == "failed" }

        public init(state: String, message: String) {
            self.state = state
            self.message = message
        }
    }

    public struct ImageInfo: Decodable, Identifiable, Hashable {
        public let name: String
        public let size: Int
        public let modified: Int
        public let sha1: String
        public var id: String { name }

        public init(name: String, size: Int, modified: Int, sha1: String) {

            self.name = name

            self.size = size

            self.modified = modified

            self.sha1 = sha1

        }

    }

    public enum SaveResult {
        case saved(version: Int)
        /// Someone else saved since our base version: their version and JSON.
        case conflict(version: Int, json: String)
        /// The plugin's clash rule decided (plugin 0.16.0, `clash_rules.py`: the Owner and admins first, between
        /// equals the first to answer): the stored copy is kept, and Keep Mine wouldn't be taken either. Take
        /// theirs and show `reason`.
        case kept(version: Int, json: String, reason: String)

        /// The reply to a save, from the plugin's answer.
        static func from(saved: Bool, version: Int, json: String?, decided: Bool?, reason: String?) -> SaveResult {
            if saved { return .saved(version: version) }
            if decided == true {
                return .kept(version: version, json: json ?? "",
                             reason: reason ?? "Someone else changed this at the same time, and their change is kept.")
            }
            return .conflict(version: version, json: json ?? "")
        }
    }

    public enum PluginError: LocalizedError {
        case notConnected
        case server(String)
        /// Indigo answered that the plugin isn't installed (501) or is turned off (503): nothing was done.
        case unavailable(String)
        /// The plugin itself turned the request down with a 4xx other than 409 (not allowed, a PIN needed,
        /// an app too old, too large): sending the same thing again gets the same answer.
        case refused(status: Int, message: String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: return "Not connected to Indigo."
            case .server(let message), .unavailable(let message), .refused(_, let message): return message
            }
        }
    }

    /// The plugin's own words when it refused a request for good (`PluginError.refused`), else nil: a
    /// transport failure, a timeout or a server error, which are worth trying again by themselves (round-2
    /// review, correctness M3).
    public static func finalRefusal(_ error: Error) -> String? {
        if case .refused(_, let message)? = error as? PluginError { return message }
        return nil
    }

    /// True when a request certainly never reached a running plugin (no connection to Indigo, the plugin
    /// not installed or turned off), so doing the job another way can't do it twice. A timeout, or an
    /// error the plugin itself answered, is not: the plugin may have acted, or chose not to (review, 18
    /// November 2026: a failed shade group call also sent every shade directly, and a failed plan save
    /// wrote the shared variable over everyone).
    public static func neverReached(_ error: Error) -> Bool {
        if let error = error as? PluginError {
            switch error {
            case .notConnected, .unavailable: return true
            case .server, .refused: return false
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet,
                 .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
                 .appTransportSecurityRequiresSecureConnection, .badURL, .unsupportedURL:
                return true
            default:
                return false
            }
        }
        return false
    }

    public let indigo: IndigoStore

    public init(indigo: IndigoStore) {
        self.indigo = indigo
    }

    /// What the plugin last published; nil when it isn't installed (or not heard from yet).
    public var status: Status? { indigo.publishedStatus }

    public var isAvailable: Bool { status != nil }

    /// The stored version of a layout (`floorplan_layout`, `floorplan_user_…`); 0 if never saved.
    public func version(of layer: String) -> Int {
        status?.versions[layer] ?? 0
    }

    /// Changes whenever a floorplan image is added, replaced or removed on the Indigo Mac.
    public var imagesVersion: Int {
        status?.versions["images"] ?? 0
    }

    // MARK: - Stylized plans

    /// Changes whenever the area's stylized plan is remade; 0 if it has never been made.
    public func stylizedVersion(_ areaID: UUID) -> Int {
        status?.versions["stylized." + areaID.uuidString] ?? 0
    }

    public func stylizedStatus(_ areaID: UUID) -> StylizedStatus? {
        status?.stylized?[areaID.uuidString]
    }

    /// The plan's manifest (sizes, file names, lights) and the version it belongs to.
    public func stylizedManifest(_ areaID: UUID) async throws -> (version: Int, manifest: StylizedManifest?) {
        let (data, status) = try await request("stylized", query: ["area": areaID.uuidString])
        try check(data, status)
        struct Reply: Decodable {
            public let version: Int
            public let manifest: StylizedManifest?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return (reply.version, reply.manifest)
    }

    public func stylizedFile(_ areaID: UUID, name: String, signature: String?) async throws -> Data {
        var query = ["area": areaID.uuidString, "name": name]
        if let signature { query["signature"] = signature }
        let (data, status) = try await request("stylized_file", query: query)
        try check(data, status)
        return data
    }

    /// Asks the Indigo Mac to make the area's stylized plan again now.
    public func remakeStylized(_ areaID: UUID) async throws {
        let (data, status) = try await request("stylize", body: ["area": areaID.uuidString])
        try check(data, status)
    }

    // MARK: - Layouts

    public func saveLayout(name: String, json: String, baseVersion: Int, force: Bool = false) async throws -> SaveResult {
        let (data, status) = try await request("layout_save", body: [
            "name": name, "json": json, "baseVersion": baseVersion, "force": force,
        ])
        try check(data, status, allowed: [200, 409])
        struct Reply: Decodable {
            public let saved: Bool
            public let version: Int
            public let json: String?
            public let decided: Bool?
            public let reason: String?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return .from(saved: reply.saved, version: reply.version, json: reply.json, decided: reply.decided, reason: reply.reason)
    }

    // MARK: - Floorplan images

    public func images() async throws -> [ImageInfo] {
        let (data, status) = try await request("images")
        try check(data, status)
        struct Reply: Decodable { let images: [ImageInfo] }
        return try JSONDecoder().decode(Reply.self, from: data).images
    }

    public func imageData(_ name: String) async throws -> Data {
        let (data, status) = try await request("image", query: ["name": name])
        try check(data, status)
        return data
    }

    public func uploadImage(name: String, data: Data) async throws {
        let (reply, status) = try await request("image_save", body: ["name": name, "data": data.base64EncodedString()])
        try check(reply, status)
    }

    public func deleteImage(_ name: String) async throws {
        let (reply, status) = try await request("image_delete", body: ["name": name])
        try check(reply, status)
    }

    // MARK: - Shade groups

    /// Sends every shade in a group to one height. The plugin records the height in the group's own
    /// Indigo variable, so Shade Keeper can check the shades got there.
    /// Returns false when the plugin sent nothing because the same group was just sent to the same
    /// height (its `repeat` reply), so the app doesn't wait for answers to a command never sent.
    @discardableResult
    public func setShadeGroup(name: String, shades: [Int], level: Int) async throws -> Bool {
        let (data, status) = try await request("shade_group", body: ["name": name, "shades": shades, "level": level])
        try check(data, status)
        struct Reply: Decodable { let `repeat`: Bool? }
        return !((try? JSONDecoder().decode(Reply.self, from: data))?.repeat ?? false)
    }

    /// Which values of each shade variable have a trigger in Indigo, and the shades each moves.
    public struct ShadeVariables: Decodable {
        /// {variable: {value: [device ids]}}
        public let variables: [String: [String: [Int]]]
        /// {all-shades variable: {value: {room variable: value}}}
        public let rooms: [String: [String: [String: String]]]?

        public init(variables: [String: [String: [Int]]], rooms: [String: [String: [String: String]]]?) {
            self.variables = variables
            self.rooms = rooms
        }
    }

    /// Added 16 November 2026 (after plugin 0.9.4); an older plugin answers with an error.
    public func shadeVariables() async throws -> ShadeVariables {
        let (data, status) = try await request("shade_variables")
        try check(data, status)
        return try JSONDecoder().decode(ShadeVariables.self, from: data)
    }

    // MARK: - Sensor history (graph widgets)

    /// One reading's history over a span, oldest first; long spans arrive already averaged down.
    public struct History: Decodable {
        public struct Point: Decodable {
            public let time: Double
            public let value: Double

            public init(time: Double, value: Double) {
                self.time = time
                self.value = value
            }

            public init(from decoder: Decoder) throws {
                var pair = try decoder.unkeyedContainer()
                time = try pair.decode(Double.self)
                value = try pair.decode(Double.self)
            }
        }
        public let start: Double
        public let end: Double
        public let points: [Point]
        /// When the first reading still kept was taken (epoch seconds); nil when nothing has been recorded
        /// yet, or from a plugin older than 0.14.3, which doesn't say.
        public let since: Double?

        private enum CodingKeys: String, CodingKey { case start, end, points, since }

        public init(start: Double, end: Double, points: [Point], since: Double? = nil) {
            self.start = start
            self.end = end
            self.points = points
            self.since = since
        }

        /// Decodes a `history` reply. JSON5 lets a stray NaN or Infinity (as Python writes them) through to be
        /// dropped, instead of making the whole history unreadable.
        public static func decode(_ data: Data) throws -> History {
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            return try decoder.decode(History.self, from: data)
        }
    }

    /// One reading's history. The main reading asks as older builds did (no `reading`), so any plugin
    /// answers it; the other readings need plugin 0.14.3 or later (`recordsAllReadings`): an older one
    /// ignores `reading` and would answer with the main reading's history.
    public func history(device: Int, hours: Int, reading: HistoryReading = .main) async throws -> History {
        var query = ["device": String(device), "hours": String(hours)]
        if reading != .main { query["reading"] = reading.rawValue }
        let (data, status) = try await request("history", query: query)
        try check(data, status)
        return try History.decode(data)
    }

    // MARK: - Action groups' devices (plugin 0.15.1 and later)

    /// The devices each action group works (by action group id), read by the plugin from Indigo's
    /// database: directly, or through a variable's triggers. Empty until asked, or with an older plugin.
    public private(set) var actionGroupDevices: [Int: [Int]] = [:]
    @ObservationIgnored private var actionGroupDevicesAsked: Date?

    /// The plugin has answered, so a group that isn't in `actionGroupDevices` works no devices it knows of.
    public private(set) var actionGroupDevicesRead = false

    /// Asks the plugin again at most every 5 minutes (it re-reads the database only when it changed), or after
    /// `retry` seconds while it has never answered.
    public func refreshActionGroupDevices(retry: Double = 300) async {
        guard isAvailable else { return }
        if let asked = actionGroupDevicesAsked, Date().timeIntervalSince(asked) < (actionGroupDevicesRead ? 300 : retry) { return }
        actionGroupDevicesAsked = Date()
        struct Reply: Decodable { let groups: [String: [Int]] }
        guard let (data, status) = try? await request("action_group_devices"), status == 200,
              let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return }
        actionGroupDevices = Self.actionGroupDeviceMap(reply.groups)
        actionGroupDevicesRead = true
    }

    /// The next `refreshActionGroupDevices` asks, however short ago the last one was: an action group changed.
    public func askAgainForActionGroupDevices() { actionGroupDevicesAsked = nil }

    /// For another house: nothing is known about it yet.
    public func forgetActionGroupDevices() {
        actionGroupDevices = [:]
        actionGroupDevicesRead = false
        actionGroupDevicesAsked = nil
    }

    /// The reply's map by action group id. Two keys that read as one number ("1" and "01") keep one of
    /// them instead of trapping.
    nonisolated static func actionGroupDeviceMap(_ groups: [String: [Int]]) -> [Int: [Int]] {
        Dictionary(groups.compactMap { key, value in Int(key).map { ($0, value) } }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - House Touch alerts (plugin 0.9.9 and later)

    /// Moves whenever an alert is sent, changed, acknowledged or cleared; nil when the plugin has never
    /// had one (or is older than 0.9.9, which has no `alerts` request to ask).
    public var alertsVersion: Int? { status?.versions["alerts"] }

    /// The alerts Indigo's triggers have raised and not yet cleared, critical first.
    public func alerts() async throws -> [IndigoAlert] {
        let (data, status) = try await request("alerts")
        try check(data, status)
        return try IndigoAlert.decodeList(data)
    }

    /// Quiets a critical alert on every device; it stays listed, marked acknowledged, until Indigo clears it.
    /// Returns the alerts as they now stand.
    public func acknowledgeAlert(key: String, by: String) async throws -> [IndigoAlert] {
        let (data, status) = try await request("alert_ack", body: ["key": key, "by": by])
        try check(data, status)
        return try IndigoAlert.decodeList(data)
    }

    // MARK: - Schedules

    /// Skips a schedule's next run (`skip` true) or undoes that (false). Indigo has no such command: the
    /// plugin turns the schedule off and back on once the run has passed (plugin 0.11.0 and later).
    public func skipSchedule(_ id: Int, skip: Bool) async throws {
        let (data, status) = try await request("schedule_skip", body: ["schedule": id, "skip": skip])
        try check(data, status)
    }

    // MARK: - Z-Wave inclusion and exclusion (zwave_plugin.py)

    /// A Z-Wave device that appeared in Indigo during inclusion.
    public struct ZWaveFound: Decodable, Equatable, Identifiable {
        public let id: Int
        public let name: String
        public let node: Int?

        public init(id: Int, name: String, node: Int?) {
            self.id = id
            self.name = name
            self.node = node
        }
    }

    /// How a window ended: `outcome` is "found", "timeout", "stopped" or "failed".
    public struct ZWaveResult: Decodable, Equatable {
        public let session: Int
        public let mode: String
        public let secure: Bool
        public let outcome: String
        public let devices: [ZWaveFound]
        /// Node numbers that joined (inclusion) or left (exclusion) the network, from Indigo's event log.
        public let nodes: [Int]
        /// Nodes with no Indigo device that talked during an inclusion window. Not a result: an old node
        /// never synced talks the same way, so these never end the window (plugin round 2). Missing from
        /// older plugins.
        public let heard: [Int]?
        /// Indigo's own Z-Wave log lines from the window.
        public let log: [String]
        /// A node joined but Indigo has made no device for it: Define and Sync on the Indigo Mac.
        public let needsSync: Bool
        public let problem: String?
        public let by: String?

        public init(session: Int, mode: String, secure: Bool, outcome: String, devices: [ZWaveFound], nodes: [Int], heard: [Int]? = nil, log: [String], needsSync: Bool, problem: String?, by: String?) {
            self.heard = heard
            self.session = session
            self.mode = mode
            self.secure = secure
            self.outcome = outcome
            self.devices = devices
            self.nodes = nodes
            self.log = log
            self.needsSync = needsSync
            self.problem = problem
            self.by = by
        }
    }

    public struct ZWaveStatus: Decodable, Equatable {
        public let enabled: Bool
        /// "idle", "include" or "exclude".
        public let mode: String
        public let secure: Bool
        public let secondsLeft: Int
        public let session: Int?
        public let window: Int?
        public let by: String?
        public let devices: [ZWaveFound]?
        public let nodes: [Int]?
        /// Nodes with no Indigo device heard so far in this inclusion window (see `ZWaveResult.heard`).
        public let heard: [Int]?
        public let last: ZWaveResult?
        /// Why Z-Wave from the app isn't available, when the plugin can say (e.g. "needs Indigo 2025.2 or later").
        public let reason: String?

        public init(enabled: Bool, mode: String, secure: Bool, secondsLeft: Int, session: Int?, window: Int?, by: String?, devices: [ZWaveFound]?, nodes: [Int]?, heard: [Int]? = nil, last: ZWaveResult?, reason: String? = nil) {

            self.heard = heard

            self.reason = reason

            self.enabled = enabled

            self.mode = mode

            self.secure = secure

            self.secondsLeft = secondsLeft

            self.session = session

            self.window = window

            self.by = by

            self.devices = devices

            self.nodes = nodes

            self.last = last

        }

    }

    /// Whether Z-Wave is enabled in Indigo, what is open now and the last result. Needs no admin.
    public func zwaveStatus() async throws -> ZWaveStatus {
        let (data, status) = try await request("zwave_status")
        try check(data, status)
        return try JSONDecoder().decode(ZWaveStatus.self, from: data)
    }

    /// Opens inclusion (`secure`: Indigo’s encrypted inclusion) for `minutes` (1, 3, 5 or 10). Admin only.
    public func zwaveInclude(secure: Bool, minutes: Int, token: String) async throws -> ZWaveStatus {
        let (data, status) = try await request("zwave_include", body: ["secure": secure, "minutes": minutes, "token": token])
        try check(data, status)
        return try JSONDecoder().decode(ZWaveStatus.self, from: data)
    }

    /// Opens exclusion for `minutes` (1, 3, 5 or 10). Admin only.
    public func zwaveExclude(minutes: Int, token: String) async throws -> ZWaveStatus {
        let (data, status) = try await request("zwave_exclude", body: ["minutes": minutes, "token": token])
        try check(data, status)
        return try JSONDecoder().decode(ZWaveStatus.self, from: data)
    }

    /// Ends inclusion or exclusion now. Admin only.
    public func zwaveStop(token: String) async throws -> ZWaveStatus {
        let (data, status) = try await request("zwave_stop", body: ["token": token])
        try check(data, status)
        return try JSONDecoder().decode(ZWaveStatus.self, from: data)
    }

    // MARK: - Documents (grid screens, IR code sets)

    public struct DocInfo: Decodable, Identifiable, Hashable {
        public let id: String
        public let version: Int

        public init(id: String, version: Int) {

            self.id = id

            self.version = version

        }

    }

    public func docs(kind: String) async throws -> [DocInfo] {
        let (data, status) = try await request("doc_list", query: ["kind": kind])
        try check(data, status)
        struct Reply: Decodable { let docs: [DocInfo] }
        return try JSONDecoder().decode(Reply.self, from: data).docs
    }

    /// A stored document's version and text ("" when it doesn't exist or was deleted).
    public func doc(kind: String, id: String) async throws -> (version: Int, json: String) {
        let (data, status) = try await request("doc", query: ["kind": kind, "id": id])
        try check(data, status)
        struct Reply: Decodable { let version: Int; let json: String }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return (reply.version, reply.json)
    }

    public func saveDoc(kind: String, id: String, json: String, baseVersion: Int, force: Bool = false) async throws -> SaveResult {
        let (data, status) = try await request("doc_save", body: [
            "kind": kind, "id": id, "json": json, "baseVersion": baseVersion, "force": force,
        ])
        try check(data, status, allowed: [200, 409])
        struct Reply: Decodable { let saved: Bool; let version: Int; let json: String?; let decided: Bool?; let reason: String? }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return .from(saved: reply.saved, version: reply.version, json: reply.json, decided: reply.decided, reason: reply.reason)
    }

    public func deleteDoc(kind: String, id: String) async throws {
        let (data, status) = try await request("doc_delete", body: ["kind": kind, "id": id, "force": true])
        try check(data, status)
    }

    // MARK: - AV

    /// Asks the plugin to carry out an AV command ("volume", "mute", "input", "power", "send").
    public func avCommand(device: Int, _ command: String, value: Any? = nil) async throws {
        var body: [String: Any] = ["device": device, "command": command]
        if let value { body["value"] = value }
        let (data, status) = try await request("av_command", body: body)
        try check(data, status)
    }

    /// Has the plugin run one of the activities it holds.
    public func activityRun(id: String) async throws {
        let (data, status) = try await request("activity_run", body: ["id": id])
        try check(data, status)
    }

    /// Has the plugin make a new AV device in Indigo ("tv", "receiver" or "irDevice"); returns its name.
    public func avAdd(type: String, name: String, settings: [String: Any]) async throws -> String {
        let (data, status) = try await request("av_add", body: ["type": type, "name": name, "settings": settings])
        try check(data, status)
        struct Reply: Decodable { let name: String }
        return try JSONDecoder().decode(Reply.self, from: data).name
    }

    /// One of the plugin's A/V devices' settings, as text: address, hardware address, volume cap...
    public func avSettings(device: Int) async throws -> [String: String] {
        let (data, status) = try await request("av_settings", query: ["device": String(device)])
        try check(data, status)
        struct Reply: Decodable { let settings: [String: String] }
        return try JSONDecoder().decode(Reply.self, from: data).settings
    }

    /// Changes them; the plugin checks them as for a new device and Indigo restarts the device.
    public func saveAVSettings(device: Int, _ settings: [String: String]) async throws -> [String: String] {
        let (data, status) = try await request("av_settings_save", body: ["device": device, "settings": settings])
        try check(data, status)
        struct Reply: Decodable { let settings: [String: String] }
        return try JSONDecoder().decode(Reply.self, from: data).settings
    }

    public struct AppleTVFound: Decodable, Identifiable, Hashable {
        public let name: String
        public let address: String
        public let model: String
        public let software: String
        public let paired: Bool
        public var id: String { address }

        public init(name: String, address: String, model: String, software: String, paired: Bool) {

            self.name = name

            self.address = address

            self.model = model

            self.software = software

            self.paired = paired

        }

    }

    /// The Apple TVs the Indigo Mac can see on the network. The plugin searches on its own thread (up to
    /// about 25 seconds): this starts the search, then asks every second.
    public func appleTVs() async throws -> [AppleTVFound] {
        let data = try await startThenPoll(limit: 40,
                                           start: { try await self.request("atv_scan", query: ["action": "start"]) },
                                           poll: { try await self.request("atv_scan", query: ["action": "poll"]) })
        struct Reply: Decodable { let devices: [AppleTVFound] }
        return try JSONDecoder().decode(Reply.self, from: data).devices
    }

    /// Pairing with an Apple TV: "begin" makes it show a PIN, "finish" sends the PIN, "cancel" gives up.
    /// Begin and finish run on the plugin's own thread (up to 30 and 40 seconds): this starts the step,
    /// then asks every second.
    public func appleTVPair(address: String, step: String, pin: String = "", protocolName: String = "companion") async throws {
        var body: [String: Any] = ["address": address, "step": step, "pin": pin, "protocol": protocolName,
                                   "action": "start"]
        if step == "cancel" {
            let (data, status) = try await request("atv_pair", body: body)
            try check(data, status)
            return
        }
        let started = body
        body["action"] = "poll"
        let polled = body
        _ = try await startThenPoll(limit: 50,
                                    start: { try await self.request("atv_pair", body: started) },
                                    poll: { try await self.request("atv_pair", body: polled) })
    }

    /// What the plugin says about work it runs on its own thread.
    private struct JobProgress: Decodable {
        /// "running", "done", "failed" or "idle"; missing from a plugin that answered at once.
        let state: String?
    }

    /// Starts work the plugin runs on its own thread, then asks about it every second for at most `limit`
    /// seconds. Returns the final answer ("state": "done" and the work's fields). A failure comes back as
    /// an HTTP error with the plugin's words, which `check` throws. An older plugin that did the work
    /// before answering (no "state") is taken as done.
    private func startThenPoll(limit: Int, start: () async throws -> (Data, Int),
                               poll: () async throws -> (Data, Int)) async throws -> Data {
        let (started, startStatus) = try await start()
        try check(started, startStatus)
        guard let first = try? JSONDecoder().decode(JobProgress.self, from: started), first.state == "running" else {
            return started
        }
        for _ in 0..<limit {
            try await Task.sleep(for: .seconds(1))
            let (data, status) = try await poll()
            try check(data, status)
            switch try JSONDecoder().decode(JobProgress.self, from: data).state {
            case "done": return data
            case "running": continue
            default: throw JobError.lost
            }
        }
        throw JobError.tooLong
    }

    public enum JobError: LocalizedError {
        case tooLong, lost
        public var errorDescription: String? {
            switch self {
            case .tooLong: return "The Indigo Mac didn\u{2019}t finish in time. Try again."
            case .lost: return "The Indigo Mac lost track of it (it may have restarted). Try again."
            }
        }
    }

    public struct ItachUnit: Decodable, Identifiable, Hashable {
        public let id: String
        public let model: String
        public let address: String
        public let configURL: String
        public let firmware: String
        /// "ir", "serial" or "relay".
        public let kind: String

        public init(id: String, model: String, address: String, configURL: String, firmware: String, kind: String) {

            self.id = id

            self.model = model

            self.address = address

            self.configURL = configURL

            self.firmware = firmware

            self.kind = kind

        }

    }

    /// The iTach units the Indigo Mac has heard on the network, and why it can't listen (if it can't).
    public func itachUnits() async throws -> (units: [ItachUnit], problem: String) {
        let (data, status) = try await request("itach_find")
        try check(data, status)
        struct Reply: Decodable { let units: [ItachUnit]; let problem: String }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return (reply.units, reply.problem)
    }

    public struct LearnState: Decodable, Equatable {
        public let learning: Bool
        public let codes: [String]
        public let connected: Bool

        public init(learning: Bool, codes: [String], connected: Bool) {

            self.learning = learning

            self.codes = codes

            self.connected = connected

        }

    }

    /// action: "start", "poll" or "stop".
    public func irLearn(address: String, action: String) async throws -> LearnState {
        let (data, status) = try await request("ir_learn", body: ["address": address, "action": action])
        try check(data, status)
        return try JSONDecoder().decode(LearnState.self, from: data)
    }

    public func irTest(address: String, connector: Int, code: String) async throws {
        let (data, status) = try await request("ir_test", body: ["address": address, "connector": connector, "code": code])
        try check(data, status)
    }

    // MARK: - Requests

    /// Uses `IndigoTrust`, so the local server's own certificate is accepted (only for the local host).
    private static let session = IndigoTrust.makeSession()

    /// Who is asking, for the changes the plugin checks against Profile permissions (People-API.md,
    /// "Permissions on the Indigo Mac"): {"device", "profile"?, "proof"?, "token"?}. Set by the `ProfileStore`.
    @ObservationIgnored public var requester: (() -> [String: Any])?

    /// The web requests that change something the household shares, which the plugin may refuse by Profile
    /// permission. Each carries `requester`, so a plugin that checks knows this build can say who is asking
    /// (without it the plugin tells an app to update).
    public nonisolated static let checkedActions: Set<String> = [
        "layout_save", "doc_save", "doc_delete", "image_save", "image_delete", "stylize", "shade_group",
        "schedule_skip", "av_command", "activity_run", "system_volume", "ir_power", "ir_believe", "av_add",
        "av_settings_save", "atv_pair", "tv_wake_test", "ir_learn", "ir_test", "tag_devices",
        "keeper_preview", "notify_save", "notify_test", "plan_find",
    ]

    /// For tests: answers instead of the plugin on the Indigo Mac.
    @ObservationIgnored var answerForTests: ((String) async throws -> (Data, Int))?

    public func request(_ action: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> (Data, Int) {
        if let answerForTests { return try await answerForTests(action) }
        guard let base = indigo.webBase else { throw PluginError.notConnected }
        var body = body
        if body != nil, Self.checkedActions.contains(action) {
            body?["requester"] = requester?() ?? [:]
        }
        // The key (and the requester's proofs and tokens in the body) go only to where the key is bound
        // (round 4): checked against the real host of the URL built here.
        guard var request = Self.authorizedRequest(base: base, action: action, query: query,
                                                   grant: indigo.settings.keyGrant) else { throw PluginError.notConnected }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await Self.session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Builds a POST request now, with the address and key as they are at this moment, and sends it without
    /// waiting for the answer. For the admin session's end (`admin_lock`), which Reset This Device's
    /// Connection must send before the key is erased: started as a task, the request was only built after
    /// the reset and went without the key (round 5, security L4).
    public func sendNow(_ action: String, body: [String: Any]) {
        guard let request = prepare(action, body: body) else { return }
        Task { _ = try? await Self.session.data(for: request) }
    }

    /// A POST request built now, with the address and key as they are at this moment, or nil when there is
    /// nowhere to send it (or the key doesn't belong there).
    public func prepare(_ action: String, body: [String: Any]) -> URLRequest? {
        guard let base = indigo.webBase,
              var request = Self.authorizedRequest(base: base, action: action, query: [:], grant: indigo.settings.keyGrant),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        return request
    }

    /// Sends a request built by `prepare` and waits for its answer, or `timeout` seconds at most (round 6,
    /// correctness L1: Reset waits for `admin_lock` before erasing what the request needs).
    public static func send(_ request: URLRequest, timeout: Double) async {
        let session = Self.session
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = try? await session.data(for: request) }
            group.addTask { try? await Task.sleep(for: .seconds(timeout)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// A plugin request carrying the API key, or nil when the key doesn't belong to the base address's
    /// real host (round 4).
    nonisolated static func authorizedRequest(base: URL, action: String, query: [String: String],
                                              grant: APIKeyGrant?) -> URLRequest? {
        var url = base.appending(path: "message/\(pluginID)/\(action)/")
        if !query.isEmpty {
            url.append(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        var request = URLRequest(url: url, timeoutInterval: 60)
        guard let grant, grant.authorize(&request) else { return nil }
        return request
    }

    public func check(_ data: Data, _ status: Int, allowed: Set<Int> = [200]) throws {
        guard !allowed.contains(status) else { return }
        let given = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        switch status {
        case 501: throw PluginError.unavailable(given ?? "The House Touch plugin isn\u{2019}t installed on the Indigo Mac.")
        case 503: throw PluginError.unavailable(given ?? "The House Touch plugin is turned off in Indigo.")
        default: break
        }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = object["error"] as? String {
            // The plugin's own refusal (it sent its reason): final. Indigo's own 401/403 for the API key
            // carry no such reason and stay `.server`.
            if (400..<500).contains(status), status != 409 { throw PluginError.refused(status: status, message: message) }
            throw PluginError.server(message)
        }
        switch status {
        case 401, 403: throw PluginError.server("Indigo refused the API key.")
        case 501: throw PluginError.server("The House Touch plugin isn\u{2019}t installed on the Indigo Mac.")
        case 503: throw PluginError.server("The House Touch plugin is turned off in Indigo.")
        default: throw PluginError.server("Indigo answered with an error (HTTP \(status)).")
        }
    }
}

extension CompanionPlugin.History {
    /// Readings that aren't two finite numbers (NaN, infinity, text) are left out rather than allowed to
    /// sink the whole line; a graph's scale can't be worked out from them anyway (16 November 2026).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode([JSONValue].self, forKey: .points)
        let points = raw.compactMap { item -> Point? in
            guard case .array(let pair) = item, pair.count >= 2,
                  let time = pair[0].double, let value = pair[1].double else { return nil }
            return Point(time: time, value: value)
        }
        // `since` from plugin 0.14.3 on; missing, null or not a number: not known.
        let since = (try? c.decodeIfPresent(JSONValue.self, forKey: .since))??.double
        self.init(start: (try? c.decode(Double.self, forKey: .start)) ?? points.first?.time ?? 0,
                  end: (try? c.decode(Double.self, forKey: .end)) ?? points.last?.time ?? 0,
                  points: points, since: since.flatMap { $0.isFinite ? $0 : nil })
    }
}
