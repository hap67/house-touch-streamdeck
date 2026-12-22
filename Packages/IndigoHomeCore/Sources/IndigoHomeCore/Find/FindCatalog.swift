import Foundation

/// The one place to find and edit what exists (owner, 24 November 2026), the partner of the one Add….
/// It opens as a list, not a search box, because people often can't remember what to look for and a list
/// jogs the memory; search only narrows the list. Everything here is plain data built from the stores, so
/// it can be tested without views (`FindCatalogTests`).

/// What kind of thing an item is; the list's default grouping, in this order. Devices come last: a house
/// has hundreds, and first they pushed every other group off the screen (seen on an iPhone, demo house);
/// variables, also many, come just before them. Indigo's action groups, schedules, triggers and variables
/// were added on 25 November 2026 (owner).
public enum FindKind: String, CaseIterable, Codable, Sendable {
    case system, activity, remote, dashboard, plan, actionGroup, schedule, trigger, variable, device

    public var plural: String {
        switch self {
        case .device: return "Devices"
        case .system: return "A/V Systems"
        case .activity: return "Activities"
        case .remote: return "Remotes"
        case .dashboard: return "Dashboards"
        case .plan: return "Plans"
        case .actionGroup: return "Action Groups"
        case .schedule: return "Schedules"
        case .trigger: return "Triggers"
        case .variable: return "Variables"
        }
    }

    public var singular: String {
        switch self {
        case .device: return "Device"
        case .system: return "A/V system"
        case .activity: return "Activity"
        case .remote: return "Remote"
        case .dashboard: return "Dashboard"
        case .plan: return "Plan"
        case .actionGroup: return "Action group"
        case .schedule: return "Schedule"
        case .trigger: return "Trigger"
        case .variable: return "Variable"
        }
    }

    public var symbol: String {
        switch self {
        case .device: return "lightbulb"
        case .system: return "av.remote"
        case .activity: return "play.circle"
        case .remote: return "square.grid.3x3"
        case .dashboard: return "square.grid.2x2"
        case .plan: return "map"
        case .actionGroup: return "play.square"
        case .schedule: return "calendar.badge.clock"
        case .trigger: return "bolt.badge.clock"
        case .variable: return "number"
        }
    }

    /// Words a search for the kind itself matches ("remotes", "plan").
    var words: [String] {
        switch self {
        case .device: return ["device"]
        case .system: return ["system", "av", "a/v"]
        case .activity: return ["activity"]
        case .remote: return ["remote"]
        case .dashboard: return ["dashboard"]
        case .plan: return ["plan", "floorplan"]
        case .actionGroup: return ["action", "group", "scene"]
        case .schedule: return ["schedule", "time"]
        case .trigger: return ["trigger"]
        case .variable: return ["variable"]
        }
    }
}

/// What opening an item does.
public enum FindTarget: Hashable {
    case place(Place)
    case system(String)
    case activity(String)
    /// A variable opens to have its value seen or changed.
    case variable(Int)
}

/// One thing in the list.
public struct FindItem: Identifiable, Hashable {
    /// "device:123", "screen:<uuid>", "system:<id>"…: stable, for Recent.
    public var id: String
    public var kind: FindKind
    public var name: String
    public var symbol: String
    /// The Indigo folder (or the room an activity or system belongs to); "" for none.
    public var room: String
    /// The A/V system it belongs to; "" for none.
    public var system: String
    /// Where it belongs, in words ("Office · Lamp · in Office TV").
    public var context: String
    /// More words a search matches: Indigo's own name under an alias, the kind of device ("lamp", "tv").
    public var extraWords: [String]
    /// What it is part of and what is part of it (item ids), for the links on its row.
    public var partOf: [String]
    public var parts: [String]
    public var target: FindTarget
}

/// How the list is grouped.
public enum FindGrouping: String, CaseIterable, Codable, Sendable {
    case kind, room, system

    public var label: String {
        switch self {
        case .kind: return "Kind"
        case .room: return "Folder"
        case .system: return "A/V System"
        }
    }
}

/// One group of the list.
public struct FindGroup: Identifiable, Equatable {
    public var id: String
    public var title: String
    public var symbol: String
    public var items: [FindItem]
}

public enum FindCatalog {
    public static func deviceID(_ id: Int) -> String { "device:\(id)" }
    public static func screenID(_ id: UUID) -> String { "screen:\(id.uuidString)" }
    public static func planID(_ id: UUID) -> String { "plan:\(id.uuidString)" }
    public static func systemID(_ id: String) -> String { "system:\(id)" }
    public static func activityID(_ id: String) -> String { "activity:\(id)" }
    public static func actionGroupID(_ id: Int) -> String { "actionGroup:\(id)" }
    public static func scheduleID(_ id: Int) -> String { "schedule:\(id)" }
    public static func triggerID(_ id: Int) -> String { "trigger:\(id)" }
    public static func variableID(_ id: Int) -> String { "variable:\(id)" }

    /// Indigo's own lists, beside the devices: each with its folders (by id). `groupDevices` is which
    /// devices each action group works, as the plugin reads it from Indigo's database (empty without it).
    public struct IndigoLists {
        public var actionGroups: [IndigoActionGroup] = []
        public var actionFolders: [Int: String] = [:]
        public var schedules: [IndigoSchedule] = []
        public var scheduleFolders: [Int: String] = [:]
        public var triggers: [IndigoTrigger] = []
        public var triggerFolders: [Int: String] = [:]
        public var variables: [IndigoVariable] = []
        public var variableFolders: [Int: String] = [:]
        public var groupDevices: [Int: [Int]] = [:]
        public init(actionGroups: [IndigoActionGroup] = [], actionFolders: [Int: String] = [:],
                    schedules: [IndigoSchedule] = [], scheduleFolders: [Int: String] = [:],
                    triggers: [IndigoTrigger] = [], triggerFolders: [Int: String] = [:],
                    variables: [IndigoVariable] = [], variableFolders: [Int: String] = [:],
                    groupDevices: [Int: [Int]] = [:]) {
            self.actionGroups = actionGroups; self.actionFolders = actionFolders
            self.schedules = schedules; self.scheduleFolders = scheduleFolders
            self.triggers = triggers; self.triggerFolders = triggerFolders
            self.variables = variables; self.variableFolders = variableFolders
            self.groupDevices = groupDevices
        }
    }

    /// Everything that exists, from the stores' contents. `deviceKind` gives a device's kind in words: the
    /// first is shown on its row, every one is searched. `systemFor` and `systemOf` are the store's own
    /// rules for which system an activity or remote belongs to (`SystemStore`), so the list agrees with the
    /// rest of the app. Hidden devices aren't left out: the point is finding things.
    public static func build(devices: [IndigoDevice],
                             folders: [Int: String],
                             deviceKind: (IndigoDevice) -> [String],
                             screens: [ScreenDocument],
                             areas: [Area],
                             systems: [AVSystem],
                             activities: [Activity],
                             systemFor: (Activity) -> AVSystem?,
                             systemOf: (ScreenDocument) -> AVSystem?,
                             indigoLists: IndigoLists = IndigoLists()) -> [FindItem] {
        var items: [FindItem] = []
        let deviceByID = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        func folderName(_ system: AVSystem) -> String {
            if let place = system.place, place.kind == "folder", let id = Int(place.id), let name = folders[id] {
                return name
            }
            return system.fromRoom
        }

        // What each device is part of: the systems whose equipment it is, and the activities that use it.
        var systemsOfDevice: [Int: [AVSystem]] = [:]
        for system in systems {
            for id in system.equipment { systemsOfDevice[id, default: []].append(system) }
        }
        var activitiesOfDevice: [Int: [Activity]] = [:]
        for activity in activities {
            var seen = Set<Int>()
            for step in activity.steps {
                if let id = step.device, id > 0, seen.insert(id).inserted {
                    activitiesOfDevice[id, default: []].append(activity)
                }
            }
        }
        var groupsOfDevice: [Int: [IndigoActionGroup]] = [:]
        for group in indigoLists.actionGroups {
            for id in indigoLists.groupDevices[group.id] ?? [] { groupsOfDevice[id, default: []].append(group) }
        }
        let systemOfActivity = Dictionary(activities.map { ($0.id, systemFor($0)) }, uniquingKeysWith: { a, _ in a })

        for device in devices {
            let room = device.folderId == 0 ? "" : (folders[device.folderId] ?? "")
            let kinds = deviceKind(device)        // the first is shown, all are searched ("Lamp", "Lights")
            let kind = kinds.first ?? ""
            let inSystems = systemsOfDevice[device.id] ?? []
            let usedBy = activitiesOfDevice[device.id] ?? []
            var context = [room, kind].filter { !$0.isEmpty }
            if let first = inSystems.first {
                context.append(inSystems.count == 1 ? "in \(first.name)" : "in \(first.name) and \(inSystems.count - 1) more")
            } else if let first = usedBy.first {
                context.append(usedBy.count == 1 ? "used by \(first.name)" : "used by \(first.name) and \(usedBy.count - 1) more")
            }
            var extra = kinds
            if device.indigoName != device.name { extra.append(device.indigoName) }
            if AVDevice.isAV(device) { extra.append(contentsOf: ["av", "a/v"]) }
            if device.deviceTypeId == "tv" { extra.append("tv") }
            if device.deviceTypeId == "appleTV" { extra.append(contentsOf: ["apple", "tv"]) }
            items.append(FindItem(id: deviceID(device.id), kind: .device, name: device.name, symbol: FindKind.device.symbol,
                                  room: room, system: inSystems.first?.name ?? "",
                                  context: context.joined(separator: " \u{00B7} "),
                                  extraWords: extra,
                                  partOf: inSystems.map { systemID($0.id) } + usedBy.map { activityID($0.id) }
                                    + (groupsOfDevice[device.id] ?? []).map { actionGroupID($0.id) },
                                  parts: [],
                                  target: .place(.device(device.id))))
        }

        for system in systems {
            let mine = activities.filter { systemOfActivity[$0.id]??.id == system.id }
            let remotes = screens.filter { $0.remote && systemOf($0)?.id == system.id }
            let room = folderName(system)
            let equipment = system.equipment.filter { deviceByID[$0] != nil }
            var words = [room].filter { !$0.isEmpty }
            words.append(equipment.count == 1 ? "1 device" : "\(equipment.count) devices")
            words.append(mine.count == 1 ? "1 activity" : "\(mine.count) activities")
            items.append(FindItem(id: systemID(system.id), kind: .system, name: system.name, symbol: "av.remote",
                                  room: room, system: system.name, context: words.joined(separator: " \u{00B7} "),
                                  extraWords: [], partOf: [],
                                  parts: equipment.map(deviceID) + mine.map { activityID($0.id) } + remotes.map { screenID($0.id) },
                                  target: .system(system.id)))
        }

        for activity in activities {
            let system = systemOfActivity[activity.id] ?? nil
            let room = system.map(folderName) ?? activity.room
            var used: [Int] = []
            for step in activity.steps { if let id = step.device, id > 0, deviceByID[id] != nil, !used.contains(id) { used.append(id) } }
            let steps = activity.steps.count == 1 ? "1 step" : "\(activity.steps.count) steps"
            items.append(FindItem(id: activityID(activity.id), kind: .activity, name: activity.name, symbol: activity.symbol,
                                  room: room, system: system?.name ?? "",
                                  context: [system?.name ?? room, steps].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "),
                                  extraWords: [], partOf: system.map { [systemID($0.id)] } ?? [],
                                  parts: used.map(deviceID), target: .activity(activity.id)))
        }

        for screen in screens {
            let system = screen.remote ? systemOf(screen) : nil
            let widgets = screen.widgets.count == 1 ? "1 widget" : "\(screen.widgets.count) widgets"
            let who: String
            if let profiles = screen.profiles { who = profiles.count == 1 ? "for 1 profile" : "for \(profiles.count) profiles" } else { who = "" }
            let kind: FindKind = screen.remote ? .remote : .dashboard
            items.append(FindItem(id: screenID(screen.id), kind: kind, name: screen.name, symbol: screen.symbol,
                                  room: system.map(folderName) ?? "", system: system?.name ?? "",
                                  context: [system?.name ?? "", widgets, who].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "),
                                  extraWords: [], partOf: system.map { [systemID($0.id)] } ?? [], parts: [],
                                  target: .place(.screen(screen.id))))
        }

        for area in areas {
            items.append(FindItem(id: planID(area.id), kind: .plan, name: area.name, symbol: FindKind.plan.symbol,
                                  room: "", system: "", context: "Plan", extraWords: [], partOf: [], parts: [],
                                  target: .place(.plan(area.id))))
        }
        func folder(_ id: Int, _ names: [Int: String]) -> String { id == 0 ? "" : (names[id] ?? "") }
        func joined(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ") }

        for group in indigoLists.actionGroups {
            let room = folder(group.folderId, indigoLists.actionFolders)
            let works = (indigoLists.groupDevices[group.id] ?? []).filter { deviceByID[$0] != nil }
            let count = works.isEmpty ? "" : (works.count == 1 ? "1 device" : "\(works.count) devices")
            items.append(FindItem(id: actionGroupID(group.id), kind: .actionGroup, name: group.name,
                                  symbol: FindKind.actionGroup.symbol, room: room, system: "",
                                  context: joined([room, count, String(group.notes.prefix(60))]),
                                  extraWords: [], partOf: [], parts: works.map(deviceID), target: .place(.actions)))
        }
        for schedule in indigoLists.schedules {
            let room = folder(schedule.folderId, indigoLists.scheduleFolders)
            items.append(FindItem(id: scheduleID(schedule.id), kind: .schedule, name: schedule.name,
                                  symbol: FindKind.schedule.symbol, room: room, system: "",
                                  context: joined([room, schedule.enabled ? "" : "Off", String(schedule.notes.prefix(60))]),
                                  extraWords: [], partOf: [], parts: [], target: .place(.schedules)))
        }
        for trigger in indigoLists.triggers {
            let room = folder(trigger.folderId, indigoLists.triggerFolders)
            items.append(FindItem(id: triggerID(trigger.id), kind: .trigger, name: trigger.name,
                                  symbol: FindKind.trigger.symbol, room: room, system: "",
                                  context: joined([room, trigger.kindWords ?? "", trigger.enabled ? "" : "Off"]),
                                  extraWords: [], partOf: [], parts: [], target: .place(.triggers)))
        }
        for variable in indigoLists.variables {
            let room = folder(variable.folderId, indigoLists.variableFolders)
            let value = variable.value.isEmpty ? "(empty)" : String(variable.value.prefix(40))
            items.append(FindItem(id: variableID(variable.id), kind: .variable, name: variable.name,
                                  symbol: FindKind.variable.symbol, room: room, system: "",
                                  context: joined([room, "= \(value)"]),
                                  extraWords: [], partOf: [], parts: [], target: .variable(variable.id)))
        }
        return items
    }

    /// The list in groups. Within a group, items are sorted by name (numbers in order: "Shade 2" before
    /// "Shade 10"); groups by kind keep `FindKind`'s order, other groupings go alphabetically with the
    /// group of things in none last.
    public static func groups(_ items: [FindItem], by grouping: FindGrouping) -> [FindGroup] {
        func sorted(_ list: [FindItem]) -> [FindItem] {
            list.sorted { a, b in
                let order = a.name.localizedStandardCompare(b.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
        }
        switch grouping {
        case .kind:
            return FindKind.allCases.compactMap { kind in
                let list = items.filter { $0.kind == kind }
                return list.isEmpty ? nil : FindGroup(id: "kind:\(kind.rawValue)", title: kind.plural, symbol: kind.symbol, items: sorted(list))
            }
        case .room, .system:
            let key: (FindItem) -> String = grouping == .room ? { $0.room } : { $0.system }
            let none = grouping == .room ? "In No Folder" : "In No A/V System"
            let byKey = Dictionary(grouping: items, by: key)
            let named = byKey.keys.filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            var result = named.map { name in
                FindGroup(id: "\(grouping.rawValue):\(name)", title: name,
                          symbol: grouping == .room ? "folder" : "av.remote", items: sorted(byKey[name] ?? []))
            }
            if let rest = byKey[""], !rest.isEmpty {
                result.append(FindGroup(id: "\(grouping.rawValue):", title: none, symbol: "tray", items: sorted(rest)))
            }
            return result
        }
    }
}

/// Search that narrows the list. Every word typed must match a word of the item: its name, Indigo's
/// own name, its folder, its system, its kind ("remote", "lamp", "tv"). A word matches when it starts the
/// item's word or sits inside it, ignoring case, accents and a plural "s", and small typos are forgiven
/// (one wrong letter from 4 letters on, two from 8).
public enum FindSearch {
    public static func matches(_ item: FindItem, _ query: String) -> Bool {
        let wanted = words(query)
        if wanted.isEmpty { return true }
        let haystack = words([item.name, item.room, item.system, item.kind.singular] .joined(separator: " "))
            + item.kind.words.flatMap(words) + item.extraWords.flatMap(words)
        return wanted.allSatisfy { word in haystack.contains { close(word, $0) } }
    }

    /// The same rule for any list: every word typed matches a word of one of these texts (a chooser's row: its
    /// name, Indigo's own name under an alias, its folder).
    public static func matches(_ query: String, in texts: [String]) -> Bool {
        let wanted = words(query)
        if wanted.isEmpty { return true }
        let haystack = texts.flatMap(words)
        return wanted.allSatisfy { word in haystack.contains { close(word, $0) } }
    }

    public static func filter(_ items: [FindItem], _ query: String) -> [FindItem] {
        items.filter { matches($0, query) }
    }

    /// Lowercased, accents gone, split on anything that isn't a letter or digit ("A/V" stays "a/v" too).
    static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
        var parts = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if folded.contains("a/v") { parts.append("a/v") }
        return parts.map(singular)
    }

    private static func singular(_ word: String) -> String {
        if word.count > 3, word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    static func close(_ typed: String, _ word: String) -> Bool {
        if word.hasPrefix(typed) { return true }
        if typed.count >= 3, word.contains(typed) { return true }
        let allowed = typed.count >= 8 ? 2 : (typed.count >= 4 ? 1 : 0)
        guard allowed > 0 else { return false }
        // The whole word, or its start as long as what was typed (a typo in a word not yet finished).
        if distance(typed, word) <= allowed { return true }
        if word.count > typed.count, distance(typed, String(word.prefix(typed.count))) <= allowed { return true }
        return false
    }

    /// Edit distance (insertions, deletions, substitutions, and two neighbors swapped).
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }
}

/// The last things opened from Find on this device, newest first (the list's Recent group).
public enum FindRecents {
    /// The demo house keeps its own list, so its ids never show in the real house's (set by `AppSession`).
    nonisolated(unsafe) static var demo = false
    static var key: String { demo ? "findRecentsDemo" : "findRecents" }
    public static let limit = 8

    public static func load(_ defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    public static func record(_ id: String, _ defaults: UserDefaults = .standard) {
        var list = load(defaults).filter { $0 != id }
        list.insert(id, at: 0)
        defaults.set(Array(list.prefix(limit)), forKey: key)
    }

    public static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
