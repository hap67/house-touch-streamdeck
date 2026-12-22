import Foundation
import CoreGraphics
import ImageIO
import Observation

/// Has the Indigo Mac look for the walls in a picture ("Find Walls"; plugin 0.24.0, `plan_finder_jobs.py`).
///
/// The picture is of somebody's house and goes nowhere else. So the person is asked first (the view), it is sent once to
/// the plugin, which keeps it in memory only while it reads it, and the plugin is told when the answer has come or isn't
/// wanted. The work is named here, so that asking again after a dropped connection finds the same work.
@MainActor
@Observable
public final class PlanFinding {
    public enum State: Equatable, Sendable {
        case sending, settingUp, working
        /// The connection dropped. The Indigo Mac works on; this asks again.
        case waiting
        /// The answer is here, and the names and sizes written in the picture are being read on this device.
        case reading

        public var words: String {
            switch self {
            case .sending: return "Sending the picture to the Indigo Mac\u{2026}"
            case .settingUp: return "The Indigo Mac is setting up for this, the first time only. It can take some minutes\u{2026}"
            case .working: return "Looking for walls, doors and windows\u{2026}"
            case .waiting: return "Waiting for the connection to the Indigo Mac\u{2026}"
            case .reading: return "Reading the names and sizes\u{2026}"
            }
        }
    }

    /// How the plugin is asked; replaceable in tests.
    public struct Link {
        /// The request's name, its query, and the body of one that sends something.
        var ask: @MainActor (String, [String: String], [String: Any]?) async throws -> (Data, Int)
        var check: @MainActor (Data, Int) throws -> Void
        var pause: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        var now: @MainActor () -> Date = Date.init
        /// Reads the words in the picture, on this device.
        var words: @Sendable (Data) async -> [PlanWord] = { await PlanWord.read($0) }

        init(ask: @escaping @MainActor (String, [String: String], [String: Any]?) async throws -> (Data, Int),
             check: @escaping @MainActor (Data, Int) throws -> Void) {
            self.ask = ask
            self.check = check
        }

        public init(_ plugin: CompanionPlugin) {
            ask = { try await plugin.request($0, query: $1, body: $2) }
            check = { try plugin.check($0, $1) }
        }
    }

    enum Failed: LocalizedError {
        case lost, tooLong, noConnection
        case said(String)

        var errorDescription: String? {
            switch self {
            case .lost: return "The Indigo Mac lost track of the picture (it may have restarted, or this device was away for too long). Try again."
            case .tooLong: return "The Indigo Mac didn\u{2019}t finish in time. Try again, or crop the picture to just the plan."
            case .noConnection: return "The Indigo Mac couldn\u{2019}t be reached. Try again when this device is connected."
            case .said(let words): return words
            }
        }
    }

    public internal(set) var state = State.sending

    static let askEvery = 1.5
    /// How long, and how often, without any answer before giving up.
    static let mostWaiting = 180.0
    static let leastTries = 5
    /// The end in any case: awake, three minutes are about 120 tries.
    static let mostTries = 200
    /// One round of asking is never this long (a request is given up after 60 seconds) unless the device slept, and then
    /// it counts for nothing.
    static let longestRound = 90.0
    /// How often an error without a reason is taken for the Reflector's or Indigo's own, and tried again.
    static let mostGatewayErrors = 4
    /// Reading a picture takes the plugin 5 minutes at most, the first setup 20.
    static let mostWorking = 26 * 60.0

    private struct Reply: Decodable {
        let state: String
        let message: String?
        let found: JSONValue?
    }

    private let link: Link
    private let job = UUID().uuidString

    init(_ link: Link) { self.link = link }

    /// Sends the picture and waits for what was found. Canceling the task stops the work on the Indigo Mac too.
    func find(_ picture: Data) async throws -> FoundPlan {
        do {
            let found = try await ask(picture)
            forget()
            return try FoundPlan.read(found)
        } catch {
            forget()
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private struct GatewayError: Error {}

    /// Stops the work, or lets the plugin forget the answer. Not awaited, and not part of a canceled task.
    private func forget() {
        let link = link, job = job
        Task { _ = try? await link.ask("plan_find_stop", [:], ["job": job]) }
    }

    private func ask(_ picture: Data) async throws -> JSONValue {
        let body: [String: Any] = ["job": job, "picture": picture.base64EncodedString()]
        var taken = false, starts = 0, gatewayErrors = 0
        // How long the Indigo Mac has had it, and how long and how often there has been no answer, all in a row.
        var worked = 0.0, waited = 0.0, failures = 0, round = link.now()
        func answered(_ data: Data, _ status: Int) throws {
            if (502...504).contains(status), gatewayErrors < Self.mostGatewayErrors,
               ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String == nil {
                gatewayErrors += 1
                throw GatewayError()
            }
            try link.check(data, status)
            gatewayErrors = 0
        }
        while true {
            try Task.checkCancellation()
            var failed = false
            do {
                let (data, status) = taken || starts > 0 ? try await link.ask("plan_found", ["job": job], nil) : (Data(), 404)
                if status == 404 {
                    // Never begun, so far as the plugin knows: the start was lost, or the plugin has been restarted.
                    guard !taken, starts < 4 else { throw taken ? Failed.lost : Failed.noConnection }
                    starts += 1
                    state = .sending
                    let (data, status) = try await link.ask("plan_find", [:], body)
                    try answered(data, status)
                    taken = true
                    worked = 0
                    if let found = try take(data) { return found }
                } else {
                    try answered(data, status)
                    taken = true
                    if let found = try take(data) { return found }
                }
            } catch let error where error is GatewayError || Self.mayComeBack(error) {
                try Task.checkCancellation()
                failed = true
                state = .waiting
            }
            let now = link.now(), passed = now.timeIntervalSince(round), took = (0...Self.longestRound).contains(passed) ? passed : 0
            round = now
            worked += took
            // From the first failure on.
            waited = failed && failures > 0 ? waited + took : 0
            failures = failed ? failures + 1 : 0
            guard failures < Self.leastTries || waited < Self.mostWaiting && failures < Self.mostTries else { throw Failed.noConnection }
            guard worked < Self.mostWorking else { throw Failed.tooLong }
            try await link.pause(Self.askEvery)
        }
    }

    /// An answer: what was found, nil while there is more to wait for.
    private func take(_ data: Data) throws -> JSONValue? {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw FoundPlan.Problem.unreadable }
        switch reply.state {
        case "done":
            guard let found = reply.found else { throw FoundPlan.Problem.unreadable }
            return found
        case "failed": throw Failed.said(reply.message ?? "The picture couldn\u{2019}t be read on the Indigo Mac.")
        case "settingUp": state = .settingUp
        default: state = .working
        }
        return nil
    }

    /// The connection's faults, not the plugin's answers. The certificate and the key are not waited for.
    static func mayComeBack(_ error: Error) -> Bool {
        if case .notConnected? = error as? CompanionPlugin.PluginError { return true }
        guard let error = error as? URLError else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed,
                .notConnectedToInternet, .internationalRoamingOff, .callIsActive, .dataNotAllowed, .badServerResponse].contains(error.code)
    }

    // MARK: The picture

    /// The longer side of the picture sent: more than the finder looks at, far less than a photo.
    nonisolated static let longest = 2400
    nonisolated static let mostBytes = 6_000_000

    /// The picture as it is sent: smaller, the right way up, and without anything else a photo's file holds (where and when
    /// it was taken).
    nonisolated static func toSend(_ picture: Data) -> Data? {
        guard let image = FloorplanImageLoader.downscaled(picture, maxPixels: longest) else { return nil }
        if let png = FloorplanImageLoader.encode(image, type: "public.png"), png.count <= mostBytes { return png }
        return FloorplanImageLoader.encode(image, type: "public.jpeg", quality: 0.85)
    }

    /// The picture turned about its middle, `degrees` clockwise, as large as before and with white corners: how the finder
    /// read it.
    nonisolated static func turned(_ picture: Data, by degrees: Double) -> Data? {
        guard let image = FloorplanImageLoader.downscaled(picture, maxPixels: 100_000),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(box)
        context.interpolationQuality = .high
        context.translateBy(x: box.midX, y: box.midY)
        // This context runs up from the bottom left, where turning by a negative angle is clockwise.
        context.rotate(by: -degrees * .pi / 180)
        context.translateBy(x: -box.midX, y: -box.midY)
        context.draw(image, in: box)
        return context.makeImage().flatMap { FloorplanImageLoader.encode($0, type: "public.png") }
    }
}

extension CompanionPlugin {
    /// 0.24.0 can look for walls in a picture.
    public var findsWalls: Bool { Self.version(status?.plugin, atLeast: [0, 24, 0]) }
}
