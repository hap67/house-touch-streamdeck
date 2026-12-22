import Foundation

/// One Indigo WebSocket feed (device-feed, variable-feed, …).
@MainActor
public final class FeedSocket {
    public let url: URL
    public var onMessage: @MainActor (JSONValue) -> Void = { _ in }
    public var onClose: @MainActor (Error?) -> Void = { _ in }

    private let grant: APIKeyGrant?
    private var task: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var closed = false
    /// Closed by `close()` (the store's reset, a newer connection), so a connect waiting on it stops.
    public var isClosed: Bool { closed }
    private var gotMessage = false
    private var firstMessageWaiter: CheckedContinuation<Bool, Never>?
    /// Why the feed failed to start or closed, in plain words (for the status screen).
    public private(set) var failure: String?
    /// The URL error code behind `failure`, when there was one (tells a server without TLS from one not there).
    public private(set) var failureCode: Int?

    private static let session = IndigoTrust.makeSession()

    /// `grant` is the API key with its binding: the key goes out only when the binding allows this URL's
    /// real host (round 4). Without that the feed isn't opened at all and fails at once.
    public init(url: URL, grant: APIKeyGrant?) {
        self.url = url
        self.grant = grant
    }

    /// Whether this feed's URL may carry the key, i.e. whether `open` will connect.
    public var keyAllowed: Bool { grant?.authorization(for: url) != nil }

    /// The handshake request: with the key, or nil when the key doesn't belong to this URL's host.
    nonisolated static func handshake(for url: URL, grant: APIKeyGrant?) -> URLRequest? {
        var request = URLRequest(url: url)
        guard let grant, grant.authorize(&request) else { return nil }
        return request
    }

    public func open() {
        guard let request = Self.handshake(for: url, grant: grant) else {
            // Never connect without the key, and never send it where it doesn't belong.
            failure = grant?.refusal(for: url) ?? "no API key"
            closed = true
            resolveFirstMessage(false)
            return
        }
        let task = Self.session.webSocketTask(with: request)
        // A full device refresh can be well over the 1 MB default.
        task.maximumMessageSize = 32 * 1024 * 1024
        self.task = task
        task.resume()

        receiveLoop = Task { [weak self] in
            await self?.runReceiveLoop(task)
        }
        // Keep the connection alive through the Reflector and home routers, and notice when it has died
        // without saying so (a router that drops it, the phone moving between networks). A pong can wait
        // behind a multi-megabyte refresh on a slow link, so a feed counts as dead only after two pings in
        // a row went unanswered with nothing at all received meanwhile (round-2 review, threading M1: one
        // late pong closed a healthy feed, the reconnect asked for the refresh again, and so on for ever).
        let monitor = FeedLiveness(
            interval: .seconds(25),
            ping: { [weak task] in
                guard let task else { return false }
                return await Self.ping(task, timeout: Self.pongTimeout)
            },
            lastReceived: { [weak self] in self?.lastProgress() },
            dead: { [weak self] in self?.pingFailed() })
        liveness = monitor
        monitor.start()
    }

    /// How long a ping may go unanswered before it counts as missed.
    public nonisolated static let pongTimeout: Double = 15
    /// When anything last arrived on this feed.
    public private(set) var lastReceived: Date?
    private var liveness: FeedLiveness?
    /// The feed was closed by the liveness rule (two pings missed with nothing heard), not by Indigo or the
    /// network saying so.
    public private(set) var closedByLiveness = false
    /// Bytes the connection had received when last looked at, and when that number last grew: part of a
    /// big message still on its way counts as hearing from Indigo (round 3, threading L4: on a very slow
    /// link a multi-megabyte refresh took longer than two pings, and the feed was closed mid-message).
    private var bytesSeen: Int64 = 0
    private var bytesGrew: Date?

    /// When anything last arrived: a whole message, or more bytes of one.
    func lastProgress() -> Date? {
        if let task {
            let count = task.countOfBytesReceived
            if count > bytesSeen {
                bytesSeen = count
                bytesGrew = Date()
            }
        }
        switch (lastReceived, bytesGrew) {
        case let (a?, b?): return max(a, b)
        case let (a, b): return a ?? b
        }
    }

    /// Sends a ping and waits for its pong: true when it came back in time.
    nonisolated static func ping(_ task: URLSessionWebSocketTask, timeout: Double) async -> Bool {
        let once = Once()
        return await withCheckedContinuation { continuation in
            task.sendPing { error in
                if once.claim() { continuation.resume(returning: error == nil) }
            }
            Task.detached {
                try? await Task.sleep(for: .seconds(timeout))
                if once.claim() { continuation.resume(returning: false) }
            }
        }
    }

    /// Whether the server answers a ping on this feed within `seconds`.
    func isAnswering(within seconds: Double) async -> Bool {
        guard let task, !closed else { return false }
        return await Self.ping(task, timeout: seconds)
    }

    /// Lets only the first of the pong and the timeout answer.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private func pingFailed() {
        guard !closed else { return }
        failure = "no answer to two pings in a row, and nothing else heard"
        closed = true
        closedByLiveness = true
        resolveFirstMessage(false)
        receiveLoop?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        onClose(URLError(.timedOut))
    }

    /// Sends a message; `failed` hears, in plain words, when it couldn't go out (so a tap that never
    /// reached Indigo can say so on screen, 16 November 2026).
    public func send(_ object: [String: Any], failed: @escaping @MainActor (String) -> Void = { _ in }) {
        guard let task, !closed else {
            failed("the connection had closed")
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            failed("the message couldn\u{2019}t be written")
            return
        }
        task.send(.string(text)) { error in
            guard let error else { return }
            let reason = error.localizedDescription
            print("Indigo send failed: \(reason)")
            Task { @MainActor in failed(reason) }
        }
    }

    /// Sends one message and waits until the connection has taken it: nil, or why it hasn't. Not Indigo's answer.
    public func sendAndWait(_ object: [String: Any]) async -> String? {
        guard let task, !closed else { return "the connection had closed" }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "the message couldn\u{2019}t be written" }
        do {
            try await task.send(.string(text))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Resolves true once the server sends a whole message, false on error or timeout. The wait is
    /// `timeout` seconds of silence: while bytes of a big first message keep arriving it goes on, up to
    /// `longest` seconds in all (round 3, threading L4: a full device refresh can take far longer than 5
    /// seconds on a slow link, and the probe gave up on a connection that was working).
    public func waitForFirstMessage(timeout: Double, longest: Double = 30) async -> Bool {
        if gotMessage { return true }
        if closed { return false }
        let started = Date()
        return await withCheckedContinuation { continuation in
            firstMessageWaiter = continuation
            Task { [weak self] in
                while true {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, !self.gotMessage, !self.closed, self.firstMessageWaiter != nil else { return }
                    let now = Date()
                    let quietSince = max(started, self.lastProgress() ?? started)
                    if FeedSocket.probeGivesUp(started: started, quietSince: quietSince, now: now,
                                               timeout: timeout, longest: longest) {
                        if self.failure == nil { self.failure = "no reply within \(Int(now.timeIntervalSince(started))) seconds" }
                        self.resolveFirstMessage(false)
                        return
                    }
                }
            }
        }
    }

    /// The probe's deadline: `timeout` seconds with nothing arriving, or `longest` seconds in all.
    nonisolated static func probeGivesUp(started: Date, quietSince: Date, now: Date, timeout: Double, longest: Double) -> Bool {
        now.timeIntervalSince(quietSince) >= timeout || now.timeIntervalSince(started) >= longest
    }

    public func close() {
        guard !closed else { return }
        closed = true
        resolveFirstMessage(false)
        receiveLoop?.cancel()
        liveness?.stop()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func runReceiveLoop(_ task: URLSessionWebSocketTask) async {
        do {
            while true {
                // Received and decoded off the main thread (a full device refresh is megabytes), then
                // handed over here (review, 18 November 2026).
                let value = try await Self.receiveDecoded(task)
                guard !closed else { return }
                lastReceived = Date()
                if let value {
                    resolveFirstMessage(true)
                    onMessage(value)
                }
            }
        } catch {
            guard !closed else { return }
            failure = Self.describe(error, response: task.response)
            failureCode = (error as NSError).domain == NSURLErrorDomain ? (error as NSError).code : nil
            closed = true
            resolveFirstMessage(false)
            liveness?.stop()
            onClose(error)
        }
    }

    /// The next message, decoded; nil for one that isn't JSON. Not tied to the main actor, so it runs
    /// on the shared pool.
    nonisolated private static func receiveDecoded(_ task: URLSessionWebSocketTask) async throws -> JSONValue? {
        let message = try await task.receive()
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let d): data = d
        @unknown default: return nil
        }
        return decodeMessage(data)
    }

    /// A feed message as JSON. Standard JSON first; only a message that fails is read again as JSON5,
    /// which lets a bare NaN or Infinity (as Python writes them) through, kept by `JSONValue` as null:
    /// otherwise one such state dropped the whole message, a full device refresh included. Not JSON5
    /// first: it refuses a "\u0000" escape that standard JSON reads (scrub C1, second review).
    nonisolated static func decodeMessage(_ data: Data) -> JSONValue? {
        if let value = try? JSONDecoder().decode(JSONValue.self, from: data) { return value }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        return try? decoder.decode(JSONValue.self, from: data)
    }

    /// How a refused API key starts its description; `IndigoStore` stops retrying on it.
    public static let keyRefusedPrefix = "API key refused"

    private static func describe(_ error: Error, response: URLResponse?) -> String {
        if let http = response as? HTTPURLResponse, http.statusCode >= 300 {
            switch http.statusCode {
            case 401, 403: return "\(keyRefusedPrefix) (HTTP \(http.statusCode))"
            default: return "server answered HTTP \(http.statusCode)"
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorCannotConnectToHost: return "connection refused"
            case NSURLErrorTimedOut: return "timed out"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "address not found"
            case NSURLErrorNotConnectedToInternet: return "no network"
            case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorSecureConnectionFailed, NSURLErrorCancelled:
                return "secure connection refused (\(ns.code))"
            default: break
            }
        }
        return "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
    }

    private func resolveFirstMessage(_ ok: Bool) {
        if ok { gotMessage = true }
        firstMessageWaiter?.resume(returning: ok)
        firstMessageWaiter = nil
    }
}

/// Decides from its pings when a feed has died without saying so (round-2 review, threading M1). Every
/// `interval` it pings; the feed is alive when the pong comes back, or when anything at all was received
/// since the ping before (a pong can wait behind a long refresh on a slow link). Only two misses in a row,
/// with nothing received across both, count as dead. The ping and the clock of the last message are
/// handed in, so tests can use stand-ins.
@MainActor
final class FeedLiveness {
    private let interval: Duration
    private let ping: @MainActor () async -> Bool
    private let lastReceived: @MainActor () -> Date?
    private let dead: @MainActor () -> Void
    private var task: Task<Void, Never>?
    /// Pings missed in a row, with nothing heard meanwhile.
    private(set) var missed = 0

    init(interval: Duration, ping: @escaping @MainActor () async -> Bool,
         lastReceived: @escaping @MainActor () -> Date?, dead: @escaping @MainActor () -> Void) {
        self.interval = interval
        self.ping = ping
        self.lastReceived = lastReceived
        self.dead = dead
    }

    func start() {
        task?.cancel()
        var checkpoint = Date()
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                let sent = Date()
                let answered = await self.ping()
                guard !Task.isCancelled else { return }
                let heard = (self.lastReceived() ?? .distantPast) >= checkpoint
                checkpoint = sent
                if self.record(answered: answered, heardSince: heard) {
                    self.dead()
                    return
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// One ping's outcome; true when the feed is now taken as dead.
    func record(answered: Bool, heardSince: Bool) -> Bool {
        if answered || heardSince {
            missed = 0
            return false
        }
        missed += 1
        return missed >= 2
    }
}
