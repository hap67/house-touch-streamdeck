import SwiftUI
import Observation

/// A piece of AV equipment: an Indigo device made by the House Touch plugin, or by House Touch AV, the
/// separate A/V plugin (same device types and states; its commands go through the companion plugin, which
/// forwards them). Its state arrives on Indigo's device feed like any other device.
public struct AVDevice: Identifiable, Equatable {
    public let device: IndigoDevice

    public static func isAV(_ device: IndigoDevice) -> Bool {
        isAVPlugin(device.pluginId) && ["receiver", "irDevice", "tv", "appleTV"].contains(device.deviceTypeId)
    }

    /// Whether a device of this plugin can be A/V equipment: the companion plugin or House Touch AV.
    public static func isAVPlugin(_ pluginId: String) -> Bool {
        pluginId == CompanionPlugin.pluginID || pluginId == CompanionPlugin.avPluginID
    }

    public init?(_ device: IndigoDevice?) {
        guard let device, Self.isAV(device) else { return nil }
        self.device = device
    }

    public struct Input: Identifiable, Equatable {
        public let code: String
        public let name: String
        public var id: String { code }

        public init(code: String, name: String) {

            self.code = code

            self.name = name

        }

    }

    public var id: Int { device.id }
    public var name: String { device.name }
    public var isReceiver: Bool { device.deviceTypeId == "receiver" }
    public var isIR: Bool { device.deviceTypeId == "irDevice" }
    /// The smart plug an IR device's power is read from ("Power read from"), if any.
    public var powerFrom: Int? { device.state("powerFrom")?.int.flatMap { $0 > 0 ? $0 : nil } }
    /// A TV controlled over the network (LG webOS).
    public var isTV: Bool { device.deviceTypeId == "tv" }
    public var isAppleTV: Bool { device.deviceTypeId == "appleTV" }
    /// Brand and type, for lists where several devices are offered ("LG TV", "Apple TV"). The brand is
    /// the one the plugin's driver for that type speaks to; the model is added when the device reports it.
    public var brandAndType: String {
        let model = device.state("model")?.string ?? ""
        switch device.deviceTypeId {
        case "tv": return model.isEmpty ? "LG TV (webOS)" : "LG TV (webOS), \(model)"
        case "appleTV": return model.isEmpty || model.localizedCaseInsensitiveContains("apple tv") ? (model.isEmpty ? "Apple TV" : model) : "Apple TV, \(model)"
        case "receiver": return model.isEmpty ? "Denon receiver" : "Denon receiver, \(model)"
        default: return "IR device (through an iTach)"
        }
    }
    /// Equipment whose power is read back and can be set (everything but IR).
    public var hasPower: Bool { isReceiver || isTV || isAppleTV }
    public var title: String { device.state("title")?.string ?? "" }
    /// The app in front on an Apple TV, and whether it has been paired to say so.
    public var frontApp: String { device.state("app")?.string ?? "" }
    public var reportsPlaying: Bool { device.state("nowPlaying")?.bool ?? false }
    public var playState: String { device.state("playState")?.string ?? "" }
    /// What the Apple TV gives as the "artist": for a series, the episode ("S1:E1 Pilot").
    public var episode: String { device.state("artist")?.string ?? "" }
    /// Equipment that reports its power and volume (a receiver, a network TV), as IR never can.
    public var hasVolume: Bool { isReceiver || isTV }
    /// Whether its volume is offered. A TV's is hidden until switched on for that TV (with editing
    /// allowed, on its remote): where a receiver does the sound, the TV's volume does nothing useful.
    public var showsVolume: Bool { isReceiver || (isTV && TVVolumeShown.contains(id)) }
    public var link: String { device.state("link")?.string ?? "" }
    public var app: String { device.state("app")?.string ?? "" }
    public var screenOn: Bool { device.state("screen")?.bool ?? true }
    public var power: Bool { device.onState ?? false }
    public var volume: Double { device.state("volume")?.double ?? 0 }
    public var volumeMax: Double { max(device.state("volumeMax")?.double ?? 98, 1) }
    public var mute: Bool { device.state("mute")?.bool ?? false }
    public var input: String { device.state("input")?.string ?? "" }
    public var inputName: String { device.state("inputName")?.string ?? "" }
    /// False for IR: the state is only what was last sent, never read back.
    public var twoWay: Bool { device.state("twoWay")?.bool ?? !isIR }
    public var linkDown: Bool { device.state("link")?.string == "down" || !device.errorState.isEmpty }
    public var linkNote: String {
        let note = device.state("linkNote")?.string ?? ""
        return note.isEmpty ? device.errorState : note
    }
    public var lastSent: String { device.state("lastSent")?.string ?? "" }
    public var lastSentAt: Date? {
        guard let seconds = device.state("lastSentAt")?.double, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    public var inputs: [Input] { choices("inputs") }
    /// The apps a TV offers.
    public var apps: [Input] { choices("apps") }

    private func choices(_ state: String) -> [Input] {
        guard let text = device.state(state)?.string, let data = text.data(using: .utf8),
              let list = try? JSONDecoder().decode([[String: String]].self, from: data) else { return [] }
        return list.compactMap { item in
            guard let code = item["code"] else { return nil }
            return Input(code: code, name: item["name"] ?? code)
        }
    }

    public var buttons: [String] {
        guard let text = device.state("buttons")?.string, let data = text.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    public var symbol: String {
        if isReceiver { return power ? "hifireceiver.fill" : "hifireceiver" }
        if isAppleTV { return power ? "appletv.fill" : "appletv" }
        return power ? "tv.fill" : "tv"
    }

    public var tone: StateTone {
        if linkDown { return .problem }
        return power ? .on : .off
    }

    /// "On · Apple TV · 42", "Off", or for IR "Last sent: HDMI 1".
    public var stateText: String {
        if linkDown { return linkNote.isEmpty ? "Not connected" : linkNote }
        if isIR { return lastSent.isEmpty ? "Nothing sent yet" : "Last sent: \(lastSent)" }
        if link == "pairing" { return "Waiting for Yes on the TV\u{2019}s screen" }
        if link == "unpaired" { return "Not paired yet" }
        if isAppleTV {
            // The app in front and what it is playing, once the Apple TV has been paired to say so.
            guard power else { return "Asleep" }
            let parts = [frontApp, title, episode].filter { !$0.isEmpty }
            return parts.isEmpty ? "On" : parts.joined(separator: " \u{00B7} ")
        }
        guard power else { return "Off" }
        var parts = ["On"]
        if !inputName.isEmpty { parts.append(inputName) }
        if showsVolume { parts.append(mute ? "Muted" : Self.volumeText(volume)) }
        return parts.joined(separator: " \u{00B7} ")
    }

    public static func volumeText(_ volume: Double) -> String {
        volume == volume.rounded() ? "\(Int(clampedValue: volume))" : String(format: "%.1f", volume)
    }
}

extension IndigoStore {
    /// Smart plugs that A/V equipment reads its power from. They are shown, never switched: switching
    /// one would cut the TV's power instead of turning it off (owner, 16 November 2026).
    /// Worked out once per change of `devices` and kept (no sorting: it is only looked up).
    public var powerPlugIDs: Set<Int> {
        let all = devices                       // read every time, so a view showing it follows changes
        if let cached = powerPlugCache { return cached }
        powerPlugScans += 1
        let found = Set(all.values.compactMap { AVDevice($0)?.powerFrom })
        powerPlugCache = found
        return found
    }

    public var avDevices: [AVDevice] {
        let all = devices                       // read every time, so a view showing it follows changes
        if let cached = avDeviceCache { return cached }
        let found = all.values.compactMap { AVDevice($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        avDeviceCache = found
        return found
    }
}

/// The one way AV commands leave the app. Everything goes to the plugin, which holds the single
/// connection each receiver allows; the app never talks to AV equipment itself. In practice mode and
/// the demo house nothing is sent and the change is only shown.
@MainActor
@Observable
public final class AVControl {
    public let indigo: IndigoStore
    public let plugin: CompanionPlugin
    /// The last command that failed, in words, for the remote to show.
    public var problem: String?

    public init(indigo: IndigoStore, plugin: CompanionPlugin) {
        self.indigo = indigo
        self.plugin = plugin
    }

    public func send(_ id: Int, _ command: String, _ value: Any? = nil) {
        problem = nil
        guard OperateRules.check(.operateAV, indigo: indigo) else { return }
        if indigo.isDemo || indigo.settings.practiceMode {
            pretend(id, command, value)
            return
        }
        Task {
            do {
                try await plugin.avCommand(device: id, command, value: value)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func pretend(_ id: Int, _ command: String, _ value: Any?) {
        indigo.fake(id) { raw in
            var states = raw["states"]?.object ?? [:]
            switch command {
            case "power":
                let on = value as? Bool ?? !(raw["onState"]?.bool ?? false)
                raw["onState"] = .bool(on)
            case "volume":
                if let level = value as? Double { states["volume"] = .number(level) }
            case "volumeUp": states["volume"] = .number((states["volume"]?.double ?? 0) + 0.5)
            case "volumeDown": states["volume"] = .number(max((states["volume"]?.double ?? 0) - 0.5, 0))
            case "mute":
                states["mute"] = .bool(value as? Bool ?? !(states["mute"]?.bool ?? false))
            case "input":
                if let code = value as? String {
                    states["input"] = .string(code)
                    states["app"] = .string("")
                    let names = AVDevice(IndigoDevice(raw: raw))?.inputs ?? []
                    states["inputName"] = .string(names.first { $0.code == code }?.name ?? code)
                }
            case "app":
                if let code = value as? String {
                    states["app"] = .string(code)
                    states["input"] = .string("")
                    let names = AVDevice(IndigoDevice(raw: raw))?.apps ?? []
                    states["inputName"] = .string(names.first { $0.code == code }?.name ?? code)
                }
            case "screen":
                states["screen"] = .bool(value as? Bool ?? !(states["screen"]?.bool ?? true))
            case "send":
                if let button = value as? String {
                    states["lastSent"] = .string(button)
                    states["lastSentAt"] = .number(Date().timeIntervalSince1970)
                    // As the plugin does: a toggle-only Power press flips what an IR device is believed to be.
                    if raw["deviceTypeId"]?.string == "irDevice", ["power", "power toggle"].contains(button.lowercased()) {
                        raw["onState"] = .bool(!(raw["onState"]?.bool ?? false))
                    }
                }
            default: break
            }
            raw["states"] = .object(states)
        }
    }
}
