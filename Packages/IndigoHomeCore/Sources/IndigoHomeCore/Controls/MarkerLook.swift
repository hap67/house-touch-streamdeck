import SwiftUI

/// Colours follow a blue / red pair (never green / red) so states read for colour-blind users;
/// the icon shape also changes with state (open vs closed door, filled vs outline bulb).
public struct MarkerLook {
    public var symbol: String
    public var fill: Color
    public var iconColor: Color
    public var title: String
    public var badge: String?
    public var stateText: String
    public var dimmed = false
    /// Fan blades spin while it runs.
    public var spinning = false
    /// A fan's own light: nil if it has none, else whether it's on.
    public var ring: Bool? = nil
    /// Set for the app's own symbols: the colour of each layer.
    public var palette: [Color]? = nil
    public var symbolSize: CGFloat = 23
    /// A color light that is on: its color, drawn as a small dot beside the marker (the marker itself
    /// keeps the state colors).
    public var lightColor: LightColor? = nil
    /// The matching state image's rule ("Brightness 40 to 45"), read by VoiceOver before the state.
    public var stateImageName: String? = nil
    /// An Indigo Device Group's members, counted (`IndigoStore.groupCount`): nil for anything else, or when its
    /// members can't be read.
    public var group: GroupCount? = nil

    /// The icon on an off (neutral gray) marker: dark on the light gray of Light mode, near-white on the
    /// dark gray of Dark mode. It was white on both, about 1.7 to 1 on light gray, which the review of 16
    /// November 2026 found too faint to read.
    public static let offIcon = Color(PlatformColor.dynamic(light: PlatformColor(white: 0.24, alpha: 1), dark: PlatformColor(white: 0.92, alpha: 1)))

    @MainActor
    public static func make(for placement: Placement, indigo: IndigoStore) -> MarkerLook {
        switch placement.kind {
        case .actionGroup:
            let scene = indigo.actionGroups[placement.objectId]
            return MarkerLook(
                symbol: "play.fill", fill: StateTone.on.fill, iconColor: StateTone.on.ink,
                title: placement.label ?? scene?.name ?? "Missing scene",
                badge: nil, stateText: "Scene", dimmed: scene == nil
            )
        case .shadeGroup:
            return MarkerLook(symbol: "blinds.horizontal.closed", fill: Color(.systemGray3), iconColor: offIcon,
                              title: placement.label ?? "Shades", badge: nil, stateText: "Shade group")
        case .text:
            return MarkerLook(symbol: "textformat", fill: .clear, iconColor: .primary,
                              title: placement.label ?? "", badge: nil, stateText: "Text")
        case .variable:
            let variable = indigo.variables[placement.objectId]
            return MarkerLook(
                symbol: "number", fill: Color(.systemGray), iconColor: .white,
                title: placement.label ?? variable?.name ?? "Missing variable",
                badge: variable?.value, stateText: variable?.value ?? "", dimmed: variable == nil
            )
        case .device:
            // A fixture worked through a wall switch shows the switch's state (its own is stale while unpowered).
            let fixture = indigo.devices[placement.objectId]
            guard let device = indigo.devices[placement.actingDeviceID(in: indigo)] else {
                return MarkerLook(
                    symbol: "questionmark", fill: Color(.systemGray3), iconColor: offIcon,
                    title: placement.label ?? fixture?.name ?? "Missing device",
                    badge: nil, stateText: placement.controlledBy == nil ? "Unavailable" : "Switch unavailable",
                    dimmed: true
                )
            }
            var look = deviceLook(device, fixture: fixture ?? device, placement, group: indigo.groupCount(device))
            look.lightColor = DeviceFacts.shownLightColor(fixture: fixture ?? device, acting: device,
                                                          style: placement.style.resolved(for: fixture ?? device))
            if let lightID = placement.lightDevice {
                let light = indigo.devices[lightID]
                look.ring = light?.onState ?? false
                look.stateText += ", light " + (look.ring == true ? "on" : "off")
            }
            // Images for many states: the first matching rule's icon, read from the device that shows the state.
            if let choice = placement.stateImages?.choice(for: device) {
                look.apply(choice)
            }
            return look
        }
    }

    private static func deviceLook(_ device: IndigoDevice, fixture: IndigoDevice, _ placement: Placement,
                                   group: GroupCount? = nil) -> MarkerLook {
        let style = placement.style.resolved(for: fixture)
        let title = placement.label ?? fixture.name
        // A group whose members can be read is on when they all are, whatever Indigo's own rule for it says.
        let group = style.semantics == .power ? group : nil
        let on = group.map(\.allOn) ?? device.onState ?? false
        var look: MarkerLook

        switch style.semantics {
        case .power:
            look = MarkerLook(
                symbol: style.symbol(active: on),
                fill: on ? StateTone.lit.fill : StateTone.off.fill,
                iconColor: on ? StateTone.lit.ink : offIcon,
                title: title, badge: nil, stateText: on ? "On" : "Off"
            )
            if on, device.kind == .dimmer, let level = device.brightness, level < 100 {
                look.badge = "\(level)%"
            }
            if on, device.kind == .speedControl, let level = device.speedLevel {
                look.badge = "\(level)%"
            }
            if style.isCustomSymbol && style != .tree {
                look.palette = [look.iconColor]
                look.symbolSize = style.markerSymbolSize
            }
            if style == .tree {
                // Lit: a silver tree with its lights on a dark circle. Coloured lights are orange and blue, never
                // red. The tree was green until 16 November 2026, which put orange bulbs on green, a pair the
                // owner's color blindness confuses (never green, never red next to green); a silver tree keeps
                // both bulb colors clear. White lights are pure white on a darker silver tree, so they still show.
                // Unlit: a dim gray tree with no lights on a light circle, so it can't be mistaken for lit.
                look.symbol = DeviceStyle.treeSymbol(placement.treeSize, lit: on)
                look.fill = on ? Color(white: 0.15) : Color(white: 0.72)
                let white = placement.treeLights == .white
                let bulbs: (Color, Color) = white
                    ? (.white, .white)
                    : (Color(red: 1, green: 0.55, blue: 0), Color(red: 0.25, green: 0.55, blue: 1))
                let tree = Color(white: white ? 0.5 : 0.8)
                look.palette = on ? [tree, bulbs.0, bulbs.1] : [Color(white: 0.45)]
                look.symbolSize = style.markerSymbolSize
            }
            if style == .fan {
                // A fan isn't "lit": running shows spinning filled blades, stopped shows still outline ones.
                look.fill = on ? .white : Color(.systemGray3)
                look.iconColor = on ? .black : offIcon
                look.spinning = on
            }
            if let group {
                look.group = group
                look.stateText = group.words
                if group.mixed {
                    // Neither on nor off: the "on" shape in blue on the off gray, and how many on its badge. Never
                    // red: some on and some off is a choice, not a problem.
                    look.symbol = style == .tree ? DeviceStyle.treeSymbol(placement.treeSize, lit: true)
                                                 : style.symbol(active: true)
                    look.fill = StateTone.off.fill
                    look.iconColor = StateTone.on.text
                    if look.palette != nil { look.palette = [StateTone.on.text] }
                    look.spinning = false
                    look.badge = "\(group.on)/\(group.count)"
                }
            }

        case .position:
            let up = placement.invert ? !on : on
            look = MarkerLook(
                symbol: style.symbol(active: up),
                fill: up ? .white : Color(.systemGray3),
                iconColor: up ? .black : offIcon,
                title: title, badge: nil, stateText: up ? "Up" : "Down"
            )

        case .openAlert:
            let alert = placement.invert ? !on : on
            look = MarkerLook(
                symbol: style.symbol(active: alert),
                fill: alert ? StateTone.problem.fill : StateTone.on.fill,
                iconColor: .white,
                title: title, badge: nil,
                stateText: alert ? style.alertWord : style.calmWord
            )

        case .lock:
            let locked = placement.invert ? !on : on
            look = MarkerLook(
                symbol: style.symbol(active: !locked),
                fill: locked ? StateTone.on.fill : StateTone.problem.fill,
                iconColor: .white,
                title: title, badge: nil,
                stateText: locked ? "Locked" : "Unlocked"
            )

        case .info where device.kind == .thermostat:
            // A thermostat: the temperature now on the badge, and what it is doing as the icon (a flame
            // while heating, a snowflake while cooling, a fan, a pause when idle), warm, blue or neutral.
            let info = device.thermostat
            let activity = info.activity
            let tone = activity.tone
            look = MarkerLook(
                symbol: activity.symbol,
                fill: tone == .off ? Color(.systemGray3) : tone.fill,
                iconColor: tone == .off ? offIcon : tone.ink,
                title: title,
                badge: info.temperature.map { info.unit.text($0) },
                stateText: info.summary
            )

        case .info:
            let reading = device.displayText
            look = MarkerLook(
                symbol: style.symbol(active: false),
                fill: Color(.systemBlue).opacity(0.75),
                iconColor: .white,
                title: title,
                badge: reading.isEmpty ? nil : reading,
                stateText: reading
            )
        }

        if !device.errorState.isEmpty {
            look.badge = "!"
            look.dimmed = true
            look.stateText = device.errorState
        }
        if !device.enabled {
            look.dimmed = true
        }
        return look
    }

    public init(symbol: String, fill: Color, iconColor: Color, title: String, badge: String? = nil, stateText: String, dimmed: Bool = false, spinning: Bool = false, ring: Bool? = nil, palette: [Color]? = nil, symbolSize: CGFloat = 23, lightColor: LightColor? = nil) {
        self.symbol = symbol
        self.fill = fill
        self.iconColor = iconColor
        self.title = title
        self.badge = badge
        self.stateText = stateText
        self.dimmed = dimmed
        self.spinning = spinning
        self.ring = ring
        self.palette = palette
        self.symbolSize = symbolSize
        self.lightColor = lightColor
    }
}
