import Foundation
import Observation

/// Keeper's checks and what was last found, for the page that shows them. Nothing is kept on the device: the page reads
/// them when it opens, and a change is saved at once or not at all, so there is never an old copy to settle later.
/// The demo house has its own (`DemoKeeper`).
@MainActor @Observable
public final class KeeperStore {
    /// How it talks to the plugin; a stand-in in tests.
    struct Plugin {
        var read: () async throws -> (version: Int, json: String)
        var results: () async throws -> CompanionPlugin.KeeperReply
        var save: (_ json: String, _ base: Int) async throws -> CompanionPlugin.SaveResult
        var preview: (KeeperCheck) async throws -> KeeperPreview
    }

    public private(set) var checks: [KeeperCheck] = []
    public private(set) var results: [KeeperResult] = []
    /// Why Keeper can't act, in the plugin's words.
    public private(set) var actingWords = DemoKeeper.actingWords
    /// What went wrong with the last read or save.
    public private(set) var problem: String?
    /// The checks have been read, so they can be changed.
    public private(set) var loaded = false
    public private(set) var saving = false

    @ObservationIgnored private var document: KeeperDocument?
    @ObservationIgnored private var version = 0
    @ObservationIgnored private var talk: Plugin?
    @ObservationIgnored private var demo: DemoKeeper?

    public init() {}

    init(_ talk: Plugin) { self.talk = talk }

    /// The house the page belongs to. Nil when it can be used, else why not.
    public func use(indigo: IndigoStore, layout: LayoutStore, plugin: CompanionPlugin) -> String? {
        if indigo.isDemo {
            demo = DemoKeeper(indigo: indigo, layout: layout)
            return nil
        }
        guard indigo.isConnected else { return "Not connected to Indigo." }
        guard plugin.keepsChecks else {
            return "Keeper needs the House Touch plugin 0.22.0 or later on the Indigo Mac."
        }
        talk = Plugin(read: { try await plugin.doc(kind: "keeper", id: "all") },
                      results: { try await plugin.keeperResults() },
                      save: { try await plugin.saveDoc(kind: "keeper", id: "all", json: $0, baseVersion: $1) },
                      preview: { try await plugin.keeperPreview($0) })
        return nil
    }

    public func result(_ check: KeeperCheck) -> KeeperResult? { results.first { $0.check == check.id } }

    /// Reads the checks and the last results.
    public func load() async {
        if let demo {
            checks = DemoKeeper.checks
            results = checks.map(demo.result)
            loaded = true
            return
        }
        guard let talk, !saving else { return }
        do {
            let (version, json) = try await talk.read()
            let found = try await talk.results()
            guard !saving, version >= self.version || !loaded else { return }      // a save finished meanwhile
            try take(json, version)
            results = found.checks
            actingWords = found.fix.why
            problem = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func take(_ json: String, _ version: Int) throws {
        let read: KeeperDocument
        do { read = try KeeperDocument(json: json) } catch {
            loaded = false
            throw CompanionPlugin.PluginError.server("The stored checks can\u{2019}t be read.")
        }
        document = read
        checks = read.checks
        self.version = version
        loaded = true
    }

    /// Adds or changes a check. `from` is the copy the change was made on (nil for a new check). Nil when it is saved,
    /// else why it isn't.
    public func save(_ check: KeeperCheck, from: KeeperCheck?) async -> String? {
        await change(from) { checks in
            if let index = checks.firstIndex(where: { $0.id == check.id }) { checks[index] = check } else { checks.append(check) }
        }
    }

    public func delete(_ check: KeeperCheck) async -> String? {
        await change(check) { checks in checks.removeAll { $0.id == check.id } }
    }

    /// Makes one change on the newest checks and saves them. When someone else saved meanwhile, the change is made again
    /// on theirs, unless they changed the same check: then theirs stays and the person is told.
    private func change(_ from: KeeperCheck?, _ edit: (inout [KeeperCheck]) -> Void) async -> String? {
        if demo != nil {
            edit(&DemoKeeper.checks)
            await load()
            return nil
        }
        guard let talk, loaded, !saving else { return saving ? "Still saving the last change." : "The checks haven\u{2019}t been read yet." }
        saving = true
        defer { saving = false }
        do {
            for _ in 0..<3 {
                guard var next = document else { break }
                if let from, next.checks.first(where: { $0.id == from.id }) != from {
                    return "Someone else changed this check meanwhile. Theirs is kept."
                }
                edit(&next.checks)
                let json = try next.json
                switch try await talk.save(json, version) {
                case .saved(let version):
                    try take(json, version)
                    return nil
                case .conflict(let version, let json):
                    try take(json, version)
                case .kept(let version, let json, let reason):
                    try take(json, version)
                    return reason
                }
            }
            return "Someone else kept changing the checks at the same time. Try again."
        } catch {
            return error is URLError ? "The plugin didn\u{2019}t answer, so it isn\u{2019}t certain that was saved." : error.localizedDescription
        }
    }

    /// What a check covers and would say now.
    public func preview(_ check: KeeperCheck) async throws -> KeeperPreview {
        if let demo { return demo.preview(check) }
        guard let talk else { throw CompanionPlugin.PluginError.notConnected }
        return try await talk.preview(check)
    }
}

extension CompanionPlugin {
    public struct KeeperReply: Decodable, Equatable, Sendable {
        public struct Fix: Decodable, Equatable, Sendable { public let available: Bool; public let why: String }
        public let version: Int
        public let fix: Fix
        public let checks: [KeeperResult]
    }

    /// The plugin has Keeper (0.22.0 and later).
    public var keepsChecks: Bool { Self.version(status?.plugin, atLeast: [0, 22, 0]) }

    func keeperResults() async throws -> KeeperReply {
        let (data, status) = try await request("keeper")
        try check(data, status)
        return try JSONDecoder().decode(KeeperReply.self, from: data)
    }

    func keeperPreview(_ check: KeeperCheck) async throws -> KeeperPreview {
        let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(check.raw))
        let (data, status) = try await request("keeper_preview", body: ["check": raw])
        try self.check(data, status)
        return try JSONDecoder().decode(KeeperPreview.self, from: data)
    }
}
