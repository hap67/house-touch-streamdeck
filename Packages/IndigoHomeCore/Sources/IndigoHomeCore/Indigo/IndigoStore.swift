import Foundation
import Observation

public enum IndigoRoute: String {
    case local = "Local"
    /// The person's own second address (issue #109): a VPN or their own domain. Never "at home".
    case vpn = "VPN"
    case reflector = "Reflector"
}

/// Live mirror of the Indigo server: devices, variables and action groups,
/// kept current over three WebSocket feeds.
@MainActor
@Observable
public final class IndigoStore {
    public enum ConnectionState: Equatable {
        case idle
        case connecting
        case connected(IndigoRoute)
        case offline(String)
    }

    public enum Feed: String, CaseIterable {
        case device = "device-feed"
        case variable = "variable-feed"
        case action = "action-feed"
        case log = "log-feed"
        case schedule = "schedule-feed"
        case trigger = "trigger-feed"
    }

    /// The most log lines kept in memory.
    public static let logLimit = 500

    public private(set) var devices: [Int: IndigoDevice] = [:] {
        didSet { powerPlugCache = nil; folderCache = nil; avDeviceCache = nil }
    }
    /// The smart plugs A/V equipment reads its power from, worked out once per change of `devices`
    /// (`powerPlugIDs`): it used to scan and sort every device for every device shown (review, 18 November 2026).
    @ObservationIgnored var powerPlugCache: Set<Int>?
    /// Counts how often `powerPlugIDs` scanned the devices, for tests.
    @ObservationIgnored public internal(set) var powerPlugScans = 0

    /// The A/V equipment by name (`avDevices`), worked out once per change of `devices` in the same way.
    @ObservationIgnored var avDeviceCache: [AVDevice]?
    /// Every device folder with its devices (`RoomList.folders`), worked out once per change of `devices` or the folders:
    /// the sidebar and each folder widget asked for it several times for every change of any device, which was most of
    /// what a dashboard cost in a house with 205 devices (19 December 2026).
    @ObservationIgnored var folderCache: [Room]?
    /// Counts how often the folders were worked out, for tests.
    @ObservationIgnored public internal(set) var folderScans = 0

    /// What the plugin last published (`CompanionPlugin.status`), read again only when the variable's text changes: it is
    /// asked many times for every row a list draws.
    @ObservationIgnored private var readStatus: (text: String, status: CompanionPlugin.Status?)?
    var publishedStatus: CompanionPlugin.Status? {
        guard let text = variable(named: CompanionPlugin.changesVariable)?.value, !text.isEmpty else { return nil }
        if let read = readStatus, read.text == text { return read.status }
        let status = try? JSONDecoder().decode(CompanionPlugin.Status.self, from: Data(text.utf8))
        readStatus = (text, status)
        return status
    }

    /// A device's alias changed: say the devices changed, so everything showing a name is redrawn.
    public func namesChanged() {
        let same = devices
        devices = same
    }
    public private(set) var variables: [Int: IndigoVariable] = [:]
    /// When Indigo last sent the whole variable list: the welcome's All Set waits for one newer than its
    /// Connect, so it never counts what an earlier connection left (round 5, correctness L7).
    public private(set) var variablesRefreshedAt: Date?
    /// Counts the connections, and which of them last brought the whole variable list.
    private var connectionRound = 0
    private var variablesRound = 0
    /// The connection whose whole variable list has been read: what a variable says is what Indigo holds now, not
    /// what was left from the connection before. Nil until then. A different number after each reconnection.
    public var freshRound: Int? { isConnected && variablesRound == connectionRound ? connectionRound : nil }
    public private(set) var actionGroups: [Int: IndigoActionGroup] = [:]
    public private(set) var deviceFolders: [Int: String] = [:] {
        didSet { folderCache = nil }
    }
    public private(set) var variableFolders: [Int: String] = [:]
    public private(set) var actionFolders: [Int: String] = [:]
    /// Indigo's schedules, from the schedule feed (an extra, like the log: empty if that feed fails).
    public private(set) var schedules: [Int: IndigoSchedule] = [:]
    public private(set) var scheduleFolders: [Int: String] = [:]
    /// Skips faked in practice mode and the demo house (schedule id to the run being skipped); for real
    /// they come from the plugin's `skips` (`CompanionPlugin.Status.skips`).
    public private(set) var practiceSkips: [Int: Date] = [:]
    /// Indigo's triggers, from the trigger feed (an extra, like schedules: empty if that feed fails).
    public private(set) var triggers: [Int: IndigoTrigger] = [:]
    public private(set) var triggerFolders: [Int: String] = [:]
    /// The demo house's schedule windows; for real they come from the plugin (`Status.scheduleWindows`).
    public private(set) var demoScheduleWindows: [Int: ScheduleWindow] = [:]
    /// Indigo 2026.1's tag library, by name: every tag that exists, used or not. Nil when this Indigo has
    /// none (older than 2026.1: its objects carry no `tags` field), and then everything works as before.
    /// Indigo's v2 feeds never push library changes (a new, renamed or recolored tag), so it is asked for
    /// again after each connection, after the app makes a tag, and when the tag screens open.
    public private(set) var tagLibrary: [String: IndigoTag]?
    @ObservationIgnored private var askedForTags = false
    /// Indigo's event log, oldest first: the last 25 lines when the app connected, then live.
    public private(set) var log: [IndigoLogEvent] = []
    @ObservationIgnored private var nextLogID = 1
    /// Log lines a trigger wrote with Indigo's "Log Event" action and the type "House Touch Alert" or
    /// "House Touch Critical": the plain-Indigo fallback for House Touch alerts, used without the plugin.
    /// Kept apart from `log`, so a busy log can't push them out; emptied on every new connection (Indigo
    /// sends its last 25 lines again then, so a recent one comes back). `AlertsModel` drops them after 12 hours.
    public private(set) var logAlertEvents: [IndigoLogEvent] = []
    /// When anything last arrived from Indigo.
    public private(set) var lastHeard: Date?
    public private(set) var state: ConnectionState = .idle
    /// Indigo answered but refused the API key (HTTP 401 or 403). Retrying quickly can't help, so the app
    /// tries again only every 10 minutes (`keyRefusedRetry`; a kiosk whose key was briefly revoked comes
    /// back by itself, round-2 review, startup L5), and at once when the settings change or the app comes
    /// back to the front; the status band says so and opens Settings › Connection.
    public private(set) var keyRefused = false
    public static let keyRefusedRetry: Double = 600
    public private(set) var lastServerError: String?
    /// The web address of the server the feeds connected to (https/http form of the WebSocket address),
    /// used for the companion plugin's requests. Kept after a disconnect so a retry can still use it, but a
    /// plain http address is given out only while `ConnectionRule` still allows plain ws for that host (it
    /// never is once the host has spoken TLS, or after the home address changed).
    public var webBase: URL? {
        guard let base = connectedWebBase else { return nil }
        guard base.scheme == "http" else { return base }
        // The home or VPN host, typed plain, never having spoken TLS (issue #109: the VPN address follows
        // the home address's rule).
        guard let host = base.host()?.lowercased(), settings.plainAllowed(forHost: host) else { return nil }
        return base
    }
    private var connectedWebBase: URL?

    public let settings: ServerSettings
    @ObservationIgnored private var sockets: [Feed: FeedSocket] = [:]
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private(set) var retryDelay: Double = 2
    @ObservationIgnored private var suspended = false
    /// Resets `retryDelay` once a connection has stayed up for a minute (round-2 review, threading M1: it
    /// was reset on every connect, so a link that dropped straight away was retried every 2 seconds).
    @ObservationIgnored private var stableTask: Task<Void, Never>?
    public static let stableAfter: Double = 60
    /// The wait the stable minute reset, kept until the connection ends: one that ends by the liveness
    /// rule (pings unanswered for about two minutes) never really stayed up, so its wait carries on
    /// growing instead of starting again at 2 seconds (round 3, threading L4).
    @ObservationIgnored private var delayBeforeStable: Double?
    /// Where and with which key the feeds are connected, to reopen an extra feed (log, schedules,
    /// triggers) that closed by itself.
    @ObservationIgnored private var connectedBase: URL?
    @ObservationIgnored private var feedReopen: [Feed: Task<Void, Never>] = [:]
    @ObservationIgnored private var feedReopenDelay: [Feed: Double] = [:]
    /// A settings change waiting to reconnect (coalesced: several settings committed together reconnect once).
    @ObservationIgnored private var settingsReconnect: Task<Void, Never>?

    /// Settings › Connection is open and its fields differ from what is saved: automatic retries wait
    /// (round-2 review, security M1: a retry could try a half-typed address). Settings are only used once
    /// committed; the commit reconnects.
    public var connectionBeingEdited = false {
        didSet {
            guard oldValue, !connectionBeingEdited, retryWaiting else { return }
            retryWaiting = false
            if !isConnected, state != .connecting, !suspended { startConnecting() }
        }
    }
    @ObservationIgnored private var retryWaiting = false
    /// For tests: whether a retry is waiting for the edit to end, and making one wait.
    var retryIsWaiting: Bool { retryWaiting }
    func markRetryWaitingForTests() { retryWaiting = true }
    /// For tests: a message as Indigo would have sent it.
    func receiveForTests(_ message: JSONValue) { handle(message) }
    /// For tests: a connection state, and variables as Indigo would have sent them.
    func setForTests(_ state: ConnectionState, variables: [JSONValue]? = nil, keyRefused: Bool = false) {
        if case .connected = state, !isConnected { connectionRound += 1 }
        self.state = state
        self.keyRefused = keyRefused
        if let variables {
            variablesRound = connectionRound
            for feed in [Feed.device, .variable, .action] { wholeLists[feed] = connectionRound }
            self.variables = Dictionary(uniqueKeysWithValues: variables.map { IndigoVariable(raw: $0) }.map { ($0.id, $0) })
        }
    }

    /// For tests: devices and Indigo's tag library as Indigo would have sent them.
    func loadForTests(devices: [JSONValue], tags: [String], actionGroups: [JSONValue] = [], demo: Bool = false) {
        self.actionGroups = Dictionary(uniqueKeysWithValues: actionGroups.map { IndigoActionGroup(raw: $0) }.map { ($0.id, $0) })
        self.devices = Dictionary(uniqueKeysWithValues: devices.map { IndigoDevice(raw: $0) }.map { ($0.id, $0) })
        tagLibrary = Dictionary(uniqueKeysWithValues: tags.map { ($0, IndigoTag(name: $0, color: "2F6FD6")) })
        isDemo = demo
    }

    /// For tests: takes a command that would have gone to Indigo.
    @ObservationIgnored var commandForTests: ((String, Int) -> Bool)?
    /// For tests: what happens while `deliver` waits for the connection.
    @ObservationIgnored var afterCommandForTests: (() async -> Void)?

    /// For tests: a changed certificate as if the local route had just refused it.
    func noteMismatchForTests(_ mismatch: IndigoTrust.Mismatch) {
        mismatches[mismatch.host.lowercased()] = mismatch
    }

    /// Whether "Trust the New Certificate" is allowed here; the app sets it from the profiles (an admin, or
    /// not a kiosk with profile permissions off). Checked again in `trustNewCertificate` (round-2 review,
    /// security M2).
    @ObservationIgnored public var mayTrustCertificate: @MainActor () -> Bool = { false }

    /// Off for a program that shows no log, schedules or triggers (the Stream Deck plugin), so it isn't woken for
    /// every line of Indigo's log. Set before connecting.
    @ObservationIgnored public var opensExtraFeeds = true

    public init(settings: ServerSettings) {
        self.settings = settings
        // Whatever changed the connection settings (Settings, the connection sheet, the welcome), the store
        // reconnects (round-2 review, startup M2: a key fixed in the sheet did nothing until a relaunch).
        settings.connectionChanged = { [weak self] in self?.connectionSettingsChanged() }
    }

    private func connectionSettingsChanged() {
        guard !isDemo else { return }
        // The reconnect below replaces any retry that was waiting for the edit to end; cleared now, so
        // ending the edit straight after the commit doesn't start a second attempt (round 3, correctness L2).
        retryWaiting = false
        settingsReconnect?.cancel()
        settingsReconnect = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            self?.reconnectNow()
        }
    }

    public var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    public func variable(named name: String) -> IndigoVariable? {
        variables.values.first { $0.name == name }
    }

    // MARK: - Demo house

    /// True when the app was started with `-IndigoHomeDemo`: a made-up house, for trying screens in the
    /// simulator without an Indigo server. Nothing is sent anywhere.
    public private(set) var isDemo = false

    public func loadDemo(devices: [JSONValue], variables: [JSONValue], actions: [JSONValue],
                  deviceFolders: [Int: String], log: [JSONValue],
                  schedules: [JSONValue] = [], scheduleFolders: [Int: String] = [:], skips: [Int: Date] = [:],
                  scheduleWindows: [Int: ScheduleWindow] = [:],
                  triggers: [JSONValue] = [], triggerFolders: [Int: String] = [:],
                  tags: [IndigoTag]? = nil) {
        isDemo = true
        self.triggers = Dictionary(uniqueKeysWithValues: triggers.map { IndigoTrigger(raw: $0) }.map { ($0.id, $0) })
        self.triggerFolders = triggerFolders
        self.demoScheduleWindows = scheduleWindows
        tagLibrary = tags.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.name, $0) }) }
        self.schedules = Dictionary(uniqueKeysWithValues: schedules.map { IndigoSchedule(raw: $0) }.map { ($0.id, $0) })
        self.scheduleFolders = scheduleFolders
        self.practiceSkips = skips
        self.devices = Dictionary(uniqueKeysWithValues: devices.map { IndigoDevice(raw: $0) }.map { ($0.id, $0) })
        self.variables = Dictionary(uniqueKeysWithValues: variables.map { IndigoVariable(raw: $0) }.map { ($0.id, $0) })
        self.actionGroups = Dictionary(uniqueKeysWithValues: actions.map { IndigoActionGroup(raw: $0) }.map { ($0.id, $0) })
        self.deviceFolders = deviceFolders
        self.log = log.enumerated().map { IndigoLogEvent(id: $0.offset + 1, raw: $0.element) }
        nextLogID = log.count + 1
        lastHeard = Date()
        state = .connected(.local)
    }

    // MARK: - Lifecycle

    /// Call when the app becomes active.
    public func resume() {
        if isDemo { return }
        if suspended {
            // Coming back to the front is a fresh start, like `reconnectNow`: a wait grown while away (up
            // to 30 seconds) would otherwise follow a first try made before Wi-Fi had rejoined (scrub A2).
            retryDelay = 2
            delayBeforeStable = nil
        }
        suspended = false
        if isConnected || state == .connecting { return }
        startConnecting()
    }

    /// Call when the app goes to the background; iOS would drop the sockets anyway.
    public func suspend() {
        if isDemo { return }
        suspended = true
        connectTask?.cancel()
        reconnectTask?.cancel()
        closeAll()
        state = .idle
    }

    /// Call after the server settings change (they also reconnect by themselves when committed).
    public func reconnectNow() {
        if isDemo { return }
        settingsReconnect?.cancel()
        suspended = false
        retryWaiting = false
        closeAll()
        retryDelay = 2
        delayBeforeStable = nil
        startConnecting()
    }

    /// Pull to refresh and "Refresh from Indigo": asks every feed for a fresh copy of its objects and folders
    /// (and the tag library), without dropping the connection. Folders need it most: Indigo sends no message
    /// when a folder is added, renamed or removed (its docs: a refresh is "the only way to get the current
    /// state of folders"), so a renamed folder otherwise shows its old name until the app reconnects. When
    /// not connected it reconnects instead. Returns once Indigo has answered, or after a few seconds.
    public func refreshFromIndigo() async {
        if isDemo {
            try? await Task.sleep(for: .milliseconds(400))
            return
        }
        guard isConnected else {
            reconnectNow()
            return
        }
        let asked = Date()
        let types: [(Feed, String)] = [(.device, "indigo.Device"), (.variable, "indigo.Variable"),
                                       (.action, "indigo.ActionGroup"), (.schedule, "indigo.Schedule"),
                                       (.trigger, "indigo.Trigger")]
        for (feed, type) in types {
            sockets[feed]?.send(refreshMessage(type))
            sockets[feed]?.send(refreshMessage(type + ".Folder"))
        }
        refreshTagLibrary()
        for _ in 0..<40 {
            if let heard = lastHeard, heard > asked { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func startConnecting() {
        connectTask?.cancel()
        reconnectTask?.cancel()
        connectTask = Task { [weak self] in
            await self?.connect()
        }
    }

    /// Why it is offline when there is no API key (the Connection page words it for itself).
    public static let noKeyText = "Add your Indigo API key in Settings."

    private func connect() async {
        guard let grant = settings.keyGrant else {
            state = .offline(Self.noKeyText)
            return
        }
        let endpoints = settings.endpoints()
        guard !endpoints.isEmpty else {
            state = .offline(ConnectionRule.reflectorProblem(settings.reflectorName)
                             ?? "Add your Indigo server address in Settings.")
            return
        }

        let localHost = settings.localHostName
        // A first certificate is saved only at home (round-2 review, security L1).
        let atHome = localHost.map(LocalNetwork.isNear) ?? false
        // The VPN address (issue #109) is never "at home": nothing is pinned from it, and a certificate the
        // system doesn't trust is accepted there only when it is the home host's pinned one, and not while
        // the home host's certificate is in the "changed" hard stop. When it shares the home host (another
        // port), the home rules are kept to the home port.
        let vpn = settings.vpn
        let plan = trustPlan()
        IndigoTrust.shared.setLocalHost(localHost, port: plan.homePort, mayPinFirst: atHome)
        IndigoTrust.shared.setVPNHost(vpn?.host, port: vpn?.port, mayUseHomePin: plan.vpnMayUseHomePin)
        // A changed certificate stays noted under its own host (round 6, security M1): pointing the
        // address elsewhere and back doesn't clear it; only trusting or forgetting does, or Reset.

        state = .connecting
        keyRefused = false
        stableTask?.cancel()
        var problems: [String] = []
        var localStopped = false
        // The home host's certificate is in the "changed" hard stop, from an earlier pass or this one.
        let stoppedBefore = plan.hardStop
        var refused = false
        var tried = 0
        for endpoint in endpoints {
            if Task.isCancelled { return }
            // The key goes only where it is bound (round 4): a route it doesn't belong to isn't tried.
            guard grant.binding.allows(endpoint.base) else {
                problems.append("\(endpoint.route.rawValue): \(grant.refusal(for: endpoint.base))")
                continue
            }
            tried += 1
            // A changed certificate is a hard stop for the local route (review H1): nothing more is tried
            // at home, and the Reflector only when the route allows it (it is in the list only then).
            if endpoint.route == .local, localStopped { continue }
            // During the hard stop a plain VPN route isn't tried either (issue #109 review, L3); a secure one
            // may be, but only with a certificate the system trusts for its name (`mayUseHomePin` is off).
            if endpoint.route == .vpn, localStopped || stoppedBefore, !Self.triedDuringHardStop(endpoint) {
                problems.append("VPN (ws): \(Self.vpnPlainStoppedText)")
                continue
            }
            if let localHost, endpoint.route == .local {
                _ = IndigoTrust.shared.takeMismatch(for: localHost)
                _ = IndigoTrust.shared.takeRefusedFirst(for: localHost)
            }
            if let vpn, endpoint.route == .vpn {
                _ = IndigoTrust.shared.takeRefusedVPN(for: vpn.host)
                // The home route found a changed certificate in this same pass: the VPN route doesn't get
                // around that hard stop with the old pin.
                if localStopped {
                    IndigoTrust.shared.setVPNHost(vpn.host, port: vpn.port, mayUseHomePin: false)
                }
            }
            let problem = await open(endpoint, grant: grant)
            // Reset (or a newer connect) while this one waited: nothing of it may come back to life, and
            // the sockets now open are the newer connection's, so they are left alone (round 6, security L5).
            if Task.isCancelled { return }
            if let problem {
                let scheme = endpoint.route != .reflector ? " (\(endpoint.base.scheme ?? ""))" : ""
                if let vpn, endpoint.route == .vpn, IndigoTrust.shared.takeRefusedVPN(for: vpn.host) {
                    problems.append("VPN: \(Self.vpnCertificateText)")
                    continue
                }
                if endpoint.route == .local, let localHost {
                    if let refused = IndigoTrust.shared.takeMismatch(for: localHost) {
                        mismatches[refused.host.lowercased()] = refused
                        localStopped = true
                        problems.append("Local: \(Self.certificateChangedText)")
                        continue
                    }
                    if IndigoTrust.shared.takeRefusedFirst(for: localHost) {
                        problems.append("Local: \(Self.firstCertificateAwayText)")
                        continue
                    }
                }
                problems.append("\(endpoint.route.rawValue)\(scheme): \(problem)")
                if problem.hasPrefix(FeedSocket.keyRefusedPrefix) { refused = true }
            } else {
                if endpoint.route == .local, let localHost {
                    if endpoint.base.scheme == "wss" {
                        HostSecurity.markSpeaksTLS(localHost)
                        // Connected over TLS: the saved certificate matched (or this one was saved).
                        mismatches[localHost] = nil
                    }
                }
                // The VPN host spoke TLS: plain ws is never tried for it again.
                if let vpn, endpoint.route == .vpn, endpoint.base.scheme == "wss" {
                    HostSecurity.markSpeaksTLS(vpn.host)
                }
                state = .connected(endpoint.route)
                connectedWebBase = Self.webURL(for: endpoint.base)
                connectedBase = endpoint.base
                delayBeforeStable = nil
                stableTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.stableAfter))
                    guard !Task.isCancelled, let self, self.isConnected else { return }
                    self.delayBeforeStable = self.retryDelay
                    self.retryDelay = 2
                }
                return
            }
        }
        if Task.isCancelled { return }
        if tried == 0 {
            // Every route goes somewhere the key doesn't belong: nothing to retry until the key is typed
            // again for it (or an admin uses the saved key here), which reconnects.
            state = .offline(settings.keyNotForHere ?? problems.joined(separator: "\n"))
            return
        }
        if refused {
            // The server was reached and said no: a wrong or revoked key. Trying again every 30 seconds
            // would only fill Indigo's log with refusals, so only every 10 minutes.
            keyRefused = true
            state = .offline("Indigo refused the API key. Check it in Settings, Connection.\n" + problems.joined(separator: "\n"))
            scheduleReconnect(after: Self.keyRefusedRetry)
            return
        }
        state = .offline("Can't reach Indigo. Retrying…\n" + problems.joined(separator: "\n"))
        scheduleReconnect()
    }

    public static let vpnPlainStoppedText = "Not tried unencrypted while the Indigo Mac\u{2019}s certificate is marked as changed."

    /// Which routes may still be tried while the home host's certificate is in the "changed" hard stop:
    /// the Reflector, and a VPN address over TLS (whose certificate must then be publicly trusted); never
    /// the home address again in that pass, never a plain VPN address.
    static func triedDuringHardStop(_ endpoint: ServerSettings.Endpoint) -> Bool {
        switch endpoint.route {
        case .local: return false
        case .vpn: return endpoint.base.scheme == "wss"
        case .reflector: return true
        }
    }

    /// How the trust delegate is set up for a connection (issue #109): the home port, given only when the
    /// VPN address shares the home host (so the home rules and first pins stay on the home port); whether
    /// the VPN route may take the home host's pinned certificate (not while that host's certificate is in
    /// the "changed" hard stop); and that hard stop itself.
    func trustPlan() -> (homePort: Int?, vpnMayUseHomePin: Bool, hardStop: Bool) {
        let localHost = settings.localHostName
        let vpn = settings.vpn
        let homePort = vpn != nil && vpn?.host == localHost ? ConnectionRule.parse(settings.localHost)?.port : nil
        let hardStop = localHost.map { mismatches[$0] != nil } ?? false
        return (homePort, localHost != nil && !hardStop, hardStop)
    }

    public static let vpnCertificateText = "The VPN address\u{2019}s certificate isn\u{2019}t trusted: it isn\u{2019}t publicly signed for that name, and it isn\u{2019}t the Indigo Mac\u{2019}s certificate saved at home. Connect once at home first, or use a publicly signed certificate."

    public static let firstCertificateAwayText = "This device isn\u{2019}t on the home network, so it won\u{2019}t trust the Indigo Mac\u{2019}s certificate for the first time here. Connect once at home."

    // MARK: - Certificates

    public static let certificateChangedText = "The Indigo Mac\u{2019}s security certificate changed, so this device won\u{2019}t connect to it at home until someone checks it in Settings \u{203A} Connection."

    /// The home Indigo Mac showed a certificate other than the one saved here; the local route is stopped
    /// until someone trusts the new one (or forgets the saved one). For the home address now committed.
    public var certificateMismatch: IndigoTrust.Mismatch? {
        guard let host = settings.localHostName else { return nil }
        return mismatches[host]
    }
    /// Every changed certificate seen, by host (lowercased), kept until trusted, forgotten or reset
    /// (round 6, security M1).
    private var mismatches: [String: IndigoTrust.Mismatch] = [:]

    /// "Trust the New Certificate": exactly the certificate that was refused, then connect again. Only
    /// where `mayTrustCertificate` allows it (an admin, or not a kiosk with profile permissions off).
    public func trustNewCertificate() {
        guard !isDemo, !settings.isDemoSession, let mismatch = certificateMismatch, mayTrustCertificate() else { return }
        IndigoTrust.trust(fingerprint: mismatch.presented, for: mismatch.host)
        HostSecurity.markSpeaksTLS(mismatch.host)
        mismatches[mismatch.host.lowercased()] = nil
        reconnectNow()
    }

    /// Settings › Connection › Forget Saved Certificate: the next certificate the home Mac shows at home is
    /// trusted on first use again. It takes effect at the next connection made at home, not by
    /// reconnecting at once wherever the device is (round-2 review, security L1). The host still counts
    /// as speaking TLS, so plain ws isn't tried.
    /// Checked in the store like "Trust the New Certificate" (`mayTrustCertificate`), and never from inside
    /// the demo house (round 3, security H1).
    /// "Reset This Device's Connection" (round 5, security L3 and L4, correctness L3 and L7): the
    /// connection's questions (a refused key, a changed certificate, Indigo's last error) and everything
    /// the old house sent (devices, variables, action groups, folders, schedules, triggers, tags, the log)
    /// go, so nothing of it shows while the device is unlocked and the welcome counts only what the next
    /// house sends. The settings' own reset (`ServerSettings.resetConnection`) reconnects, which with no key
    /// stops at "Add your Indigo API key".
    public func resetConnectionState() {
        guard !isDemo else { return }
        connectTask?.cancel()
        reconnectTask?.cancel()
        closeAll()
        keyRefused = false
        mismatches = [:]
        lastServerError = nil
        connectedWebBase = nil
        connectedBase = nil
        IndigoTrust.shared.setLocalHost(nil)
        devices = [:]
        variables = [:]
        actionGroups = [:]
        deviceFolders = [:]
        variableFolders = [:]
        actionFolders = [:]
        schedules = [:]
        scheduleFolders = [:]
        practiceSkips = [:]
        triggers = [:]
        triggerFolders = [:]
        tagLibrary = nil
        log = []
        logAlertEvents = []
        lastHeard = nil
        variablesRefreshedAt = nil
        state = .idle
    }

    public func forgetSavedCertificate() {
        guard !isDemo, !settings.isDemoSession, mayTrustCertificate(), let host = settings.localHostName else { return }
        IndigoTrust.forgetCertificate(for: host)
        HostSecurity.markSpeaksTLS(host)
        mismatches[host] = nil
    }

    /// Probes with the device feed; only opens the other feeds once Indigo answers.
    /// Returns nil on success, or why it failed.
    private func open(_ endpoint: ServerSettings.Endpoint, grant: APIKeyGrant) async -> String? {
        closeAll()
        connectionRound += 1
        let probe = makeSocket(.device, base: endpoint.base, grant: grant)
        probe.open()
        probe.send(refreshMessage("indigo.Device"))
        // 5 seconds of silence, or 30 in all while a big refresh is still arriving (round 3, threading L4).
        guard await probe.waitForFirstMessage(timeout: 5, longest: 30) else {
            let problem = probe.failure ?? "no reply"
            // A reset or a newer connect closed this probe and may already have opened its own sockets,
            // which must not be closed from here (round 6, security L5).
            if ownsSockets(probe) { closeAll() }
            return problem
        }
        // Closed while it waited (Reset, a newer connect, the app going to the background): the other feeds
        // aren't opened for it.
        guard ownsSockets(probe), !probe.isClosed, !Task.isCancelled else {
            if ownsSockets(probe) { closeAll() }
            return "closed"
        }
        probe.send(refreshMessage("indigo.Device.Folder"))
        askedForTags = false

        let variableFeed = makeSocket(.variable, base: endpoint.base, grant: grant)
        variableFeed.open()
        variableFeed.send(refreshMessage("indigo.Variable"))
        variableFeed.send(refreshMessage("indigo.Variable.Folder"))

        let actionFeed = makeSocket(.action, base: endpoint.base, grant: grant)
        actionFeed.open()
        actionFeed.send(refreshMessage("indigo.ActionGroup"))
        actionFeed.send(refreshMessage("indigo.ActionGroup.Folder"))

        // The event log is an extra: the app works without it, so a failure there never drops the connection.
        log = []
        logAlertEvents = []
        // Schedules and triggers are extras too: if Indigo refuses a feed, the rest of the app carries on.
        for feed in Self.extraFeeds where opensExtraFeeds { openExtra(feed, base: endpoint.base, grant: grant) }
        return nil
    }

    /// The feeds the app works without; one that closes by itself is opened again on its own.
    static let extraFeeds: [Feed] = [.log, .schedule, .trigger]

    /// Whether the sockets open now are the attempt that made this probe (a reset empties them, a newer
    /// attempt replaces them).
    private func ownsSockets(_ probe: FeedSocket) -> Bool { sockets[.device] === probe }

    private func openExtra(_ feed: Feed, base: URL, grant: APIKeyGrant) {
        let socket = makeSocket(feed, base: base, grant: grant, essential: false)
        socket.open()
        switch feed {
        case .schedule:
            socket.send(refreshMessage("indigo.Schedule"))
            socket.send(refreshMessage("indigo.Schedule.Folder"))
        case .trigger:
            socket.send(refreshMessage("indigo.Trigger"))
            socket.send(refreshMessage("indigo.Trigger.Folder"))
        default:
            break
        }
    }

    /// An extra feed closed by itself (a ping timeout, Indigo restarting it) while the rest stayed up:
    /// opened again after a wait that doubles each time, from 5 seconds to 5 minutes (round-2 review,
    /// threading L1: the log, schedules and triggers stayed empty until the next full reconnect).
    /// A feed Indigo refused when it was opened (an HTTP status at the handshake, such as an Indigo without
    /// a trigger feed) is left closed until the next full connection (round 3, threading L3).
    private func extraFeedClosed(_ feed: Feed, socket: FeedSocket) {
        guard isConnected, sockets[feed] === socket, let base = connectedBase else { return }
        sockets[feed] = nil
        guard Self.reopensExtraFeed(closedByLiveness: socket.closedByLiveness,
                                    receivedAnything: socket.lastReceived != nil) else { return }
        let delay = feedReopenDelay[feed] ?? 5
        feedReopenDelay[feed] = min(delay * 2, 300)
        feedReopen[feed]?.cancel()
        feedReopen[feed] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isConnected, self.connectedBase == base,
                  self.sockets[feed] == nil else { return }
            guard let grant = self.settings.keyGrant else { return }
            self.openExtra(feed, base: base, grant: grant)
        }
    }

    /// Whether an extra feed that closed is opened again: only after it was working (something received)
    /// or when the liveness rule closed it. Refused at the start, it would only be refused again.
    nonisolated static func reopensExtraFeed(closedByLiveness: Bool, receivedAnything: Bool) -> Bool {
        closedByLiveness || receivedAnything
    }

    /// wss://host:8176 → https://host:8176, ws://… → http://…
    private static func webURL(for socketBase: URL) -> URL? {
        guard var parts = URLComponents(url: socketBase, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme == "ws" ? "http" : "https"
        return parts.url
    }

    private func makeSocket(_ feed: Feed, base: URL, grant: APIKeyGrant, essential: Bool = true) -> FeedSocket {
        let url = base.appending(path: "v2/api/ws/\(feed.rawValue)")
        let socket = FeedSocket(url: url, grant: grant)
        socket.onMessage = { [weak self] message in
            // An extra feed that answers starts its reopening wait over.
            if !essential { self?.feedReopenDelay[feed] = nil }
            self?.handle(message)
        }
        socket.onClose = { [weak self, weak socket] _ in
            if essential {
                self?.socketClosed(byLiveness: socket?.closedByLiveness ?? false)
            } else if let socket {
                self?.extraFeedClosed(feed, socket: socket)
            }
        }
        sockets[feed] = socket
        return socket
    }

    private func closeAll() {
        for socket in sockets.values { socket.close() }
        sockets.removeAll()
        for task in feedReopen.values { task.cancel() }
        feedReopen.removeAll()
        feedReopenDelay.removeAll()
        stableTask?.cancel()
    }

    private func socketClosed(byLiveness: Bool) {
        // Failures while probing are handled by connect(); only react once we were up.
        guard isConnected else { return }
        retryDelay = Self.delayAfterDrop(current: retryDelay, beforeStable: delayBeforeStable, byLiveness: byLiveness)
        delayBeforeStable = nil
        closeAll()
        state = .offline("Connection lost. Reconnecting…")
        scheduleReconnect()
    }

    /// The wait to use after an essential feed dropped: a connection the liveness rule ended goes on from
    /// the wait it had before the stable minute reset it.
    nonisolated static func delayAfterDrop(current: Double, beforeStable: Double?, byLiveness: Bool) -> Double {
        guard byLiveness, let beforeStable else { return current }
        return max(current, beforeStable)
    }

    private func scheduleReconnect(after fixed: Double? = nil) {
        guard !suspended else { return }
        reconnectTask?.cancel()
        let delay: Double
        if let fixed {
            delay = fixed
        } else {
            delay = retryDelay
            retryDelay = min(retryDelay * 2, 30)
        }
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            // While the connection settings are being edited, the retry waits for them (they reconnect
            // when committed, or this goes on when the page closes unchanged).
            if self.connectionBeingEdited {
                self.retryWaiting = true
                return
            }
            await self.connect()
        }
    }

    /// Counts what Indigo said about action groups that may have changed what one works: added, changed, or all listed.
    @ObservationIgnored public private(set) var actionGroupNews = 0

    /// The connection on which each feed last sent its whole list.
    private var wholeLists: [Feed: Int] = [:]

    /// Connected, and this feed has sent its whole list on this connection: what is shown is how things are now, not
    /// what was left from before the connection dropped. For the device, variable and action group feeds.
    public func isFresh(_ feed: Feed) -> Bool { isDemo || isConnected && wholeLists[feed] == connectionRound }

    /// Whether Indigo answers a ping on this feed in time. A Mac that slept can hold a connection that looks open
    /// and is dead; a command written into it is lost, or arrives late.
    public func isAnswering(_ feed: Feed, within seconds: Double) async -> Bool {
        if isDemo || commandForTests != nil { return isConnected }
        guard isConnected, let socket = sockets[feed] else { return false }
        return await socket.isAnswering(within: seconds)
    }

    // MARK: - Incoming messages

    private func handle(_ message: JSONValue) {
        if let error = message["error"]?.string {
            lastServerError = error
            // Soon after a command, an error is most likely Indigo turning that command down.
            if let sent = lastCommandAt, Date().timeIntervalSince(sent) < 10 {
                reportCommandProblem("Indigo refused that: \(error)")
                commandFailed(message["id"]?.string)
            }
            return
        }
        guard let kind = message["message"]?.string,
              let objectType = message["objectType"]?.string else { return }
        lastHeard = Date()

        if kind == "refresh", let list = message["list"]?.array,
           let feed: Feed = ["indigo.Device": .device, "indigo.Variable": .variable, "indigo.ActionGroup": .action][objectType] {
            wholeLists[feed] = connectionRound
            noticeTagSupport(list, on: feed)
        }

        switch objectType {
        case "indigo.server.tags":
            if kind == "refresh", let records = message["tags"]?.object {
                var library: [String: IndigoTag] = [:]
                for (name, record) in records { library[name] = IndigoTag(name: name, record: record) }
                tagLibrary = library
            }
        case "indigo.Device":
            apply(kind, message, to: &devices, feed: .device, objectType: objectType)
        case "indigo.Variable":
            apply(kind, message, to: &variables, feed: .variable, objectType: objectType)
            if kind == "refresh" { variablesRefreshedAt = Date() }
            if kind == "refresh", message["list"]?.array != nil { variablesRound = connectionRound }
        case "indigo.ActionGroup":
            apply(kind, message, to: &actionGroups, feed: .action, objectType: objectType)
            if kind != "delete" { actionGroupNews += 1 }
        case "indigo.Schedule":
            apply(kind, message, to: &schedules, feed: .schedule, objectType: objectType)
        case "indigo.Trigger":
            apply(kind, message, to: &triggers, feed: .trigger, objectType: objectType)
        case "indigo.LogEvent":
            if kind == "add", let dict = message["objectDict"] {
                let event = IndigoLogEvent(id: nextLogID, raw: dict)
                log.append(event)
                nextLogID += 1
                if IndigoAlert.Level(logType: event.type) != nil {
                    // The same line again replaces the earlier one, as a plugin alert's key does.
                    logAlertEvents.removeAll { $0.type == event.type && $0.message == event.message }
                    logAlertEvents.append(event)
                    if logAlertEvents.count > 50 { logAlertEvents.removeFirst(logAlertEvents.count - 50) }
                }
                if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
            }
        case "indigo.Device.Folder": if let folders = folders(kind, message) { deviceFolders = folders }
        case "indigo.Variable.Folder": if let folders = folders(kind, message) { variableFolders = folders }
        case "indigo.ActionGroup.Folder": if let folders = folders(kind, message) { actionFolders = folders }
        case "indigo.Schedule.Folder": if let folders = folders(kind, message) { scheduleFolders = folders }
        case "indigo.Trigger.Folder": if let folders = folders(kind, message) { triggerFolders = folders }
        default:
            break
        }
    }

    /// Indigo 2026.1 puts a `tags` list on every object; older servers don't. Only once that is seen is the
    /// library asked for: an older server's v2 receiver dies on a refresh of a type it doesn't know (the
    /// socket stays open but deaf), which would take the device feed's commands with it.
    private func noticeTagSupport(_ list: [JSONValue], on feed: Feed) {
        guard let first = list.first else { return }
        if first["tags"] != nil {
            guard !askedForTags else { return }
            askedForTags = true
            sockets[feed]?.send(refreshMessage("indigo.server.tags"))
        } else if feed == .device {
            tagLibrary = nil
        }
    }

    /// Asks Indigo for its tag library again (only when this Indigo has one).
    public func refreshTagLibrary() {
        guard !isDemo, tagLibrary != nil, isConnected else { return }
        sockets[.device]?.send(refreshMessage("indigo.server.tags"))
    }

    /// Folder lists only ever arrive whole.
    private func folders(_ kind: String, _ message: JSONValue) -> [Int: String]? {
        guard kind == "refresh", let list = message["list"]?.array else { return nil }
        var folders: [Int: String] = [:]
        for folder in list {
            if let id = folder["id"]?.int { folders[id] = folder["name"]?.string ?? "Folder \(id)" }
        }
        return folders
    }

    private func apply<T: IndigoObject>(_ kind: String, _ message: JSONValue,
                                        to collection: inout [Int: T],
                                        feed: Feed, objectType: String) {
        switch kind {
        case "add":
            if let dict = message["objectDict"] {
                let object = T(raw: dict)
                collection[object.id] = object
            }

        case "refresh":
            if let list = message["list"]?.array {
                var fresh: [Int: T] = [:]
                for dict in list {
                    let object = T(raw: dict)
                    fresh[object.id] = object
                }
                collection = fresh
            } else if let dict = message["objectDict"] {
                let object = T(raw: dict)
                collection[object.id] = object
            }

        case "delete":
            if let id = message["objectId"]?.int { collection[id] = nil }

        case "patch":
            guard let patch = message["patch"] else { return }
            guard let id = message["objectId"]?.int else {
                // Can't tell which object changed: fall back to a full refresh of this feed.
                sockets[feed]?.send(refreshMessage(objectType))
                return
            }
            guard var object = collection[id] else {
                sockets[feed]?.send(refreshMessage(objectType, id: id))
                return
            }
            do {
                try DictDiffer.apply(patch, to: &object.raw)
                collection[id] = object
            } catch {
                sockets[feed]?.send(refreshMessage(objectType, id: id))
            }

        default:
            break
        }
    }

    private func refreshMessage(_ objectType: String, id: Int? = nil) -> [String: Any] {
        var message: [String: Any] = ["id": "refresh-\(objectType)", "message": "refresh", "objectType": objectType]
        if let id { message["objectId"] = id }
        return message
    }

    // MARK: - Commands

    /// Sends a command; false when it couldn't be sent at all (not connected), which the status band
    /// then says.
    @discardableResult
    private func command(_ feed: Feed, _ message: String, objectId: Int, parameters: [String: Any]? = nil,
                         failed: @escaping @MainActor (String) -> Void = { _ in }) -> Bool {
        if isDemo || settings.practiceMode && !isLayoutVariable(feed, objectId) {
            practice(message, objectId: objectId, parameters: parameters)
            return true
        }
        let number = "ih-\(UUID().uuidString.prefix(8))"
        lastCommandID = number
        if let commandForTests {
            lastCommandAt = Date()
            return commandForTests(message, objectId)
        }
        guard isConnected, let socket = sockets[feed] else {
            reportCommandProblem("Not connected to Indigo, so that wasn\u{2019}t sent.")
            return false
        }
        var body: [String: Any] = [
            "id": number,
            "message": message,
            "objectId": objectId,
        ]
        if let parameters { body["parameters"] = parameters }
        lastCommandAt = Date()
        socket.send(body) { [weak self] reason in
            self?.reportCommandProblem("Indigo didn\u{2019}t get that (\(reason)). Try again.")
            self?.commandFailed(number)
            failed(reason)
        }
        return true
    }

    /// One device's command, as part of several (a tag): waits until the connection has taken it, so a connection
    /// that drops partway is noticed at the first command it loses. Nil, or why it wasn't sent; the caller says so.
    func deliver(_ message: String, to objectId: Int, parameters: [String: Any]? = nil) async -> String? {
        if isDemo || settings.practiceMode {
            practice(message, objectId: objectId, parameters: parameters)
            return nil
        }
        if let commandForTests {
            let taken = commandForTests(message, objectId)
            await afterCommandForTests?()
            return taken ? nil : "the connection had closed"
        }
        guard isConnected, let socket = sockets[.device] else { return "the connection had closed" }
        var body: [String: Any] = ["id": "ih-\(UUID().uuidString.prefix(8))", "message": message, "objectId": objectId]
        if let parameters { body["parameters"] = parameters }
        lastCommandAt = Date()
        return await socket.sendAndWait(body)
    }

    // MARK: - Commands that didn't get through

    /// A tap that didn't reach Indigo, or that Indigo refused, in a few plain words; shown for a few
    /// seconds in the status band. Before 16 November 2026 such a tap showed nothing at all, so people
    /// tapped again and again.
    public private(set) var commandProblem: String?
    @ObservationIgnored private var commandProblemSerial = 0
    /// When a command last went out, so an error from Indigo soon after can be put down to it.
    @ObservationIgnored private var lastCommandAt: Date?
    /// The number the newest command went out with: Indigo gives it back when it turns a command down.
    @ObservationIgnored public private(set) var lastCommandID = ""
    /// Called when a command didn't get through or was turned down, with its number, or nil when Indigo gave none.
    @ObservationIgnored public var commandFailed: @MainActor (String?) -> Void = { _ in }

    /// Asks Indigo how these devices are now, when it isn't certain what became of a command.
    public func readAgain(devices ids: [Int]) {
        for id in ids { sockets[.device]?.send(refreshMessage("indigo.Device", id: id)) }
    }

    public static let commandProblemSeconds: Double = 6

    public func reportCommandProblem(_ text: String) {
        commandProblem = text
        commandProblemSerial += 1
        let mine = commandProblemSerial
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.commandProblemSeconds))
            guard let self, self.commandProblemSerial == mine else { return }
            self.commandProblem = nil
        }
    }

    // MARK: - Practice mode

    /// Layout saves (floorplan_… variables) still go to Indigo in practice mode.
    private func isLayoutVariable(_ feed: Feed, _ id: Int) -> Bool {
        feed == .variable && (variables[id]?.name.hasPrefix("floorplan_") ?? false)
    }

    /// Changes what the app shows as if Indigo had carried out the command, without sending it.
    private func practice(_ message: String, objectId id: Int, parameters: [String: Any]?) {
        let value = parameters?["value"]
        if message.hasPrefix("indigo.schedule.") {
            practiceSchedule(message, id: id, value: value)
            return
        }
        if message == "indigo.trigger.enable", var trigger = triggers[id] {
            trigger.raw["enabled"] = .bool(value as? Bool ?? true)
            triggers[id] = trigger
            return
        }
        if message.hasPrefix("indigo.trigger.") { return }      // running a trigger now: nothing to show
        if message == "indigo.variable.updateValue", var variable = variables[id], let text = value as? String {
            variable.raw["value"] = .string(text)
            variables[id] = variable
            return
        }
        guard var device = devices[id] else { return }
        func setOn(_ on: Bool) {
            device.raw["onState"] = .bool(on)
            device.raw["displayStateValUi"] = .string(on ? "on" : "off")
            // A dimmer switched on comes on bright, as it would for real.
            if device.kind == .dimmer {
                let level = device.brightness ?? 0
                device.raw["brightness"] = .number(on ? Double(level > 0 ? level : 100) : 0)
            }
        }
        switch message {
        case "indigo.device.toggle": setOn(!(device.onState ?? false))
        case "indigo.device.turnOn", "indigo.device.lock": setOn(true)
        case "indigo.device.turnOff", "indigo.device.unlock": setOn(false)
        case "indigo.dimmer.setBrightness":
            let level = value as? Int ?? 0
            device.raw["brightness"] = .number(Double(level))
            setOn(level > 0)
        case "indigo.dimmer.setColorLevels":
            // Each level sent is stored where Indigo keeps it (and in the states, when the device has them
            // there); brightness follows the brightest channel, as a color light reports it.
            let keys = ["redLevel", "greenLevel", "blueLevel", "whiteLevel", "whiteLevel2", "whiteTemperature"]
            for key in keys {
                let sent = parameters?[key]
                guard let number = (sent as? Int).map(Double.init) ?? sent as? Double else { continue }
                device.raw[key] = .number(number)
                if device.raw["states"]?[key] != nil { device.raw["states"]?[key] = .number(number) }
            }
            let channels = keys.dropLast()
            if channels.contains(where: { parameters?[$0] != nil }) {
                let top = channels.compactMap { device.colorLevel($0) }.max() ?? 0
                device.raw["brightness"] = .number(top.rounded())
                setOn(top > 0)
            }
        case "indigo.speedcontrol.setSpeedLevel":
            let level = value as? Int ?? 0
            device.raw["speedLevel"] = .number(Double(level))
            setOn(level > 0)
        case "indigo.thermostat.setHeatSetpoint":
            if let v = value as? Double { device.raw["heatSetpoint"] = .number(v) }
        case "indigo.thermostat.setCoolSetpoint":
            if let v = value as? Double { device.raw["coolSetpoint"] = .number(v) }
        case "indigo.thermostat.setHvacMode":
            if let v = value as? String { device.raw["hvacMode"] = .string(v) }
        case "indigo.thermostat.setFanMode":
            if let v = value as? String { device.raw["fanMode"] = .string(v) }
        case "indigo.sprinkler.stop": setOn(false)
        default: return                     // status requests, scenes: nothing to show
        }
        if device.kind == .thermostat { ThermostatPractice.settle(&device.raw) }
        devices[id] = device
    }

    private func practiceSchedule(_ message: String, id: Int, value: Any?) {
        guard var schedule = schedules[id] else { return }
        switch message {
        case "indigo.schedule.enable":
            let on = value as? Bool ?? true
            schedule.raw["enabled"] = .bool(on)
            // Turned on or off by hand, a skip no longer applies (as the plugin does).
            practiceSkips[id] = nil
            schedules[id] = schedule
        default:
            return                          // running a schedule now: nothing to show
        }
    }

    /// Leaving practice mode: reload everything so the app shows the house as it really is.
    public func endPractice() {
        settings.practiceMode = false
        reloadRealState()
    }

    // MARK: - Developer mode: fake device states

    /// Devices whose state was faked in developer mode (until the real state is reloaded).
    public private(set) var fakedDevices: Set<Int> = []

    /// Shows a device in a state it isn't really in (nothing is sent to Indigo). A real change from
    /// Indigo replaces it.
    public func fake(_ id: Int, _ change: (inout JSONValue) -> Void) {
        guard var device = devices[id] else { return }
        change(&device.raw)
        devices[id] = device
        fakedDevices.insert(id)
    }

    public func fakeOn(_ id: Int, _ on: Bool) {
        let dimmer = devices[id]?.kind == .dimmer
        let level = devices[id]?.brightness ?? 0
        fake(id) {
            $0["onState"] = .bool(on)
            $0["displayStateValUi"] = .string(on ? "on" : "off")
            if dimmer { $0["brightness"] = .number(on ? Double(level > 0 ? level : 100) : 0) }
        }
    }

    public func fakeBrightness(_ id: Int, _ level: Int) {
        fake(id) {
            $0["brightness"] = .number(Double(level))
            $0["onState"] = .bool(level > 0)
        }
    }

    public func fakeError(_ id: Int, _ message: String) {
        fake(id) { $0["errorState"] = .string(message) }
    }

    /// Drops every faked state and practice change by reloading everything from Indigo.
    public func reloadRealState() {
        fakedDevices = []
        reconnectNow()
    }

    public func turnOn(_ id: Int) { command(.device, "indigo.device.turnOn", objectId: id) }
    public func turnOff(_ id: Int) { command(.device, "indigo.device.turnOff", objectId: id) }
    public func lock(_ id: Int) { command(.device, "indigo.device.lock", objectId: id) }
    public func unlock(_ id: Int) { command(.device, "indigo.device.unlock", objectId: id) }
    public func statusRequest(_ id: Int) { command(.device, "indigo.device.statusRequest", objectId: id) }

    public func setBrightness(_ id: Int, _ value: Int) {
        command(.device, "indigo.dimmer.setBrightness", objectId: id, parameters: ["value": value])
    }

    /// Color lights: any of redLevel, greenLevel, blueLevel, whiteLevel, whiteLevel2 (0 to 100) and
    /// whiteTemperature (kelvin). Use `setColor(_:_:)` in `LightColor.swift`, which keeps the light's
    /// brightness and applies the control rules.
    public func setColorLevels(_ id: Int, _ levels: [String: Any]) {
        command(.device, "indigo.dimmer.setColorLevels", objectId: id, parameters: levels)
    }

    public func setSpeedLevel(_ id: Int, _ value: Int) {
        command(.device, "indigo.speedcontrol.setSpeedLevel", objectId: id, parameters: ["value": value])
    }

    public func setHeatSetpoint(_ id: Int, _ value: Double) {
        command(.device, "indigo.thermostat.setHeatSetpoint", objectId: id, parameters: ["value": value])
    }

    public func setCoolSetpoint(_ id: Int, _ value: Double) {
        command(.device, "indigo.thermostat.setCoolSetpoint", objectId: id, parameters: ["value": value])
    }

    public func setHvacMode(_ id: Int, _ mode: String) {
        command(.device, "indigo.thermostat.setHvacMode", objectId: id, parameters: ["value": mode])
    }

    public func setFanMode(_ id: Int, _ mode: String) {
        command(.device, "indigo.thermostat.setFanMode", objectId: id, parameters: ["value": mode])
    }

    public func stopSprinkler(_ id: Int) { command(.device, "indigo.sprinkler.stop", objectId: id) }

    public func executeActionGroup(_ id: Int) { command(.action, "indigo.actionGroup.execute", objectId: id) }

    // MARK: - Schedules

    /// Turns a schedule on or off in Indigo.
    public func setScheduleEnabled(_ id: Int, _ on: Bool) {
        command(.schedule, "indigo.schedule.enable", objectId: id, parameters: ["value": on])
    }

    /// Runs a schedule's actions now (its timing is unchanged).
    public func runSchedule(_ id: Int) { command(.schedule, "indigo.schedule.execute", objectId: id) }

    // MARK: - Triggers

    /// Turns a trigger on or off in Indigo.
    public func setTriggerEnabled(_ id: Int, _ on: Bool) {
        command(.trigger, "indigo.trigger.enable", objectId: id, parameters: ["value": on])
    }

    /// Runs a trigger's actions now, as if it had fired (Indigo's "execute" with ignoreConditions, as Indigo's own Execute Actions Now; checked on Indigo-Mac 18 November 2026: messages, `value`, `indigo.Trigger.Folder`).
    public func runTrigger(_ id: Int) { command(.trigger, "indigo.trigger.execute", objectId: id, parameters: ["ignoreConditions": true]) }

    /// True when adding and removing Z-Wave devices is only acted out here (practice mode, the demo house).
    public var fakesZWave: Bool { isDemo || settings.practiceMode }

    /// True when skips are faked here instead of going to the plugin.
    public var fakesSkips: Bool { isDemo || settings.practiceMode }

    /// Practice mode and the demo house: a skip as the plugin would make it (the schedule turned off
    /// until its next run has passed). Nothing is sent.
    public func practiceSkip(_ id: Int, _ skip: Bool) {
        guard var schedule = schedules[id] else { return }
        if skip {
            guard let next = schedule.nextExecution else { return }
            practiceSkips[id] = next
            schedule.raw["enabled"] = .bool(false)
        } else {
            guard practiceSkips[id] != nil else { return }
            practiceSkips[id] = nil
            schedule.raw["enabled"] = .bool(true)
        }
        schedules[id] = schedule
    }

    /// Practice mode and the demo house: a faked skip whose run has passed by a minute ends, and the
    /// schedule is on again (as the plugin does for real).
    public func expirePracticeSkips(now: Date = Date()) {
        for (id, run) in practiceSkips where now.timeIntervalSince(run) >= 60 {
            practiceSkips[id] = nil
            if var schedule = schedules[id] {
                schedule.raw["enabled"] = .bool(true)
                schedules[id] = schedule
            }
        }
    }

    // MARK: - Indigo tags

    /// The Indigo tags an object carries now.
    public func indigoTags(on target: IndigoTagTarget) -> [String] {
        switch target {
        case .device(let id): return devices[id]?.indigoTags ?? []
        case .variable(let id): return variables[id]?.indigoTags ?? []
        case .actionGroup(let id): return actionGroups[id]?.indigoTags ?? []
        case .schedule(let id): return schedules[id]?.indigoTags ?? []
        }
    }

    /// How many objects (devices, variables, action groups, schedules) carry an Indigo tag.
    public func indigoTagUses(_ name: String) -> Int {
        devices.values.filter { $0.indigoTags.contains(name) }.count
            + variables.values.filter { $0.indigoTags.contains(name) }.count
            + actionGroups.values.filter { $0.indigoTags.contains(name) }.count
            + schedules.values.filter { $0.indigoTags.contains(name) }.count
    }

    /// Puts an Indigo tag on an object or takes it off, with Indigo's own command on that object's feed:
    /// `{"message": "indigo.device.add_tag", "objectId": 123, "parameters": {"tag": "kitchen-area"}}`
    /// (and `remove_tag`; `indigo.variable…`, `indigo.actionGroup…`, `indigo.schedule…` alike). Indigo
    /// refuses a tag that isn't in its library. Shown at once, then the object is asked for again a moment
    /// later so what Indigo really did replaces the guess. Tags are setup, not control, so practice mode
    /// sends them for real (as it does layout saves); the demo house only changes what is on screen.
    @discardableResult
    public func setIndigoTag(_ name: String, on target: IndigoTagTarget, _ on: Bool) -> Bool {
        var tags = indigoTags(on: target)
        if on { if !tags.contains(name) { tags.append(name) } } else { tags.removeAll { $0 == name } }
        let value = JSONValue.array(tags.map { .string($0) })
        switch target {
        case .device(let id): devices[id]?.raw["tags"] = value
        case .variable(let id): variables[id]?.raw["tags"] = value
        case .actionGroup(let id): actionGroups[id]?.raw["tags"] = value
        case .schedule(let id): schedules[id]?.raw["tags"] = value
        }
        if isDemo { return true }
        guard isConnected, let socket = sockets[target.feed] else {
            reportCommandProblem("Not connected to Indigo, so that wasn\u{2019}t sent.")
            return false
        }
        let body: [String: Any] = [
            "id": "ih-tag-\(UUID().uuidString.prefix(8))",
            "message": "indigo.\(target.namespace).\(on ? "add_tag" : "remove_tag")",
            "objectId": target.objectID,
            "parameters": ["tag": name],
        ]
        lastCommandAt = Date()
        socket.send(body) { [weak self] reason in
            self?.reportCommandProblem("Indigo didn\u{2019}t get that (\(reason)). Try again.")
        }
        let feed = target.feed
        let refresh = refreshMessage(target.objectType, id: target.objectID)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.sockets[feed]?.send(refresh)
        }
        return true
    }

    public enum TagError: LocalizedError {
        case badName(String), notConnected, refused(String)
        public var errorDescription: String? {
            switch self {
            case .badName(let name): return "\u{201C}\(name)\u{201D} isn\u{2019}t a name Indigo allows: lowercase letters, words joined by single hyphens."
            case .notConnected: return "Not connected to Indigo."
            case .refused(let why): return "Indigo didn\u{2019}t make the tag: \(why)"
            }
        }
    }

    private static let http = IndigoTrust.makeSession()

    /// Adds a tag to Indigo's library. Indigo's v2 feeds refuse library commands, so this is Indigo's own
    /// HTTP API (not the plugin): `POST /v2/api/command` with the API key and
    /// `{"message": "indigo.server.create_tag", "tag": "kitchen", "parameters": {"color": "4A90D9"}}`.
    /// Then the library is asked for again, and this waits (up to 6 seconds) until it carries the new tag,
    /// so the caller can put it on something straight away.
    public func createIndigoTag(_ name: String, color: String) async throws {
        guard IndigoTag.isValidName(name) else { throw TagError.badName(name) }
        if tagLibrary?[name] != nil { return }
        if isDemo {
            var library = tagLibrary ?? [:]
            library[name] = IndigoTag(name: name, color: color)
            tagLibrary = library
            return
        }
        try await tagLibraryCommand(["id": "ih-newtag-\(UUID().uuidString.prefix(8))", "message": "indigo.server.create_tag",
                                     "tag": name, "parameters": ["color": color]])
        sockets[.device]?.send(refreshMessage("indigo.server.tags"))
        for _ in 0..<12 {
            if tagLibrary?[name] != nil { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        // Made, by Indigo's answer; the library just hasn't come back yet. Show it anyway.
        if tagLibrary?[name] == nil {
            var library = tagLibrary ?? [:]
            library[name] = IndigoTag(name: name, color: color)
            tagLibrary = library
        }
    }

    /// Deletes a tag from Indigo's library: Indigo takes it off every object carrying it, and it can't be
    /// undone (Indigo 2026.1, `indigo.server.delete_tag`; owner, 27 November 2026).
    public func deleteIndigoTag(_ name: String) async throws {
        if !isDemo {
            try await tagLibraryCommand(["id": "ih-deltag-\(UUID().uuidString.prefix(8))", "message": "indigo.server.delete_tag", "tag": name])
        }
        tagLibrary?[name] = nil
        // Worked out first, then written: reading a device's tags inside the statement that writes them is an
        // overlapping access, which crashed the app (owner, build 77: deleting a tag on the iPad).
        let carrying = devices.values.filter { $0.indigoTags.contains(name) }.map { ($0.id, $0.indigoTags.filter { $0 != name }) }
        for (id, tags) in carrying { devices[id]?.raw["tags"] = .array(tags.map { .string($0) }) }
        if !isDemo {
            sockets[.device]?.send(refreshMessage("indigo.server.tags"))
            for (feed, type) in [(Feed.device, "indigo.Device"), (.variable, "indigo.Variable"), (.action, "indigo.ActionGroup"),
                                 (.schedule, "indigo.Schedule")] { sockets[feed]?.send(refreshMessage(type)) }
        }
    }

    /// Renames an Indigo tag, or changes its color; Indigo carries a rename to every object with it
    /// (`indigo.server.update_tag`).
    public func updateIndigoTag(_ name: String, newName: String?, newColor: String?) async throws {
        var parameters: [String: Any] = [:]
        if let newName, newName != name {
            guard IndigoTag.isValidName(newName) else { throw TagError.badName(newName) }
            parameters["new_tag"] = newName
        }
        if let newColor { parameters["new_color"] = newColor }
        guard !parameters.isEmpty else { return }
        if !isDemo {
            try await tagLibraryCommand(["id": "ih-updtag-\(UUID().uuidString.prefix(8))", "message": "indigo.server.update_tag",
                                         "tag": name, "parameters": parameters])
        }
        var library = tagLibrary ?? [:]
        let old = library.removeValue(forKey: name) ?? IndigoTag(name: name, color: newColor ?? "808080")
        let renamed = (parameters["new_tag"] as? String) ?? name
        library[renamed] = IndigoTag(name: renamed, color: newColor ?? old.color)
        tagLibrary = library
        if renamed != name {
            let carrying = devices.values.filter { $0.indigoTags.contains(name) }
                .map { ($0.id, $0.indigoTags.map { $0 == name ? renamed : $0 }) }
            for (id, tags) in carrying { devices[id]?.raw["tags"] = .array(tags.map { .string($0) }) }
        }
        if !isDemo {
            sockets[.device]?.send(refreshMessage("indigo.server.tags"))
            for (feed, type) in [(Feed.device, "indigo.Device"), (.variable, "indigo.Variable"), (.action, "indigo.ActionGroup"),
                                 (.schedule, "indigo.Schedule")] { sockets[feed]?.send(refreshMessage(type)) }
        }
    }

    /// A command to Indigo's tag library, over Indigo's own HTTP API (its v2 feeds refuse them): `POST
    /// /v2/api/command` with the API key, only to where the key is bound.
    private func tagLibraryCommand(_ body: [String: Any]) async throws {
        guard isConnected, let base = webBase else { throw TagError.notConnected }
        var request = URLRequest(url: base.appending(path: "v2/api/command"), timeoutInterval: 20)
        request.httpMethod = "POST"
        guard let grant = settings.keyGrant else { throw TagError.notConnected }
        guard grant.authorize(&request) else { throw TagError.refused(grant.refusal(for: base)) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.http.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200, reply?["success"] != nil else {
            var why = reply?["error"] as? String ?? "HTTP \(status)"
            if let errors = reply?["validationErrors"] as? [String: Any] {
                why += " (" + errors.map { "\($0.key): \($0.value)" }.joined(separator: "; ") + ")"
            }
            if status == 401 || status == 403 { why = "it refused the API key" }
            throw TagError.refused(why)
        }
    }

    /// False when it couldn't be sent (not connected). `failed` is called when the sending went wrong after
    /// that, with the reason.
    @discardableResult
    public func updateVariable(_ id: Int, value: String, failed: @escaping @MainActor (String) -> Void = { _ in }) -> Bool {
        command(.variable, "indigo.variable.updateValue", objectId: id, parameters: ["value": value], failed: failed)
    }
}
