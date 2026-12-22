import AppKit
import Network
import IndigoHomeCore

/// Gets the connection to Indigo back quickly: at once when the Mac wakes or the network returns, without waiting out an
/// old pause. The store's own growing pauses apply otherwise.
@MainActor
final class Link {
    private let indigo: IndigoStore
    private var monitor: NWPathMonitor?
    private var observer: NSObjectProtocol?
    private var lastPath: String?
    /// Quick tries go on until here, and then the store's growing pauses take over.
    private var hurryUntil = Date.distantPast
    private var hurryTries = 0
    /// Tries a waiting press gave up on because nothing came back: each gets longer than the one before.
    private var givenUp = 0
    private var retry: Task<Void, Never>?
    private var lastStart = Date.distantPast
    private var connectedAt: Date?
    private var lastWake = Date.distantPast
    private var wasConnected = false
    /// Called when what was known about the connection being alive no longer holds.
    var doubted: () -> Void = {}

    init(indigo: IndigoStore) { self.indigo = indigo }

    func start() {
        indigo.opensExtraFeeds = false
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wokeUp() }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let now = path.status == .satisfied
                ? "up " + path.availableInterfaces.map(\.name).joined(separator: ",") + " " + path.gateways.map { "\($0)" }.joined(separator: ",") : "down"
            Task { @MainActor in self?.pathChanged(now) }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor
        indigo.resume()
        lastStart = Date()
    }

    /// The Mac woke, as macOS or Stream Deck says (both do, within a moment): the old connection is taken as dead.
    func wokeUp() {
        doubted()
        hurryTries = 0
        givenUp = 0
        hurry()
        let again = Date().timeIntervalSince(lastWake) < 5
        lastWake = Date()
        if Date().timeIntervalSince(lastStart) < 1, indigo.state == .connecting { return }
        // The second word of the same waking: the connection made since the first is kept, if it answers.
        guard again, indigo.isConnected else { return connect() }
        Task { if await !indigo.isAnswering(.device, within: 0.6) { connect() } }
    }

    private func pathChanged(_ path: String) {
        defer { lastPath = path }
        guard let lastPath, path != lastPath, path != "down" else { return }
        doubted()
        hurry()
        guard indigo.isConnected else { return connect() }
        // Still up, perhaps: another network was joined, or one left. Only a dead connection is replaced.
        Task { if await !indigo.isAnswering(.device, within: 1) { connect() } }
    }

    /// A press while the connection is away: a try now instead of at the end of a pause, and instead of one that has been
    /// silent for a while.
    func pressWaits() {
        guard !indigo.isConnected, Date().timeIntervalSince(lastStart) > 0.25 else { return }
        hurry()
        let heard = indigo.lastHeard ?? .distantPast
        guard indigo.state == .connecting else { return connect() }
        if heard < lastStart, Date().timeIntervalSince(lastStart) > 0.8 * Double(givenUp + 1) {
            givenUp += 1
            connect()
        }
    }

    /// The connection turned out to be dead.
    func lost() {
        hurry()
        connect()
    }

    /// Call after every change of the connection's state.
    func stateChanged() {
        if indigo.isConnected {
            if !wasConnected { connectedAt = Date() }
            wasConnected = true
            givenUp = 0
            retry?.cancel()
            retry = nil
            return
        }
        if wasConnected {
            wasConnected = false
            // One that had been up for a while and dropped (Indigo's web server restarted): worth a quick try or two.
            if let connectedAt, Date().timeIntervalSince(connectedAt) > 10 { hurry(for: 6) }
        }
        guard case .offline = indigo.state, retry == nil, mayRetry, Date() < hurryUntil else { return }
        hurryTries += 1
        let pause = hurryTries <= 20 ? 0.25 : 1
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            if !self.indigo.isConnected, self.indigo.state != .connecting { self.connect() }
        }
    }

    /// A refused key, a changed certificate or a missing setting needs a person, not more tries.
    private var mayRetry: Bool {
        !indigo.keyRefused && indigo.certificateMismatch == nil && indigo.settings.keyNotForHere == nil
            && indigo.settings.keyGrant != nil && !indigo.settings.endpoints().isEmpty
    }

    private func hurry(for seconds: Double = 30) {
        if Date() >= hurryUntil { hurryTries = 0 }
        hurryUntil = max(hurryUntil, Date().addingTimeInterval(seconds))
    }

    private func connect() {
        guard mayRetry else { return }
        retry?.cancel()
        retry = nil
        lastStart = Date()
        indigo.reconnectNow()
    }
}
