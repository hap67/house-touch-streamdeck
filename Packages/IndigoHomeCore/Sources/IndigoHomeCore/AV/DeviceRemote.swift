import Foundation

/// The kinds of button on an A/V device's automatic remote, in the order they are laid out (owner, 26
/// November 2026: "group the buttons in ways that make sense, i.e. Inputs in a group").
public enum RemoteGroup: String, CaseIterable, Sendable {
    case power, inputs, navigation, volume, playback, channels, colors, picture, apps, other

    public var title: String {
        switch self {
        case .power: "Power"
        case .inputs: "Inputs"
        case .navigation: "Navigation"
        case .volume: "Volume"
        case .playback: "Playback"
        case .channels: "Channels and Numbers"
        case .colors: "Color Buttons"
        case .picture: "Picture and Sound"
        case .apps: "Apps"
        case .other: "Other"
        }
    }
}

/// An A/V device's automatic remote (owner, 26 November 2026): every button the device is thought to take,
/// grouped, on a dashboard made on the spot and never stored or listed. It shows only when someone asks for
/// it; a button marked as not working is hidden for everyone (`HouseNames.hiddenButtons`), and Copy makes an
/// ordinary remote dashboard out of it.
public enum DeviceRemote {
    public static let columns = 6

    /// Which group a stored Remote Button command belongs to: "power", "power:on", "input:HDMI_1",
    /// "volumeUp", "mute", "screen", or "send:" and a button's name (a network driver's "VOLUMEUP", or an IR
    /// code set's "Volume Up").
    public static func group(of stored: String) -> RemoteGroup {
        if stored == "power" || stored.hasPrefix("power:") { return .power }
        if stored.hasPrefix("input:") { return .inputs }
        if ["volumeUp", "volumeDown", "mute"].contains(stored) { return .volume }
        if stored == "screen" { return .picture }
        guard stored.hasPrefix("send:") else { return .other }
        let key = squash(String(stored.dropFirst(5)))
        if ["POWER", "POWERON", "POWEROFF", "ON", "OFF", "STANDBY"].contains(key) { return .power }
        if ["INPUT", "INPUTHUB", "SOURCE", "TVINPUT"].contains(key)
            || ["INPUT", "HDMI", "COMPONENT", "COMPOSITE", "USB", "AV"].contains(where: { key.hasPrefix($0) && key.dropFirst($0.count).allSatisfy(\.isNumber) })
            || key.hasPrefix("INPUT") || key.hasPrefix("HDMI") { return .inputs }
        if ["VOLUMEUP", "VOLUMEDOWN", "VOLUP", "VOLDOWN", "MUTE"].contains(key) { return .volume }
        if ["UP", "DOWN", "LEFT", "RIGHT", "ENTER", "OK", "SELECT", "BACK", "MENU", "HOME", "EXIT", "INFO", "GUIDE",
            "TOPMENU", "QMENU", "HOMEHOLD", "CONTROLCENTER", "SETTINGS", "LIST", "RECENT", "SCREENSAVER", "MYAPPS",
            "SCREENREMOTE", "PROGRAM", "RETURN"].contains(key) || key.hasPrefix("SWIPE") { return .navigation }
        if ["PLAY", "PAUSE", "STOP", "PLAYPAUSE", "REWIND", "FASTFORWARD", "FF", "RW", "NEXT", "PREVIOUS",
            "RECORD"].contains(key) || key.hasPrefix("SKIP") { return .playback }
        if ["CHANNELUP", "CHANNELDOWN", "CHUP", "CHDOWN", "DASH", "ASTERISK", "PREVCH", "LAST"].contains(key)
            || (!key.isEmpty && key.allSatisfy(\.isNumber))
            || (key.hasPrefix("NUM") && key.count > 3 && key.dropFirst(3).allSatisfy(\.isNumber)) { return .channels }
        if ["RED", "GREEN", "YELLOW", "BLUE"].contains(key) { return .colors }
        if ["CC", "SAP", "AD", "ASPECTRATIO", "LIVEZOOM", "MAGNIFIERZOOM", "TEXTOPTION", "TELETEXT", "3DMODE",
            "PICTURE", "SOUND", "SLEEP"].contains(key) { return .picture }
        if ["NETFLIX", "AMAZON", "PRIME", "YOUTUBE", "DISNEY", "HULU"].contains(key) { return .apps }
        return .other
    }

    /// The commands by group, groups in `RemoteGroup` order, each keeping the order given; empty groups left out.
    public static func arrange(_ stored: [String]) -> [(group: RemoteGroup, commands: [String])] {
        var byGroup: [RemoteGroup: [String]] = [:]
        for command in stored where !(byGroup[group(of: command)]?.contains(command) ?? false) {
            byGroup[group(of: command), default: []].append(command)
        }
        return RemoteGroup.allCases.compactMap { group in
            byGroup[group].map { list in
                // The usual order first (On before Off, down before up, mute last), then as given: an IR code
                // set lists its buttons alphabetically, which put "Power Off" before "Power On".
                let order = list.enumerated().sorted { a, b in
                    let ra = rank(a.element), rb = rank(b.element)
                    return ra != rb ? ra < rb : a.offset < b.offset
                }
                return (group, order.map(\.element))
            }
        }
    }

    private static let usual = ["POWER", "POWERTOGGLE", "POWERON", "ON", "POWEROFF", "OFF",
                                "VOLUMEDOWN", "VOLDOWN", "VOLUMEUP", "VOLUP", "MUTE",
                                "CHANNELUP", "CHUP", "CHANNELDOWN", "CHDOWN",
                                "PREVIOUS", "REWIND", "SKIPBACKWARD", "PLAY", "PLAYPAUSE", "PAUSE", "STOP",
                                "SKIPFORWARD", "FASTFORWARD", "NEXT", "RECORD",
                                "RED", "GREEN", "YELLOW", "BLUE"]

    /// Where a known button comes in its group; unknown ones keep their order after the known ones.
    private static func rank(_ stored: String) -> Int {
        let key: String = switch stored {
        case "power": "POWERTOGGLE"
        case "power:on": "POWERON"
        case "power:off": "POWEROFF"
        case "volumeUp": "VOLUMEUP"
        case "volumeDown": "VOLUMEDOWN"
        case "mute": "MUTE"
        default: stored.hasPrefix("send:") ? squash(String(stored.dropFirst(5))) : ""
        }
        return usual.firstIndex(of: key) ?? usual.count
    }

    /// A stable id for a device's automatic remote, so its view keeps its place while it is redrawn.
    public static func screenID(for device: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llx", UInt64(max(device, 0)))) ?? UUID()
    }

    /// The dashboard: one Group widget per kind of button, titled, with its Remote Buttons on it, six columns
    /// wide. Navigation puts the arrows round OK as on a real remote. `hidden` buttons are left out.
    public static func screen(device: Int, name: String, commands: [String], hidden: Set<String> = []) -> ScreenDocument {
        var screen = ScreenDocument(name: "\(name) Remote", symbol: "av.remote")
        screen.id = screenID(for: device)
        screen.remote = true
        screen.keepLayout = true
        screen.columns = columns
        var widgets: [ScreenWidget] = []
        // Groups are packed on shelves: a small group (Power, Inputs, Volume) sits beside the next one when
        // both fit across, so a short remote isn't a column of mostly empty panels.
        var shelfY = 0, shelfX = 0, shelfHeight = 0
        for (group, list) in arrange(commands.filter { !hidden.contains($0) }) {
            let slots = places(group, list)
            let width = min(columns, max(2, (slots.map(\.x).max() ?? 0) + 1))
            let height = (slots.map(\.y).max() ?? 0) + 2       // its title row, then its buttons
            if shelfX + width > columns { shelfY += shelfHeight; shelfX = 0; shelfHeight = 0 }
            var panel = ScreenWidget(type: "group", x: shelfX, y: shelfY, w: width, h: height, label: group.title)
            panel.id = "auto-group-\(group.rawValue)"
            widgets.append(panel)
            for (command, slot) in zip(list, slots) {
                var button = ScreenWidget(type: "remoteButton", target: .number(Double(device)),
                                          x: shelfX + slot.x, y: shelfY + 1 + slot.y, w: 1, h: 1,
                                          settings: ["command": .string(command)])
                button.id = "auto-\(command)"
                widgets.append(button)
            }
            shelfX += width
            shelfHeight = max(shelfHeight, height)
        }
        screen.widgets = widgets
        return screen
    }

    /// Where each button of a group goes, as (column, row) within the group's rows.
    static func places(_ group: RemoteGroup, _ list: [String]) -> [(x: Int, y: Int)] {
        var taken: [Int: (x: Int, y: Int)] = [:]
        if group == .navigation {
            let keys = list.map { squash(String($0.dropFirst(5))) }
            func index(_ names: [String]) -> Int? { keys.firstIndex { names.contains($0) } }
            let pad: [([String], (Int, Int))] = [(["UP"], (1, 0)), (["LEFT"], (0, 1)), (["ENTER", "OK", "SELECT"], (1, 1)),
                                                 (["RIGHT"], (2, 1)), (["DOWN"], (1, 2))]
            if index(["UP"]) != nil, index(["DOWN"]) != nil {
                for (names, spot) in pad { if let i = index(names) { taken[i] = (spot.0, spot.1) } }
            }
        }
        let used = Set(taken.values.map { $0.y * columns + $0.x })
        // Free cells, row by row: beside the pad first (columns 3 to 5), then whole rows under it.
        var free = (0..<(columns * 64)).filter { cell in
            !used.contains(cell) && (taken.isEmpty || cell / columns > 2 || cell % columns >= 3)
        }.makeIterator()
        return list.indices.map { i in
            if let spot = taken[i] { return spot }
            let cell = free.next() ?? 0
            return (cell % columns, cell / columns)
        }
    }

    /// "Volume Up", "VOLUME_UP" and "volume-up" alike, for matching.
    static func squash(_ name: String) -> String {
        name.uppercased().filter { $0.isLetter || $0.isNumber }
    }
}
