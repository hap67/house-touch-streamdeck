import SwiftUI

/// Everything the app needs to show and control one device, worked out in one place so lists, grid
/// widgets, plan markers and detail pages all follow the same rules:
///
/// - sensors are read-only;
/// - doors, garage doors and locks ask before acting;
/// - a fixture behind a wall switch is never commanded: the switch is (`actingID`).
///
/// The icon, the wall switch and "reverse open / closed" come from the device's marker on a plan when
/// it has one; a device that isn't on any plan gets the automatic icon.
@MainActor
public struct DeviceFacts {
    /// The device as named and placed (the fixture).
    public let fixture: IndigoDevice
    /// The device that taps, controls and the shown state belong to (the wall switch, or the fixture itself).
    public let device: IndigoDevice
    public let style: DeviceStyle
    public let invert: Bool
    public let look: MarkerLook
    /// A smart plug that A/V equipment reads its power from: read-only, showing its watts.
    public var powersAV = false
    /// True when the fixture works through a wall switch.
    public var throughSwitch: Bool { fixture.id != device.id }

    public var name: String { fixture.name }
    public var actingID: Int { device.id }

    public var tone: StateTone {
        if !device.errorState.isEmpty { return .problem }
        if device.kind == .thermostat { return thermostatTone }
        if let group = look.group, style.semantics == .power {
            // Some on and some off is neutral, as off is; the words and the icon say which (`MarkerLook`).
            if !group.allOn { return .off }
            return style.isLight || style == .tree ? .lit : .on
        }
        let on = device.onState ?? false
        switch style.semantics {
        case .power:
            if !on { return .off }
            return style.isLight || style == .tree ? .lit : .on
        case .position: return (on != invert) ? .on : .off
        case .openAlert: return (on != invert) ? .problem : .off
        case .lock: return (on != invert) ? .on : .problem
        case .info: return .off
        }
    }

    public var stateText: String {
        if powersAV, let watts = device.watts { return "\(Int(clampedValue: watts)) W" }
        if look.stateText.isEmpty { return device.displayText }
        if look.group != nil { return look.stateText }
        if let badge = look.badge, badge != "!", style.semantics == .power { return "\(look.stateText) \(badge)" }
        return look.stateText
    }

    /// Sensors only ever show their details; nothing is sent to them.
    public var isReadOnly: Bool {
        powersAV || device.kind == .sensor || style.semantics == .info && device.kind != .thermostat
    }

    /// A single tap can switch it (after asking, for doors, garage doors and locks).
    public var canToggle: Bool {
        !isReadOnly && device.supportsOnState && device.kind != .thermostat
    }

    public var needsConfirmation: Bool { style.needsConfirmation }

    /// What a tap would do, in words, for the confirmation question and VoiceOver.
    public var toggleVerb: String {
        let on = device.onState ?? false
        switch style.semantics {
        case .lock: return (on != invert) ? "Unlock" : "Lock"
        case .openAlert: return (on != invert) ? "Close" : "Open"
        case .position: return (on != invert) ? "Lower" : "Raise"
        default:
            // A group: everything on unless everything already is (some on and some off turns the rest on).
            if let group = look.group { return group.allOn ? "Turn all off" : "Turn all on" }
            return on ? "Turn off" : "Turn on"
        }
    }

    /// Dimmers and fans with a speed have a level, 0 to 100.
    public var level: Int? {
        switch device.kind {
        case .dimmer: return device.brightness
        case .speedControl: return device.speedLevel
        default: return nil
        }
    }

    public static func make(_ id: Int, indigo: IndigoStore, layout: LayoutStore) -> DeviceFacts? {
        guard let fixture = indigo.devices[id] else { return nil }
        let placement = layout.anyPlacement(ofDevice: id)
            ?? Placement(kind: .device, objectId: id, x: 0, y: 0)
        let device = indigo.devices[placement.actingDeviceID(in: indigo)] ?? fixture
        return DeviceFacts(fixture: fixture, device: device,
                           style: placement.style.resolved(for: fixture), invert: placement.invert,
                           look: MarkerLook.make(for: placement, indigo: indigo),
                           powersAV: indigo.powerPlugIDs.contains(device.id))
    }

    /// The facts for one particular plan item (its own icon, wall switch and "reverse open / closed"),
    /// for a marker on a plan, where the device's first marker elsewhere may say otherwise.
    public static func make(placement: Placement, indigo: IndigoStore) -> DeviceFacts? {
        guard placement.kind == .device, let device = indigo.devices[placement.actingDeviceID(in: indigo)] else { return nil }
        let fixture = indigo.devices[placement.objectId] ?? device
        return DeviceFacts(fixture: fixture, device: device, style: placement.style.resolved(for: fixture),
                           invert: placement.invert, look: MarkerLook.make(for: placement, indigo: indigo),
                           powersAV: indigo.powerPlugIDs.contains(device.id))
    }

    public init(fixture: IndigoDevice, device: IndigoDevice, style: DeviceStyle, invert: Bool, look: MarkerLook, powersAV: Bool = false) {
        self.fixture = fixture
        self.device = device
        self.style = style
        self.invert = invert
        self.look = look
        self.powersAV = powersAV
    }
}

extension LayoutStore {
    /// The device's marker on any shared plan, if it has one (it carries the chosen icon, the wall
    /// switch it works through and "reverse open / closed").
    /// Looked up in an index built once per change of the layout (`devicePlacements`).
    public func anyPlacement(ofDevice id: Int) -> Placement? {
        devicePlacements[id]
    }

    /// The first area whose plan shows this device.
    public func areaShowing(device id: Int) -> Area? {
        layout.areas.first { $0.placements.contains { $0.kind == .device && $0.objectId == id } }
    }
}

extension IndigoStore {
    /// The one way a tap switches a device, used by every list, widget and marker.
    public func toggle(_ facts: DeviceFacts) {
        guard facts.canToggle, OperateRules.check(facts, indigo: self) else { return }
        if facts.style.semantics == .lock {
            let locked = (facts.device.onState ?? false) != facts.invert
            if locked { unlock(facts.actingID) } else { lock(facts.actingID) }
        } else if let group = facts.look.group, facts.style.semantics == .power {
            // A Device Group by its members, never by Indigo's own state for it: an "Any On" group with one member
            // on says on, and a tap must still turn the others on (owner, 22 December 2026).
            if group.allOn { turnOff(facts.actingID) } else { turnOn(facts.actingID) }
        } else if facts.device.onState == true {
            // Turn On or Turn Off from the state shown, never Indigo's toggle: some devices refuse a toggle (a
            // Virtual On/Off Device without "Supports Toggle" logs "toggle ignored"), and two taps that cross
            // can't undo each other.
            turnOff(facts.actingID)
        } else {
            turnOn(facts.actingID)
        }
    }

    /// Switches to a chosen state rather than the other one (a shade's Up or Down, a lock's Lock or
    /// Unlock, a Turn on button), under the same rules as a tap. `active` is as shown: up for a shade
    /// (after "reverse open / closed"), locked for a lock, on for anything else. Doors, garage doors and
    /// locks must still have asked first: callers show these only after `needsConfirmation` is handled.
    public func setActive(_ facts: DeviceFacts, _ active: Bool) {
        guard facts.canToggle, OperateRules.check(facts, indigo: self) else { return }
        switch facts.style.semantics {
        case .lock:
            if active { lock(facts.actingID) } else { unlock(facts.actingID) }
        case .position, .openAlert:
            if active != facts.invert { turnOn(facts.actingID) } else { turnOff(facts.actingID) }
        case .power, .info:
            if active { turnOn(facts.actingID) } else { turnOff(facts.actingID) }
        }
    }

    public func setLevel(_ facts: DeviceFacts, _ value: Int) {
        guard !facts.isReadOnly, OperateRules.check(facts, indigo: self) else { return }
        switch facts.device.kind {
        case .dimmer: setBrightness(facts.actingID, value)
        case .speedControl: setSpeedLevel(facts.actingID, value)
        default: break
        }
    }
}

/// Which taps the profile in use may make (Profiles and Device Configs, 17 November 2026). Only with
/// Settings › Testing › "Use profile permissions (1.0)" on; otherwise everything behaves as before. Locks,
/// garage doors, shades and A/V each have a permission; lights, fans and action groups are never stopped.
/// A refused tap says why in the status band, and nothing is sent.
@MainActor
public enum OperateRules {
    /// The permission a tap on this device needs, if any.
    public static func permission(for facts: DeviceFacts) -> Permission? {
        if facts.style == .lock { return .operateLocks }
        if facts.style == .garage { return .operateGarage }
        if facts.style.semantics == .position { return .operateShades }
        // Only the A/V device types: the companion plugin's other devices (Panic Lights) are not A/V equipment.
        if AVDevice.isAV(facts.device) { return .operateAV }
        return nil
    }

    /// Why this tap isn't allowed, or nil when it is.
    public static func refusal(_ permission: Permission?, settings: ServerSettings) -> String? {
        guard let permission, settings.useProfilePermissions, !PermissionGate.grants(permission) else { return nil }
        let who = PermissionGate.profileName.map { "\u{201C}\($0)\u{201D}" } ?? "This profile"
        return "\(who) can\u{2019}t \(permission.refusalWords) on this device. An admin can change that under People."
    }

    /// True when the tap may go ahead; otherwise says why in the status band.
    @discardableResult
    public static func check(_ permission: Permission?, indigo: IndigoStore) -> Bool {
        guard let message = refusal(permission, settings: indigo.settings) else { return true }
        indigo.reportCommandProblem(message)
        return false
    }

    public static func check(_ facts: DeviceFacts, indigo: IndigoStore) -> Bool {
        check(permission(for: facts), indigo: indigo)
    }
}
