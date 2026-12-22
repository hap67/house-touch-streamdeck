import Foundation

/// Rooms are the Indigo device folders the house already has: one room per device, no extra setup.
public struct Room: Identifiable, Equatable {
    /// The Indigo folder's ID; 0 is devices in no folder.
    public let id: Int
    public let name: String
    public let deviceIDs: [Int]
    /// How many of its lights are on.
    public let activeCount: Int

    public init(id: Int, name: String, deviceIDs: [Int], activeCount: Int) {
        self.id = id
        self.name = name
        self.deviceIDs = deviceIDs
        self.activeCount = activeCount
    }
}

@MainActor
public enum RoomList {
    /// The folders that are rooms. Folders marked "not a room" (Shades, WeatherCat…) are left out;
    /// their devices are still under Browse → Devices.
    public static func rooms(_ indigo: IndigoStore) -> [Room] {
        let names = HouseNames.shared
        return folders(indigo).filter { names.isRoom($0.id) }
    }

    /// Every device folder, room or not.
    public static func folders(_ indigo: IndigoStore) -> [Room] {
        // Read before the copy kept is given out, so a view that only got the copy is redrawn when they change too.
        let all = indigo.devices, folderNames = indigo.deviceFolders
        if let kept = indigo.folderCache { return kept }
        indigo.folderScans += 1
        let groups = Dictionary(grouping: all.values, by: { $0.folderId })
        let found = groups.map { folder, devices in
            let sorted = devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let active = sorted.filter { ($0.onState ?? false) && $0.kind != .sensor && DeviceStyle.auto.resolved(for: $0).isLight }.count
            return Room(id: folder, name: folderNames[folder] ?? (folder == 0 ? "Other devices" : "Folder \(folder)"),
                        deviceIDs: sorted.map(\.id), activeCount: active)
        }
        .sorted {
            // "Other devices" last.
            if ($0.id == 0) != ($1.id == 0) { return $1.id == 0 }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        indigo.folderCache = found
        return found
    }

    public static func room(_ id: Int, _ indigo: IndigoStore) -> Room? {
        folders(indigo).first { $0.id == id }
    }

    /// A folder's name as the family sees it.
    public static func folderName(_ id: Int, _ indigo: IndigoStore) -> String {
        indigo.deviceFolders[id] ?? (id == 0 ? "Other devices" : "Folder \(id)")
    }

    /// The rooms a remote dashboard names, as one line ("Great Room, Kitchen"); empty when it names none.
    public static func roomLine(_ screen: ScreenDocument, _ indigo: IndigoStore) -> String {
        (screen.rooms ?? []).map { folderName($0, indigo) }.joined(separator: ", ")
    }
}
