import Foundation
import Observation

/// The companion plugin's optional modules (plugin `modules.py`; owner's spec of 18 November 2026): parts of
/// the plugin that wrap equipment, which each household turns on ("House Touch's built-in") or off ("Another
/// plugin or none"). Other developers' plugins make ordinary Indigo devices, which the app uses anyway.
/// Shades and Shade Keeper, stylized plans, sensor history, alerts, people and schedules are not modules.
///
/// The plugin publishes `"modules": {"chosen": Bool, "states": {id: state}}` in `indigo_home_changes`; an
/// older plugin publishes nothing, and then everything counts as on and nothing is asked.
public enum PluginModuleID {
    public static let media = "media"
    public static let hvac = "hvac"
}

/// One module as the plugin's `modules` request lists it.
public struct PluginModule: Identifiable, Decodable, Equatable {
    public let id: String
    public let name: String
    public let summary: String
    /// "on", "off", "unchosen" (not chosen yet: off until an admin chooses), "later" (coming later),
    /// "missing" (its code isn't in this copy of the plugin).
    public var state: String
    public let available: Bool
    public let comingLater: Bool
    public var devices: Int
    public var deviceNames: [String]

    public var isOn: Bool { state == "on" || state == "plugin" }
    /// A part that is an Indigo plugin of its own (Network, owner, 24 November 2026): installed in Indigo, not chosen here.
    public var isSeparatePlugin: Bool { state.hasPrefix("plugin") }
    public var canChoose: Bool { available && !comingLater }

    public var stateText: String {
        switch state {
        case "on": return "House Touch\u{2019}s built-in"
        case "off": return "Another plugin or none"
        case "unchosen": return "Not chosen yet"
        case "later": return "Coming later"
        case "plugin": return "Separate plugin, installed"
        case "pluginOff": return "Separate plugin, turned off"
        case "pluginMissing": return "Separate plugin, not installed"
        default: return "Not in this plugin"
        }
    }

    private enum CodingKeys: String, CodingKey { case id, name, summary, state, available, comingLater, devices, deviceNames }

    public init(id: String, name: String, summary: String, state: String, available: Bool = true, comingLater: Bool = false,
         devices: Int = 0, deviceNames: [String] = []) {
        self.id = id; self.name = name; self.summary = summary; self.state = state
        self.available = available; self.comingLater = comingLater; self.devices = devices; self.deviceNames = deviceNames
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        state = (try? c.decode(String.self, forKey: .state)) ?? "on"
        available = (try? c.decode(Bool.self, forKey: .available)) ?? true
        comingLater = (try? c.decode(Bool.self, forKey: .comingLater)) ?? false
        devices = (try? c.decode(Int.self, forKey: .devices)) ?? 0
        deviceNames = (try? c.decode([String].self, forKey: .deviceNames)) ?? []
    }
}

/// What `indigo_home_changes` says about modules.
public struct PluginModulesStatus: Equatable {
    /// Every module that can be chosen has been; false: the app asks an admin.
    public var chosen: Bool
    public var states: [String: String]

    /// Off, not chosen yet, or not in this plugin. A module the plugin doesn't name counts as on.
    public func isOff(_ id: String) -> Bool {
        guard let state = states[id] else { return false }
        return state == "off" || state == "unchosen" || state == "missing"
    }

    public init(chosen: Bool, states: [String: String]) {
        self.chosen = chosen
        self.states = states
    }
}

/// The demo house's stand-in: Media Control and HVAC on. Kept in memory only.
@MainActor
@Observable
public final class DemoModules {
    public static let shared = DemoModules()

    public var modules: [PluginModule] = [
        PluginModule(id: PluginModuleID.media, name: "Media Control",
                     summary: "Denon and Marantz receivers, IR through iTach, LG webOS TVs, Apple TVs, and activities.",
                     state: "on"),
        PluginModule(id: PluginModuleID.hvac, name: "HVAC",
                     summary: "Carrier heating and cooling zones, shown as Indigo thermostats.", state: "on"),
    ]

    public var status: PluginModulesStatus {
        PluginModulesStatus(chosen: !modules.contains { $0.state == "unchosen" },
                            states: Dictionary(modules.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a }))
    }

    public func set(_ id: String, on: Bool) {
        guard let index = modules.firstIndex(where: { $0.id == id }), modules[index].canChoose else { return }
        modules[index].state = on ? "on" : "off"
    }
}

extension IndigoStore {
    /// The modules the plugin publishes; nil for an older plugin (or none), when everything counts as on.
    public var pluginModules: PluginModulesStatus? {
        if isDemo { return DemoModules.shared.status }
        return publishedStatus?.modules
    }

    /// Media Control is off (or not chosen yet): the A/V parts of the app hide or say so.
    public var mediaControlOff: Bool { pluginModules?.isOff(PluginModuleID.media) ?? false }
}

extension CompanionPlugin {
    /// What a module change came to.
    public enum ModuleChange {
        case done([PluginModule])
        /// Turning it off removes devices from Indigo: the plugin refused until that is confirmed.
        case needsRemoval(count: Int, names: [String])
    }

    /// Every module, with its state and how many devices it has (anyone may ask).
    public func modules() async throws -> [PluginModule] {
        if indigo.isDemo { return demoModules() }
        let (data, status) = try await request("modules")
        try check(data, status)
        struct Reply: Decodable { let modules: [PluginModule] }
        return try JSONDecoder().decode(Reply.self, from: data).modules
    }

    /// Turns a module on or off (needs an admin session). Off with devices is refused until `removeDevices`.
    public func setModule(_ id: String, on: Bool, removeDevices: Bool, token: String) async throws -> ModuleChange {
        if indigo.isDemo {
            let module = demoModules().first { $0.id == id }
            if !on, !removeDevices, let module, module.devices > 0 {
                return .needsRemoval(count: module.devices, names: module.deviceNames)
            }
            DemoModules.shared.set(id, on: on)
            return .done(demoModules())
        }
        let (data, status) = try await request("module_set", body: [
            "token": token, "module": id, "on": on, "removeDevices": removeDevices,
        ])
        if status == 409, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let count = (object["devices"] as? NSNumber)?.intValue {
            return .needsRemoval(count: count, names: object["deviceNames"] as? [String] ?? [])
        }
        try check(data, status)
        struct Reply: Decodable { let modules: [PluginModule] }
        return .done(try JSONDecoder().decode(Reply.self, from: data).modules)
    }

    /// The demo house's modules, with its own A/V devices counted.
    private func demoModules() -> [PluginModule] {
        DemoModules.shared.modules.map { module in
            var module = module
            if module.id == PluginModuleID.media {
                let names = indigo.avDevices.map(\.name).sorted()
                module.devices = names.count
                module.deviceNames = names
            }
            return module
        }
    }
}
