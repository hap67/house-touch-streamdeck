import Foundation

/// A device that stands for several others (owner, 22 December 2026: "All Door Chimes" showed off while four of its
/// five members were on, because Indigo's group was set to "All On"; set to "Any On" it would hide the opposite).
/// One on/off can't say where a group is, so wherever a group's members can be read the app counts them and shows
/// "All on", "All off" or "4 of 5 on" instead of the group's own state.
///
/// Generic, not this house's: Indigo's own Virtual Devices plugin (every Indigo install has it) makes Device Groups,
/// and Indigo's feed carries each one's members in `ownerProps.deviceList`, whatever the house calls them.
public struct GroupCount: Equatable, Sendable {
    public let on: Int
    public let count: Int

    public init(on: Int, count: Int) {
        self.on = on
        self.count = count
    }

    /// Some members on and some off.
    public var mixed: Bool { on > 0 && on < count }
    public var allOn: Bool { count > 0 && on == count }
    /// "All on", "All off", "4 of 5 on".
    public var words: String { TagReach.stateWords(on: on, of: count) }
}

extension IndigoDevice {
    /// Indigo's Virtual Devices plugin, whose Device Groups list their members.
    public static let groupPluginID = "com.perceptiveautomation.indigoplugin.devicecollection"

    /// One of the device's own settings, as its plugin stored them. Indigo's feed sends them as `ownerProps` (the
    /// owning plugin's); `pluginProps` there is the web server's own and normally empty, so it is only a fallback.
    public func ownProp(_ key: String) -> JSONValue? {
        raw["ownerProps"]?[key] ?? raw["pluginProps"]?[key]
    }

    /// The members of an Indigo Device Group, in its order, or nil for anything else. Ids may come as text.
    public var groupMemberIDs: [Int]? {
        guard pluginId == Self.groupPluginID, let list = ownProp("deviceList")?.array else { return nil }
        let ids = list.compactMap { $0.int }
        return ids.isEmpty ? nil : ids
    }
}

extension IndigoStore {
    /// How many of a Device Group's members are on, counting only members Indigo has listed (and that report on or
    /// off); nil when it isn't a group or none of its members can be read, so the group's own state shows as before.
    public func groupCount(_ device: IndigoDevice) -> GroupCount? {
        guard let ids = device.groupMemberIDs else { return nil }
        let states = ids.compactMap { devices[$0]?.onState }
        guard !states.isEmpty else { return nil }
        return GroupCount(on: states.filter { $0 }.count, count: states.count)
    }

    /// A group's members that Indigo has listed, in the group's order.
    public func groupMembers(_ device: IndigoDevice) -> [IndigoDevice] {
        (device.groupMemberIDs ?? []).compactMap { devices[$0] }
    }
}
