import Foundation

/// Can House Touch turn an LG TV on? The plugin's wake test and same-network check (test notes 22 to 29,
/// November 2026). Kept in its own file so the A/V work in CompanionPlugin.swift isn't touched.
extension CompanionPlugin {

    public struct TVWakeResult: Decodable, Equatable {
        /// "woke", "didntWake", "stillOn", "noAddress" or "notSent".
        public let result: String
        /// The plugin's own plain words for it.
        public let message: String
        public let seconds: Double

        public init(result: String, message: String, seconds: Double) {
            self.result = result
            self.message = message
            self.seconds = seconds
        }

        public var worked: Bool { result == "woke" }
        /// Didn't wake although the packet went out: the setting, or a separate network.
        public var failed: Bool { result == "didntWake" }
    }

    public struct TVNetwork: Decodable, Equatable {
        /// nil when it can't be told (then nothing is said).
        public let sameNetwork: Bool?
        public let interface: String
        public let message: String

        public init(sameNetwork: Bool?, interface: String, message: String) {
            self.sameNetwork = sameNetwork
            self.interface = interface
            self.message = message
        }
    }

    /// What the plugin says about a wake test: still running, or done with its result.
    private struct TVWakeProgress: Decodable {
        /// "running", "done" or "idle" (none asked for).
        let state: String
    }

    /// Sends the TV the wake-up packet (nothing else) and waits up to about 20 seconds for it to come on.
    /// Give the device ID, or the address of a TV just added. The plugin runs the test on its own thread:
    /// this starts it, then asks every second, for at most `limit` seconds.
    public func tvWakeTest(device: Int? = nil, address: String? = nil, limit: Int = 30) async throws -> TVWakeResult {
        var body: [String: Any] = ["action": "start"]
        if let device { body["device"] = device }
        if let address { body["address"] = address }
        let (started, startStatus) = try await request("tv_wake_test", body: body)
        try check(started, startStatus)
        body["action"] = "poll"
        for _ in 0..<limit {
            try await Task.sleep(for: .seconds(1))
            let (data, status) = try await request("tv_wake_test", body: body)
            try check(data, status)
            let progress = try JSONDecoder().decode(TVWakeProgress.self, from: data)
            switch progress.state {
            case "done": return try JSONDecoder().decode(TVWakeResult.self, from: data)
            case "running": continue
            default: throw TVWakeError.lost
            }
        }
        throw TVWakeError.tooLong
    }

    public enum TVWakeError: LocalizedError {
        case tooLong, lost
        public var errorDescription: String? {
            switch self {
            case .tooLong: return "The Indigo Mac didn\u{2019}t finish the test in time. Try again."
            case .lost: return "The Indigo Mac lost track of the test (it may have restarted). Try again."
            }
        }
    }

    /// Whether the TV is on a network the Indigo Mac has an interface on.
    public func tvNetwork(device: Int? = nil, address: String? = nil) async throws -> TVNetwork {
        var query: [String: String] = [:]
        if let device { query["device"] = String(device) }
        if let address { query["address"] = address }
        let (data, status) = try await request("tv_network", query: query)
        try check(data, status)
        return try JSONDecoder().decode(TVNetwork.self, from: data)
    }
}
