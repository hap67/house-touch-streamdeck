import Foundation
import Observation

/// What the plugin says about one person's notifications through Prowl. The key itself is never in it.
public struct ProwlStatus: Decodable, Equatable, Sendable {
    public struct Test: Decodable, Equatable, Sendable {
        public let state: String
        public let words: String
        public var sending: Bool { state == "sending" }
    }

    /// Messages since midnight UTC, and how many Prowl delivers in a day.
    public struct Today: Decodable, Equatable, Sendable {
        public let sent: Int
        public let limit: Int
        public var usedUp: Bool { sent >= limit }
    }

    /// An admin's change of the key, until the person saves one of their own.
    public struct KeyNote: Decodable, Equatable, Sendable {
        public let what: String
        public let at: Double
    }

    public let profile: UUID
    public let keySet: Bool
    public let on: Bool
    public let choices: AlertChoices
    /// Why nothing arrives, in the plugin's words.
    public let problem: String?
    public let lastSent: Double?
    public let test: Test?
    public let paid: Bool?
    public let today: Today?
    /// That the day's messages run short, in the plugin's words.
    public let notice: String?
    public let keyNote: KeyNote?

    public var keyNoteWords: String? {
        guard let keyNote else { return nil }
        let date = Date(timeIntervalSince1970: keyNote.at).formatted(date: .long, time: .shortened)
        switch keyNote.what {
        case "removed": return "An admin removed the key on \(date)."
        case "replaced": return "An admin replaced this key on \(date)."
        default: return "An admin set this key on \(date)."
        }
    }

    /// What VoiceOver is told when this comes after `old`: a test's result, or something that has gone wrong.
    public func news(since old: ProwlStatus?) -> String? {
        guard let old, old.profile == profile else { return nil }
        if let test, test != old.test, !test.sending { return test.words }
        if let problem, problem != old.problem { return problem }
        if let notice, (today?.usedUp == true) != (old.today?.usedUp == true) { return notice }
        return nil
    }
}

extension CompanionPlugin {
    /// The plugin can send through Prowl (0.23.0 and later).
    public var sendsToProwl: Bool { Self.version(status?.plugin, atLeast: [0, 23, 0]) }

    func prowlStatus(_ profile: UUID) async throws -> ProwlStatus {
        try await prowl("notify", query: ["profile": profile.uuidString])
    }

    func prowlSave(_ profile: UUID, _ change: ProwlStore.Change) async throws -> ProwlStatus {
        var body: [String: Any] = ["profile": profile.uuidString]
        switch change {
        case .key(let key): body["key"] = key
        case .removeKey: body["removeKey"] = true
        case .on(let on): body["on"] = on
        case .paid(let paid): body["paid"] = paid
        case .choices(let choices): body["choices"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(choices))
        }
        return try await prowl("notify_save", body: body)
    }

    func prowlTest(_ profile: UUID) async throws -> ProwlStatus {
        try await prowl("notify_test", body: ["profile": profile.uuidString])
    }

    private func prowl(_ action: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> ProwlStatus {
        let (data, status) = try await request(action, query: query, body: body)
        try check(data, status)
        return try JSONDecoder().decode(ProwlStatus.self, from: data)
    }
}

/// One person's notifications through Prowl, for the page that shows them. Nothing is kept on the device: not the
/// choices, which the plugin has, and least of all the key, which goes straight to it.
@MainActor @Observable
public final class ProwlStore {
    public enum Change: Equatable {
        case key(String), removeKey, on(Bool), paid(Bool), choices(AlertChoices)
    }

    /// How it talks to the plugin; a stand-in in tests.
    struct Plugin {
        var read: (UUID) async throws -> ProwlStatus
        var save: (UUID, Change) async throws -> ProwlStatus
        var test: (UUID) async throws -> ProwlStatus
    }

    public enum Outcome: Equatable { case done, failed, needsPIN }

    public private(set) var status: ProwlStatus?
    public private(set) var problem: String?
    public private(set) var working = false

    @ObservationIgnored private var talk: Plugin?
    @ObservationIgnored private var person: UUID?
    @ObservationIgnored private let pause: Duration

    public init() { pause = .seconds(1) }

    init(_ talk: Plugin, pause: Duration = .zero) {
        self.talk = talk
        self.pause = pause
    }

    /// Nil when Prowl can be set up in this house, else why not.
    public static func unavailable(indigo: IndigoStore, plugin: CompanionPlugin) -> String? {
        if indigo.isDemo { return "Not in the demo house: nothing is sent from here." }
        guard indigo.isConnected else { return "Not connected to Indigo." }
        guard plugin.isAvailable else {
            return "This needs the companion plugin, 0.23.0 or later, on the Indigo Mac. It isn\u{2019}t installed or isn\u{2019}t running."
        }
        guard plugin.sendsToProwl else {
            return "This needs the companion plugin 0.23.0 or later. The Indigo Mac has \(plugin.status?.plugin ?? "an older one")."
        }
        return nil
    }

    /// Said under the field for the key. `host`: what this device is connected to, which may be the Reflector.
    public static func whereTheKeyGoes(host: String, route: IndigoRoute) -> String {
        (route == .reflector ? "Sent through \(host) to the Indigo Mac" : "Sent to the Indigo Mac, \(host),")
            + " and kept only there. Nobody can read it back."
    }

    /// Shows one person's, read from the plugin.
    public func show(_ person: UUID?, plugin: CompanionPlugin) async {
        if talk == nil {
            talk = Plugin(read: { try await plugin.prowlStatus($0) }, save: { try await plugin.prowlSave($0, $1) },
                          test: { try await plugin.prowlTest($0) })
        }
        if self.person != person {
            self.person = person
            status = nil
            problem = nil
        }
        guard let person else { return }
        await run(person) { try await $0.read(person) }
    }

    @discardableResult
    public func save(_ change: Change) async -> Outcome {
        guard let person else { return .failed }
        return await run(person) { try await $0.save(person, change) }
    }

    /// Asks for a test message, then for what became of it.
    @discardableResult
    public func sendTest() async -> Outcome {
        guard let person else { return .failed }
        let asked = await run(person) { try await $0.test(person) }
        guard asked == .done else { return asked }
        for _ in 0..<60 where status?.test?.sending == true {
            do { try await Task.sleep(for: pause) } catch { return .failed }
            guard self.person == person else { return .failed }
            guard await run(person, { try await $0.read(person) }) == .done else { return .failed }
        }
        return .done
    }

    @discardableResult
    private func run(_ person: UUID, _ ask: (Plugin) async throws -> ProwlStatus) async -> Outcome {
        guard let talk else { return .failed }
        working = true
        defer { working = false }
        do {
            let answer = try await ask(talk)
            guard self.person == person, answer.profile == person else { return .failed }
            status = answer
            problem = nil
            return .done
        } catch is CancellationError {
            return .failed
        } catch let error as URLError where error.code == .cancelled {
            return .failed
        } catch CompanionPlugin.PluginError.refused(status: 401, _) {
            return .needsPIN
        } catch {
            if self.person == person { problem = error.localizedDescription }
            return .failed
        }
    }
}
