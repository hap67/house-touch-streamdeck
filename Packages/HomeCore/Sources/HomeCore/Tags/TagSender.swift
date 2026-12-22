import Foundation
import Observation

/// What a tag can be told from the app. Never a toggle: with some on and some off it would have to guess.
public enum TagCommand: Equatable, Sendable {
    case on, off
    case brightness(Int)

    /// The plugin's word for it, and the level.
    var order: (String, Int?) {
        switch self {
        case .on: ("on", nil)
        case .off: ("off", nil)
        case .brightness(let level): ("brightness", min(max(level, 0), 100))
        }
    }

    public var busyWords: String {
        switch self {
        case .on: "Turning on\u{2026}"
        case .off: "Turning off\u{2026}"
        case .brightness(let level): "Setting \(level)%\u{2026}"
        }
    }
}

/// Turns every device with a tag on or off (`TagReach` says which).
///
/// **One request to the plugin when it can** (0.21.0 and later): the plugin sends the commands itself, so a phone
/// put away halfway leaves nothing half done, two people tapping send them once, and Indigo's log has one line
/// saying who. **Without it** (none, turned off, or older) each device's command goes straight to Indigo, as every
/// other tap in the app does, under the same rules; but only once the shared plans and names have been read from
/// this connection, since they may say that something named like a light is a shade. It stops at the first command
/// the connection doesn't take, and says how many went. A request that may have reached the plugin is never also
/// sent directly. Practice mode and the demo house only show the result.
///
/// **Taps:** the same button again is ignored while its run is still going out and for 10 seconds after (each would
/// put every command in Indigo's Z-Wave queue once more), but not after a failure; the other button always goes
/// through, and has the last word on every device, so a mistake can be taken back at once.
@MainActor
@Observable
public final class TagSender {
    public static let shared = TagSender()
    public static let busySeconds: Double = 10

    public enum Route: Equatable { case plugin, direct }

    public enum Outcome: Equatable {
        /// Nothing was done: already sent moments ago, no usable tag, or nothing to reach.
        case ignored
        case sent(Int)
        /// Some devices weren't switched, by name, or the plugin or connection said no.
        case failed(String)
    }

    private struct Key: Hashable {
        let selection: TagSelection
        let demo: Bool
    }

    private struct Sent {
        let command: TagCommand
        let serial: Int
        /// When the run ended; nil while it is still going out.
        var ended: Date?
    }

    private var sent: [Key: Sent] = [:]
    private var problems: [Key: String] = [:]
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private var latest: [Key: Int] = [:]
    /// Direct sends: the run with the last word on each device.
    @ObservationIgnored private var claims: [Int: Int] = [:]
    /// The command the plugin was said not to be there for, per choice of tags, and until when: only that one, tapped
    /// again, goes directly. The other button asks the plugin first, as it may be sending this one after all.
    @ObservationIgnored private var unavailable: [Key: (command: TagCommand, until: Date)] = [:]
    /// For tests: the clock, whether the shared names have been read, and the plugin's answer.
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var namesNotCurrent: (CompanionPlugin) -> String? = { HouseNames.shared.notCurrent($0) }
    @ObservationIgnored var askPlugin: ((TagCommand, TagSelection) async throws -> CompanionPlugin.TagReply)?

    init() {}

    /// The command still going out for this choice of tags, or nil.
    public func busy(_ selection: TagSelection, indigo: IndigoStore) -> TagCommand? {
        sent[Key(selection: selection, demo: indigo.isDemo)]?.command
    }

    /// What went wrong with the last command, in a few words, for a few seconds.
    public func problem(_ selection: TagSelection, indigo: IndigoStore) -> String? {
        problems[Key(selection: selection, demo: indigo.isDemo)]
    }

    /// Which way a command goes.
    public static func route(indigo: IndigoStore, plugin: CompanionPlugin) -> Route {
        if indigo.isDemo || indigo.settings.practiceMode { return .direct }     // faked there, nothing is sent
        return plugin.turnsTagsOnAndOff ? .plugin : .direct
    }

    @discardableResult
    public func send(_ command: TagCommand, to selection: TagSelection, indigo: IndigoStore, layout: LayoutStore,
                     plugin: CompanionPlugin) async -> Outcome {
        let key = Key(selection: selection, demo: indigo.isDemo)
        if let last = sent[key], last.command == command,
           last.ended.map({ now().timeIntervalSince($0) < Self.busySeconds }) ?? true { return .ignored }
        guard TagReach.problem(selection, indigo: indigo) == nil else { return .ignored }
        let fakes = indigo.isDemo || indigo.settings.practiceMode
        var route = Self.route(indigo: indigo, plugin: plugin)
        if route == .plugin, let last = unavailable[key], last.command == command, now() < last.until { route = .direct }

        serial += 1
        let mine = serial
        sent[key] = Sent(command: command, serial: mine)
        latest[key] = mine
        problems[key] = nil
        guard fakes || indigo.isConnected else {
            return fail(key, mine, words: "Not sent", say: "Not connected to Indigo, so that wasn\u{2019}t sent.", indigo)
        }
        guard route == .plugin else { return await direct(command, selection, key, mine, indigo, layout, plugin, fakes) }
        do {
            let reply: CompanionPlugin.TagReply
            if let askPlugin {
                reply = try await askPlugin(command, selection)
            } else {
                reply = try await plugin.tagDevices(command, selection)
            }
            let failed = reply.failed ?? []
            guard failed.isEmpty else {
                return fail(key, mine, words: "\(failed.count) not switched",
                            say: "Indigo couldn\u{2019}t switch \(failed.formatted(.list(type: .and))).", indigo)
            }
            unavailable[key] = nil
            finish(key, mine)
            return reply.repeat == true ? .ignored : .sent(reply.sent)
        } catch CompanionPlugin.PluginError.unavailable(let words) {
            // "Turned off" or "not installed" is usually Indigo's word, but the Reflector, or anything else between
            // here and there, can answer the same after the plugin was given the request. So it isn't sent a second
            // time by itself; tapping again is the person's own choice, and then goes directly.
            unavailable[key] = (command, now().addingTimeInterval(300))
            return fail(key, mine, words: "Not sent", say: "\(words) Tap again to send it straight to Indigo.", indigo)
        } catch where CompanionPlugin.neverReached(error) {
            // No connection was made, so nothing was done there. Unless the other button was tapped meanwhile.
            guard latest[key] == mine else { return .ignored }
            return await direct(command, selection, key, mine, indigo, layout, plugin, fakes)
        } catch {
            // No answer isn't a no: the plugin may have sent them.
            let unsure = error is URLError
            return fail(key, mine, words: unsure ? "No answer" : "Not sent",
                        say: unsure ? "The House Touch plugin didn\u{2019}t answer; some may have been switched."
                                    : error.localizedDescription, indigo)
        }
    }

    private func direct(_ command: TagCommand, _ selection: TagSelection, _ key: Key, _ mine: Int, _ indigo: IndigoStore,
                        _ layout: LayoutStore, _ plugin: CompanionPlugin, _ fakes: Bool) async -> Outcome {
        if !fakes {
            guard layout.hasReadPlan(indigo) else {
                let damaged = layout.unreadableLayers.contains(LayoutStore.variableName)
                return fail(key, mine, words: "Not sent", say: "Nothing was sent: it isn\u{2019}t known what each device is. "
                    + (damaged ? "The shared plan can\u{2019}t be read by this version of House Touch. Update the app."
                               : "This device is still reading the shared plan. Try again in a moment."), indigo)
            }
            if let why = namesNotCurrent(plugin) {
                return fail(key, mine, words: "Not sent", say: "Nothing was sent: it isn\u{2019}t known what each device is. \(why)", indigo)
            }
        }
        let devices = TagReach.find(selection, indigo: indigo, layout: layout.layout).reached
        guard !devices.isEmpty else {
            sent[key] = nil
            return .ignored
        }
        for device in devices { claims[device.id] = mine }
        var count = 0
        for device in devices where claims[device.id] == mine {
            let problem: String?
            switch command {
            case .brightness(let level) where indigo.devices[device.id]?.kind == .dimmer:
                problem = await indigo.deliver("indigo.dimmer.setBrightness", to: device.id,
                                               parameters: ["value": min(max(level, 0), 100)])
            case .off, .brightness(...0):
                problem = await indigo.deliver("indigo.device.turnOff", to: device.id)
            case .on, .brightness:
                problem = await indigo.deliver("indigo.device.turnOn", to: device.id)
            }
            if let problem {
                return fail(key, mine, words: "\(count) of \(devices.count) sent",
                            say: "Only \(count) of \(devices.count) commands went to Indigo, up to \u{201C}\(device.name)\u{201D} (\(problem)). Try again.",
                            indigo)
            }
            count += 1
        }
        finish(key, mine)
        return .sent(count)
    }

    /// The run has ended: the same button does nothing for a few more seconds.
    private func finish(_ key: Key, _ mine: Int) {
        guard sent[key]?.serial == mine else { return }
        sent[key]?.ended = now()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.busySeconds))
            guard let self, self.sent[key]?.serial == mine else { return }
            self.sent[key] = nil
        }
    }

    /// Says so on the widget and in the status band, and lets the same button be tapped again.
    private func fail(_ key: Key, _ mine: Int, words: String, say: String, _ indigo: IndigoStore) -> Outcome {
        indigo.reportCommandProblem(say)
        guard sent[key]?.serial == mine else { return .failed(words) }
        sent[key] = nil
        problems[key] = words
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.busySeconds))
            // A newer command has cleared it, and may have left a problem of its own.
            guard let self, self.latest[key] == mine else { return }
            self.problems[key] = nil
        }
        return .failed(words)
    }
}

extension CompanionPlugin {
    /// The plugin's answer to `tag_devices`.
    public struct TagReply: Decodable, Equatable, Sendable {
        public struct Device: Decodable, Equatable, Sendable { public let id: Int; public let name: String }
        public struct LeftOut: Decodable, Equatable, Sendable {
            public let id: Int; public let name: String; public let why: String; public let reason: String
        }
        public let sent: Int
        public let `repeat`: Bool?
        public let failed: [String]?
        public let devices: [Device]?
        public let leftOut: [LeftOut]?

        public var reach: TagReach {
            TagReach(reached: (devices ?? []).map { .init(id: $0.id, name: $0.name) },
                     leftOut: (leftOut ?? []).map { .init(id: $0.id, name: $0.name, why: $0.why, reason: $0.reason) })
        }
    }

    /// The plugin takes a tag's On and Off from the app (0.21.0 and later).
    public var turnsTagsOnAndOff: Bool { Self.version(status?.plugin, atLeast: [0, 21, 0]) }

    nonisolated static func version(_ version: String?, atLeast wanted: [Int]) -> Bool {
        guard let version else { return false }
        let parts = version.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let have = parts + Array(repeating: 0, count: max(0, wanted.count - parts.count))
        return !have.lexicographicallyPrecedes(wanted)
    }

    /// Asks the plugin to send a command to everything a tag may reach; with `dry`, only what that would be.
    public func tagDevices(_ command: TagCommand, _ selection: TagSelection, dry: Bool = false) async throws -> TagReply {
        let (data, status) = try await request("tag_devices", body: Self.tagBody(command, selection, dry: dry))
        try check(data, status)
        return try JSONDecoder().decode(TagReply.self, from: data)
    }

    nonisolated static func tagBody(_ command: TagCommand, _ selection: TagSelection, dry: Bool) -> [String: Any] {
        var body: [String: Any] = ["tags": selection.tags, "match": selection.matchAll ? "all" : "any",
                                   "except": selection.except, "command": command.order.0, "dry": dry]
        if let level = command.order.1 { body["level"] = level }
        return body
    }
}
