import Foundation

/// One owner-designed grid screen: a small, versioned JSON file.
///
///     { "schema": 1, "id": "…", "name": "Evening", "symbol": "moon.stars", "columns": 12, "version": 3,
///       "widgets": [ { "id": "…", "type": "device", "target": 1001, "x": 0, "y": 0, "w": 2, "h": 2,
///                      "label": "Cans", "icon": "lightbulb", "settings": { } } ] }
///
/// Decoding is lenient (missing fields get defaults) and nothing is thrown away: fields this build
/// doesn't know, widget types it doesn't know, and even widget entries it can't read are kept as raw
/// JSON and written back unchanged, so a file made by a newer build survives an edit on an older one.
///
/// **`schema`, the format mark.** 1: positions and sizes in whole cells of the grid (12 / 8 / 6 / 4 columns, cells
/// at least 76 points). 2 is taken for the finer grid (#131): the same fields in half cells (24 / 16 / 12 / 8
/// columns), so an older build would draw everything twice as big and, worse, save it back in the wrong units. A
/// build meets a schema newer than `currentSchema` read-only (from build 90): it shows the dashboard as well as it
/// can and keeps the file exactly as it came (`json` gives back the original), and the store, sharing, the editor,
/// Duplicate and Keep Mine all leave it alone (`isNewer`). The same mark, inside a smart dashboard's freeform
/// layout (`SmartArrangement.layout` is a dashboard file) and on each linked group (`LinkedGroup.schema`), is read
/// the same way. #131 is to write schema 2 only once every device of the house is on build 90 or later.
public struct ScreenDocument: Identifiable, Equatable {
    public static let currentSchema = 1
    /// What a build says of a dashboard in a format newer than it knows.
    public static let newerMessage = "This dashboard was made with a newer House Touch. Update to edit it."
    public static let defaultColumns = 12

    public var schema: Int = ScreenDocument.currentSchema
    public var id = UUID()
    public var name: String = "Dashboard"
    /// An icon name from the icon library (an SF Symbol or one of the app's own `ih.*` symbols).
    public var symbol: String = "square.grid.2x2"
    /// The column grid the widgets were arranged on.
    public var columns: Int = ScreenDocument.defaultColumns
    public var widgets: [ScreenWidget] = []
    /// Goes up by one on every save; a later "also keep on the Indigo Mac" uses it for the version check.
    public var version: Int = 0
    /// Who sees this dashboard: nil is everyone (a common dashboard, made once); otherwise only the
    /// profiles listed. With no profile in use on a device, every dashboard shows.
    public var profiles: [UUID]? = nil
    /// A remote: listed under A/V in the sidebar instead of under Dashboards. Otherwise an ordinary dashboard.
    public var remote = false
    /// Whether the dashboard keeps the arrangement it was designed with on every window wide enough
    /// to draw it (cells scale to fit), instead of rearranging by width. Nil: remotes keep, others reflow.
    public var keepLayout: Bool? = nil
    public var keepsLayout: Bool { keepLayout ?? remote }
    /// For a remote: the Indigo device folders ("rooms") it controls, any number of them. Nil is none
    /// chosen. Several remotes may name the same room (one per zone), and one may name the whole house.
    /// Folder pages link to the remotes that name them; the A/V lists show the names under each remote.
    public var rooms: [Int]? = nil
    /// For a remote: the A/V system it controls (`AVSystem.id`; owner, 18 November 2026, note 32). The
    /// remote button opens a profile's system through it. Remotes made before systems find theirs by
    /// their rooms (`SystemStore.system(of:)`).
    public var system: String? = nil
    /// Once asked for a small "i" in the corner of widgets that show a device. The "i" buttons were dropped
    /// (owner, 17 November 2026); the stored field is still read and written back so saved files keep it.
    public var showInfo: Bool? = nil
    /// The dashboard's own theme (`DashboardTheme.id`), or nil to follow the house default. A profile's own
    /// theme wins over it (owner, 19 November 2026).
    public var theme: String? = nil
    /// The theme used instead at night (Indigo's daylight), or nil for the same all day.
    public var nightTheme: String? = nil

    /// Made by a newer build in a format this one doesn't know: read-only here.
    public var isNewer: Bool { schema > Self.currentSchema }
    /// A newer dashboard's file exactly as it came, written back unchanged (see `schema`).
    private var original: JSONValue?

    /// Top-level fields this build doesn't know.
    public var extra: [String: JSONValue] = [:]
    /// Entries of `widgets` that aren't objects at all; written back after the others.
    public var unreadableWidgets: [JSONValue] = []

    private static let known: Set<String> = ["schema", "id", "name", "symbol", "columns", "widgets", "version", "profiles", "remote", "keepLayout", "showInfo", "rooms", "system", "theme", "nightTheme"]

    public init(name: String = "Dashboard", symbol: String = "square.grid.2x2") {
        self.name = name
        self.symbol = symbol
    }

    public init(json: JSONValue) {
        let fields = json.object ?? [:]
        schema = fields["schema"]?.int ?? ScreenDocument.currentSchema
        id = fields["id"]?.string.flatMap(UUID.init(uuidString:)) ?? UUID()
        name = fields["name"]?.string ?? "Dashboard"
        symbol = fields["symbol"]?.string ?? "square.grid.2x2"
        columns = min(max(fields["columns"]?.int ?? ScreenDocument.defaultColumns, 1), 48)
        version = fields["version"]?.int ?? 0
        profiles = fields["profiles"]?.array.map { $0.compactMap { $0.string.flatMap(UUID.init(uuidString:)) } }
        remote = fields["remote"]?.bool ?? false
        keepLayout = fields["keepLayout"]?.bool
        rooms = fields["rooms"]?.array.map { $0.compactMap(\.int) }
        system = fields["system"]?.string
        showInfo = fields["showInfo"]?.bool
        theme = fields["theme"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        nightTheme = fields["nightTheme"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        for entry in fields["widgets"]?.array ?? [] {
            if let widget = ScreenWidget(json: entry) { widgets.append(widget) } else { unreadableWidgets.append(entry) }
        }
        extra = fields.filter { !Self.known.contains($0.key) }
        if isNewer { original = json }
    }

    public var json: JSONValue {
        // A newer format goes back as it came, with only its id (the file's name) made sure of.
        if isNewer, var kept = original?.object {
            kept["id"] = .string(id.uuidString)
            return .object(kept)
        }
        var fields = extra
        fields["schema"] = .number(Double(schema))
        fields["id"] = .string(id.uuidString)
        fields["name"] = .string(name)
        fields["symbol"] = .string(symbol)
        fields["columns"] = .number(Double(columns))
        fields["version"] = .number(Double(version))
        if let profiles { fields["profiles"] = .array(profiles.map { .string($0.uuidString) }) }
        if remote { fields["remote"] = .bool(true) }
        if let keepLayout { fields["keepLayout"] = .bool(keepLayout) }
        if let rooms { fields["rooms"] = .array(rooms.map { .number(Double($0)) }) }
        if let system { fields["system"] = .string(system) }
        if let showInfo { fields["showInfo"] = .bool(showInfo) }
        if let theme { fields["theme"] = .string(theme) }
        if let nightTheme { fields["nightTheme"] = .string(nightTheme) }
        fields["widgets"] = .array(widgets.map(\.json) + unreadableWidgets)
        return .object(fields)
    }

    public init?(data: Data) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), value.object != nil else { return nil }
        self.init(json: value)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(json)
    }

    public func widget(_ id: String) -> ScreenWidget? { widgets.first { $0.id == id } }

    /// The row below the lowest widget.
    public var rowCount: Int { widgets.map { $0.y + $0.h }.max() ?? 0 }
}

/// One widget on a screen: what it is, what it shows, and the whole cells it covers on the authored grid.
public struct ScreenWidget: Identifiable, Equatable {
    public var id: String = UUID().uuidString
    /// A type id from `WidgetCatalogue`. Unknown types are kept and drawn as a placeholder.
    public var type: String
    /// What it shows: an Indigo device / action group / variable / folder ID (a number), a plan or
    /// screen ID (text), or nothing.
    public var target: JSONValue? = nil
    public var x: Int = 0
    public var y: Int = 0
    public var w: Int = 1
    public var h: Int = 1
    /// Shown instead of the target's own name.
    public var label: String? = nil
    /// An icon name from the icon library; nil is Automatic.
    public var icon: String? = nil
    public var settings: [String: JSONValue] = [:]
    /// Fields this build doesn't know.
    public var extra: [String: JSONValue] = [:]

    private static let known: Set<String> = ["id", "type", "target", "x", "y", "w", "h", "label", "icon", "settings"]

    public init(type: String, target: JSONValue? = nil, x: Int = 0, y: Int = 0, w: Int = 1, h: Int = 1,
         label: String? = nil, icon: String? = nil, settings: [String: JSONValue] = [:]) {
        self.type = type
        self.target = target
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.label = label
        self.icon = icon
        self.settings = settings
    }

    public init?(json: JSONValue) {
        guard let fields = json.object else { return nil }
        id = fields["id"]?.string ?? UUID().uuidString
        type = fields["type"]?.string ?? "unknown"
        if let value = fields["target"], value != .null { target = value }
        // Kept within sensible bounds, so a damaged file can't make the grid loop over millions of rows.
        x = min(max(fields["x"]?.int ?? 0, 0), 47)
        y = min(max(fields["y"]?.int ?? 0, 0), 999)
        w = min(max(fields["w"]?.int ?? 1, 1), 48)
        h = min(max(fields["h"]?.int ?? 1, 1), 48)
        label = fields["label"]?.string
        icon = fields["icon"]?.string
        settings = fields["settings"]?.object ?? [:]
        extra = fields.filter { !Self.known.contains($0.key) }
        // Settings that aren't an object are kept as they came.
        if let odd = fields["settings"], odd.object == nil { extra["settings"] = odd }
    }

    public var json: JSONValue {
        var fields = extra
        fields["id"] = .string(id)
        fields["type"] = .string(type)
        if let target { fields["target"] = target }
        fields["x"] = .number(Double(x))
        fields["y"] = .number(Double(y))
        fields["w"] = .number(Double(w))
        fields["h"] = .number(Double(h))
        if let label, !label.isEmpty { fields["label"] = .string(label) }
        if let icon, !icon.isEmpty { fields["icon"] = .string(icon) }
        if !settings.isEmpty || extra["settings"] == nil { fields["settings"] = .object(settings) }
        return .object(fields)
    }

    public var rect: GridRect {
        get { GridRect(x: x, y: y, w: w, h: h) }
        set { x = newValue.x; y = newValue.y; w = newValue.w; h = newValue.h }
    }

    /// The target as an Indigo ID.
    public var targetID: Int? { target?.int }
    /// The target as a plan or screen ID.
    public var targetUUID: UUID? { target?.string.flatMap(UUID.init(uuidString:)) }

    public func bool(_ key: String, default value: Bool) -> Bool { settings[key]?.bool ?? value }
    public func int(_ key: String, default value: Int) -> Int { settings[key]?.int ?? value }
    public func string(_ key: String, default value: String) -> String { settings[key]?.string ?? value }
}
