import Foundation

// Dashboard themes (owner, 19 November 2026): a theme changes surfaces only, never the state colours
// (`StateTone` stays identical in every theme). It sets the page behind the widgets (a colour or a gentle
// two-colour gradient, never a photo), the widget panels (fill, edge, opacity or glass, corner radius), the
// text (colour, standard or rounded, optionally heavier, optionally large readings), an accent for things
// that aren't states (headings, group titles, the editor's selection) and the five group panel colours.
// Every theme has a Light and a Dark variant. Standard is exactly the look from before themes: all its
// colours are nil, which the views read as "the system colour used before".

// MARK: - Colour

/// An opaque sRGB colour, stored as "#RRGGBB".
public struct ThemeColor: Hashable, Sendable, CustomStringConvertible {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    /// "#RRGGBB" or "RRGGBB"; nil for anything else.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    public var hex: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    public var description: String { hex }

    /// This colour at `opacity` drawn over `under` (an opaque result).
    public func over(_ under: ThemeColor, opacity: Double) -> ThemeColor {
        let a = min(max(opacity, 0), 1)
        return ThemeColor(red: red * a + under.red * (1 - a), green: green * a + under.green * (1 - a),
                          blue: blue * a + under.blue * (1 - a))
    }

    /// Halfway between two colours (the middle of a gradient).
    public func mixed(with other: ThemeColor) -> ThemeColor { other.over(self, opacity: 0.5) }

    /// WCAG 2 relative luminance.
    public var luminance: Double {
        func channel(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    /// Hue in degrees (0–360), saturation and brightness (0–1).
    public var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let maxC = max(red, green, blue), minC = min(red, green, blue), delta = maxC - minC
        var hue = 0.0
        if delta > 0 {
            if maxC == red { hue = 60 * ((green - blue) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == green { hue = 60 * ((blue - red) / delta + 2) }
            else { hue = 60 * ((red - green) / delta + 4) }
        }
        if hue < 0 { hue += 360 }
        return (hue, maxC == 0 ? 0 : delta / maxC, maxC)
    }
}

/// Text contrast, as WCAG 2 measures it.
public enum ThemeContrast {
    /// Ordinary text: 4.5 to 1 (WCAG AA).
    public static let text = 4.5
    /// Large or bold text (headings, group titles): 3 to 1.
    public static let large = 3.0

    /// The contrast ratio between two colours, 1 to 21.
    public static func ratio(_ a: ThemeColor, _ b: ThemeColor) -> Double {
        let la = a.luminance, lb = b.luminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

// MARK: - A theme

/// The five group panel colours, by the key a Group widget stores (`colour`).
public enum ThemeGroupColor: String, CaseIterable, Identifiable, Sendable {
    case grey, blue, amber, purple, dark
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .grey: return "Gray"
        case .blue: return "Blue"
        case .amber: return "Amber"
        case .purple: return "Purple"
        case .dark: return "Dark"
        }
    }
    /// How strongly the group's colour is laid over the page (as before themes).
    public var opacity: Double {
        switch self {
        case .grey: return 0.30
        case .dark: return 0.55
        default: return 0.22
        }
    }
}

/// One appearance (Light or Dark) of a theme. A nil colour is the system colour used before themes.
public struct ThemeVariant: Equatable, Sendable {
    /// The page behind the widgets, and the top of the gradient when `page2` is set.
    public var page: ThemeColor? = nil
    /// The gradient's bottom colour, or nil for a plain page.
    public var page2: ThemeColor? = nil
    public var panel: ThemeColor? = nil
    public var edge: ThemeColor? = nil
    public var text: ThemeColor? = nil
    public var accent: ThemeColor? = nil
    /// How solid the panels are (1 is solid). Below 1 with `glass`, the panels are frosted glass.
    public var panelOpacity: Double = 1
    public var glass = false
    public var groups: [ThemeGroupColor: ThemeColor] = [:]
    /// Fields this build doesn't know.
    public var extra: [String: JSONValue] = [:]

    public init(page: ThemeColor? = nil, page2: ThemeColor? = nil, panel: ThemeColor? = nil, edge: ThemeColor? = nil,
                text: ThemeColor? = nil, accent: ThemeColor? = nil, panelOpacity: Double = 1, glass: Bool = false,
                groups: [ThemeGroupColor: ThemeColor] = [:]) {
        self.page = page
        self.page2 = page2
        self.panel = panel
        self.edge = edge
        self.text = text
        self.accent = accent
        self.panelOpacity = panelOpacity
        self.glass = glass
        self.groups = groups
    }

    private static let known: Set<String> = ["page", "page2", "panel", "edge", "text", "accent", "panelOpacity", "glass", "groups"]

    public init(json: JSONValue?) {
        let fields = json?.object ?? [:]
        func colour(_ key: String) -> ThemeColor? { fields[key]?.string.flatMap(ThemeColor.init(hex:)) }
        page = colour("page")
        page2 = colour("page2")
        panel = colour("panel")
        edge = colour("edge")
        text = colour("text")
        accent = colour("accent")
        panelOpacity = min(max(fields["panelOpacity"]?.double ?? 1, 0.05), 1)
        glass = fields["glass"]?.bool ?? false
        for (key, value) in fields["groups"]?.object ?? [:] {
            if let group = ThemeGroupColor(rawValue: key), let c = value.string.flatMap(ThemeColor.init(hex:)) { groups[group] = c }
        }
        extra = fields.filter { !Self.known.contains($0.key) }
    }

    public var json: JSONValue {
        var fields = extra
        if let page { fields["page"] = .string(page.hex) }
        if let page2 { fields["page2"] = .string(page2.hex) }
        if let panel { fields["panel"] = .string(panel.hex) }
        if let edge { fields["edge"] = .string(edge.hex) }
        if let text { fields["text"] = .string(text.hex) }
        if let accent { fields["accent"] = .string(accent.hex) }
        if panelOpacity < 1 { fields["panelOpacity"] = .number((panelOpacity * 100).rounded() / 100) }
        if glass { fields["glass"] = .bool(true) }
        if !groups.isEmpty {
            fields["groups"] = .object(Dictionary(uniqueKeysWithValues: groups.map { ($0.key.rawValue, .string($0.value.hex)) }))
        }
        return .object(fields)
    }

    /// Whether the panels let the page show through (glass, or less than solid).
    public var isTranslucent: Bool { panelOpacity < 0.999 }
}

/// The system colours a nil colour stands for, for the contrast checks and as a custom theme's starting
/// point (iOS's grouped backgrounds, label and separator; the app's accent blue).
public enum ThemeSystemColors {
    public static func page(dark: Bool) -> ThemeColor { ThemeColor(hex: dark ? "#000000" : "#F2F2F7")! }
    public static func panel(dark: Bool) -> ThemeColor { ThemeColor(hex: dark ? "#1C1C1E" : "#FFFFFF")! }
    public static func edge(dark: Bool) -> ThemeColor { ThemeColor(hex: dark ? "#38383A" : "#C6C6C8")! }
    public static func text(dark: Bool) -> ThemeColor { ThemeColor(hex: dark ? "#FFFFFF" : "#000000")! }
    public static func accent(dark: Bool) -> ThemeColor { ThemeColor(hex: dark ? "#4D8DFF" : "#296BE6")! }
    public static func group(_ group: ThemeGroupColor, dark: Bool) -> ThemeColor {
        switch group {
        case .grey: return ThemeColor(hex: "#8E8E93")!
        case .blue: return ThemeColor(hex: dark ? "#0A84FF" : "#007AFF")!
        case .amber: return ThemeColor(hex: dark ? "#FF9F0A" : "#FF9500")!
        case .purple: return ThemeColor(hex: dark ? "#5E5CE6" : "#5856D6")!
        case .dark: return text(dark: dark)
        }
    }

    /// A variant with every colour filled in (nil ones from the system).
    public static func filled(_ variant: ThemeVariant, dark: Bool) -> ThemeVariant {
        var v = variant
        v.page = v.page ?? page(dark: dark)
        v.panel = v.panel ?? panel(dark: dark)
        v.edge = v.edge ?? edge(dark: dark)
        v.text = v.text ?? text(dark: dark)
        v.accent = v.accent ?? accent(dark: dark)
        for g in ThemeGroupColor.allCases where v.groups[g] == nil { v.groups[g] = group(g, dark: dark) }
        return v
    }
}

/// A dashboard theme: a name, a Light and a Dark variant, and how its words and panels are shaped.
public struct DashboardTheme: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var light: ThemeVariant
    public var dark: ThemeVariant
    /// Panels' corner radius in points; nil is 14, as before themes.
    public var cornerRadius: Double? = nil
    /// Words in the rounded design.
    public var rounded = false
    /// Readings (temperatures, levels) drawn larger.
    public var largeNumbers = false
    /// Heavier words and firmer panel edges.
    public var heavyText = false
    public var extra: [String: JSONValue] = [:]

    public init(id: String = UUID().uuidString, name: String, light: ThemeVariant = ThemeVariant(), dark: ThemeVariant = ThemeVariant(),
                cornerRadius: Double? = nil, rounded: Bool = false, largeNumbers: Bool = false, heavyText: Bool = false) {
        self.id = id
        self.name = name
        self.light = light
        self.dark = dark
        self.cornerRadius = cornerRadius
        self.rounded = rounded
        self.largeNumbers = largeNumbers
        self.heavyText = heavyText
    }

    public var isBuiltIn: Bool { BuiltInThemes.ids.contains(id) }

    public func variant(dark: Bool) -> ThemeVariant { dark ? self.dark : light }

    private static let known: Set<String> = ["id", "name", "light", "dark", "cornerRadius", "rounded", "largeNumbers", "heavyText"]

    public init?(json: JSONValue) {
        guard let fields = json.object, let id = fields["id"]?.string, !id.isEmpty else { return nil }
        self.id = id
        name = fields["name"]?.string ?? "Theme"
        light = ThemeVariant(json: fields["light"])
        dark = ThemeVariant(json: fields["dark"])
        cornerRadius = fields["cornerRadius"]?.double.map { min(max($0, 0), 32) }
        rounded = fields["rounded"]?.bool ?? false
        largeNumbers = fields["largeNumbers"]?.bool ?? false
        heavyText = fields["heavyText"]?.bool ?? false
        extra = fields.filter { !Self.known.contains($0.key) }
    }

    public var json: JSONValue {
        var fields = extra
        fields["id"] = .string(id)
        fields["name"] = .string(name)
        fields["light"] = light.json
        fields["dark"] = dark.json
        if let cornerRadius { fields["cornerRadius"] = .number(cornerRadius.rounded()) }
        if rounded { fields["rounded"] = .bool(true) }
        if largeNumbers { fields["largeNumbers"] = .bool(true) }
        if heavyText { fields["heavyText"] = .bool(true) }
        return .object(fields)
    }

    /// A copy with a new id and name, to edit as a custom theme. Nil colours are filled in from the system, so
    /// the editor shows the colours actually seen.
    public func duplicate(named newName: String) -> DashboardTheme {
        var copy = self
        copy.id = UUID().uuidString
        copy.name = newName
        copy.light = ThemeSystemColors.filled(light, dark: false)
        copy.dark = ThemeSystemColors.filled(dark, dark: true)
        copy.cornerRadius = cornerRadius ?? 14
        return copy
    }
}

// MARK: - Contrast checks

/// One readability check of a theme: what is measured, the ratio found and the least allowed.
public struct ThemeCheck: Equatable, Sendable, Identifiable {
    public var dark: Bool
    public var what: String
    public var ratio: Double
    public var needed: Double
    public var id: String { "\(dark)-\(what)" }
    public var passes: Bool { ratio + 0.005 >= needed }

    /// "Dark: text on panels is 3.2 to 1 (needs 4.5)".
    public var sentence: String {
        String(format: "%@: %@ %.1f to 1%@", dark ? "Dark" : "Light", what, ratio, passes ? "" : String(format: " (needs %.1f)", needed))
    }
}

extension DashboardTheme {
    /// Every readability check, both variants: words on the page and on panels at 4.5 to 1; the accent (used
    /// for headings and titles, which are large or bold) and group titles on their panels at 3 to 1. A glass
    /// panel is measured as it looks over each end of the page, which is also how it looks made solid.
    public var checks: [ThemeCheck] {
        [false, true].flatMap { dark -> [ThemeCheck] in
            let v = ThemeSystemColors.filled(variant(dark: dark), dark: dark)
            let text = v.text!
            let stops = [v.page!] + (v.page2.map { [$0] } ?? [])
            func worst(_ colours: [ThemeColor], against c: ThemeColor) -> Double {
                colours.map { ThemeContrast.ratio($0, c) }.min() ?? 21
            }
            var list: [ThemeCheck] = []
            list.append(ThemeCheck(dark: dark, what: "words on the page", ratio: worst(stops, against: text), needed: ThemeContrast.text))
            let panels = stops.map { v.panel!.over($0, opacity: v.panelOpacity) }
            list.append(ThemeCheck(dark: dark, what: "words on panels", ratio: worst(panels, against: text), needed: ThemeContrast.text))
            list.append(ThemeCheck(dark: dark, what: "headings in the accent color", ratio: worst(stops, against: v.accent!), needed: ThemeContrast.large))
            for g in ThemeGroupColor.allCases {
                let fills = stops.map { v.groups[g]!.over($0, opacity: g.opacity) }
                // The colour the title is actually drawn in (see `groupTitleUsesAccent`).
                let title = groupTitleUsesAccent(g, dark: dark) ? v.accent! : text
                list.append(ThemeCheck(dark: dark, what: "titles on \(g.label.lowercased()) groups", ratio: worst(fills, against: title),
                                       needed: ThemeContrast.large))
            }
            return list
        }
    }

    /// Whether a group's title is drawn in the theme's accent: only when the theme has one and it reaches 3 to 1
    /// on that group's fill over every end of the page, in this variant. Otherwise the title is in the words colour,
    /// so a group colour the accent can't be read on (a dark group under a blue accent) still has a readable title.
    public func groupTitleUsesAccent(_ group: ThemeGroupColor, dark: Bool) -> Bool {
        guard let accent = variant(dark: dark).accent else { return false }
        let v = ThemeSystemColors.filled(variant(dark: dark), dark: dark)
        let stops = [v.page!] + (v.page2.map { [$0] } ?? [])
        let worst = stops.map { ThemeContrast.ratio(v.groups[group]!.over($0, opacity: group.opacity), accent) }.min() ?? 21
        return worst + 0.005 >= ThemeContrast.large
    }

    /// The checks that fail; a theme with any can't be saved.
    public var contrastProblems: [ThemeCheck] { checks.filter { !$0.passes } }

    /// Whether red and green appear together anywhere in the theme (the owner is color-blind: never red next to
    /// green). A warning, not a refusal.
    public var mixesRedAndGreen: Bool {
        var colours: [ThemeColor] = []
        for v in [light, dark] {
            colours += [v.page, v.page2, v.panel, v.edge, v.text, v.accent].compactMap { $0 }
            colours += v.groups.values
        }
        return colours.contains(where: ThemePalette.isRed) && colours.contains(where: ThemePalette.isGreen)
    }
}

// MARK: - The palette

/// The curated swatches the theme editor offers: neutrals, blues, purples and warm ambers and browns. No
/// greens and no reds, so no theme made from them can put red beside green (the owner is color-blind).
public enum ThemePalette {
    public static let swatches: [(name: String, color: ThemeColor)] = [
        ("White", "#FFFFFF"), ("Paper", "#F4EFE4"), ("Mist", "#F2F2F7"), ("Silver", "#DEDEE3"), ("Gray", "#8E8E93"),
        ("Slate", "#4A4F5C"), ("Graphite", "#2C2C30"), ("Charcoal", "#1C1C1E"), ("Black", "#000000"),
        ("Ice", "#D9E6F7"), ("Sky", "#8FB3FF"), ("Blue", "#296BE6"), ("Cobalt", "#1A3F8F"), ("Navy", "#0F1B30"),
        ("Lavender", "#EADFF5"), ("Violet", "#7D6AA8"), ("Indigo", "#4B2FA0"), ("Plum", "#22183A"),
        ("Cream", "#FBF3DC"), ("Sand", "#E3B565"), ("Amber", "#C98A2B"), ("Orange", "#E07B10"), ("Bronze", "#8A5300"),
        ("Brown", "#3E2F1E"), ("Espresso", "#1E1B16"),
    ].map { ($0.0, ThemeColor(hex: $0.1)!) }

    /// Reddish: a saturated colour with a hue near 0 degrees.
    public static func isRed(_ c: ThemeColor) -> Bool {
        let (h, s, b) = c.hsb
        return s > 0.45 && b > 0.3 && (h < 14 || h > 340)
    }

    /// Greenish: a saturated colour with a hue between yellow-green and teal.
    public static func isGreen(_ c: ThemeColor) -> Bool {
        let (h, s, b) = c.hsb
        return s > 0.3 && b > 0.25 && h > 80 && h < 165
    }
}

// MARK: - Built-in themes

public enum BuiltInThemes {
    public static let standardID = "standard"
    public static let wallPanelID = "wallPanel"
    public static let paperID = "paper"
    public static let glassID = "glass"
    public static let highContrastID = "highContrast"

    private static func c(_ hex: String) -> ThemeColor { ThemeColor(hex: hex)! }

    /// Exactly the look from before themes: every colour the system's.
    public static let standard = DashboardTheme(id: standardID, name: "Standard")

    /// For kiosk iPads at night: true black, dimmer panels and words, larger readings.
    public static let wallPanel = DashboardTheme(
        id: wallPanelID, name: "Wall Panel",
        light: ThemeVariant(page: c("#DEDEE3"), panel: c("#ECECEF"), edge: c("#C4C4CA"), text: c("#1C1C1E"), accent: c("#2F5FB3"),
                            groups: [.grey: c("#8E8E93"), .blue: c("#3A6BC4"), .amber: c("#C98A2B"), .purple: c("#6B5BA8"), .dark: c("#1C1C1E")]),
        dark: ThemeVariant(page: c("#000000"), panel: c("#121214"), edge: c("#26262A"), text: c("#C8C8CC"), accent: c("#7A9CD6"),
                           groups: [.grey: c("#5A5A60"), .blue: c("#3A5A99"), .amber: c("#A86A1E"), .purple: c("#5B4A9E"), .dark: c("#3A3A3E")]),
        cornerRadius: 12, largeNumbers: true)

    /// Warm off-white paper and flat panels.
    public static let paper = DashboardTheme(
        id: paperID, name: "Paper",
        light: ThemeVariant(page: c("#F4EFE4"), panel: c("#FBF8F1"), edge: c("#DED5C3"), text: c("#2B261F"), accent: c("#8A5300"),
                            groups: [.grey: c("#8C8578"), .blue: c("#4A6FA5"), .amber: c("#C98A2B"), .purple: c("#7D6AA8"), .dark: c("#3B352B")]),
        dark: ThemeVariant(page: c("#1E1B16"), panel: c("#29251E"), edge: c("#3E382D"), text: c("#ECE5D6"), accent: c("#E3B565"),
                           groups: [.grey: c("#8C8578"), .blue: c("#4A6FA5"), .amber: c("#C98A2B"), .purple: c("#7D6AA8"), .dark: c("#000000")]),
        cornerRadius: 10)

    /// Frosted glass panels over a gentle blue-to-lavender gradient.
    public static let glass = DashboardTheme(
        id: glassID, name: "Glass",
        light: ThemeVariant(page: c("#D9E6F7"), page2: c("#EADFF5"), panel: c("#FFFFFF"), edge: c("#FFFFFF"), text: c("#10131A"),
                            accent: c("#2A55A8"), panelOpacity: 0.55, glass: true),
        dark: ThemeVariant(page: c("#0F1B30"), page2: c("#22183A"), panel: c("#FFFFFF"), edge: c("#5A6480"), text: c("#F2F4F8"),
                           accent: c("#9DB8F0"), panelOpacity: 0.12, glass: true, groups: [.dark: c("#000000")]),
        cornerRadius: 18, rounded: true)

    /// Solid panels with firm edges and heavier words. Used by itself when Increase Contrast is on.
    public static let highContrast = DashboardTheme(
        id: highContrastID, name: "High Contrast",
        light: ThemeVariant(page: c("#FFFFFF"), panel: c("#FFFFFF"), edge: c("#000000"), text: c("#000000"), accent: c("#1A3F8F"),
                            groups: [.grey: c("#6E6E73"), .blue: c("#1A4FB8"), .amber: c("#B25F00"), .purple: c("#4B2FA0"), .dark: c("#000000")]),
        dark: ThemeVariant(page: c("#000000"), panel: c("#000000"), edge: c("#FFFFFF"), text: c("#FFFFFF"), accent: c("#8FB3FF"),
                           groups: [.grey: c("#A0A0A6"), .blue: c("#5C8DFF"), .amber: c("#FFB04A"), .purple: c("#A792FF"), .dark: c("#FFFFFF")]),
        cornerRadius: 12, heavyText: true)

    public static let all: [DashboardTheme] = [standard, wallPanel, paper, glass, highContrast]
    public static let ids: Set<String> = Set(all.map(\.id))
}

// MARK: - Which theme shows

/// The themes named at each level for what is being shown. Nil at a level passes the choice down.
public struct ThemeLevels: Equatable, Sendable {
    public var dashboard: String?
    public var dashboardNight: String?
    public var profile: String?
    public var profileNight: String?
    public var house: String?
    public var houseNight: String?

    public init(dashboard: String? = nil, dashboardNight: String? = nil, profile: String? = nil, profileNight: String? = nil,
                house: String? = nil, houseNight: String? = nil) {
        self.dashboard = dashboard
        self.dashboardNight = dashboardNight
        self.profile = profile
        self.profileNight = profileNight
        self.house = house
        self.houseNight = houseNight
    }
}

public enum ThemeResolver {
    /// The theme to show: the active profile's > the dashboard's own > the house default > Standard (owner,
    /// 19 November 2026: a person's own theme wins over a dashboard's). Each level may name a night theme,
    /// used instead of its day theme while it is night (a level with only a night theme passes the day down). A theme that no longer exists (deleted) passes the
    /// choice down too. With Increase Contrast on, High Contrast, whatever was chosen.
    public static func resolve(_ levels: ThemeLevels, isNight: Bool, increaseContrast: Bool,
                               exists: (String) -> Bool) -> String {
        if increaseContrast { return BuiltInThemes.highContrastID }
        func pick(_ day: String?, _ night: String?) -> String? {
            let wanted = isNight ? (night ?? day) : day
            if let wanted, exists(wanted) { return wanted }
            // A night theme that was deleted falls back to that level's day theme.
            if isNight, let day, exists(day) { return day }
            return nil
        }
        return pick(levels.profile, levels.profileNight)
            ?? pick(levels.dashboard, levels.dashboardNight)
            ?? pick(levels.house, levels.houseNight)
            ?? BuiltInThemes.standardID
    }

    /// Whether it is night for themes: the plugin's sunrise and sunset when there are any (darkness at
    /// least half, at the possibly pretend time), otherwise Indigo's isDaylight variable, otherwise day.
    /// Developer mode can say day or night outright.
    public static func isNight(darkness: Double?, isDaylight: String?, developer: Bool? = nil) -> Bool {
        if let developer { return developer }
        if let darkness { return darkness >= 0.5 }
        switch isDaylight?.lowercased() {
        case "false": return true
        default: return false
        }
    }
}

// MARK: - The shared document

/// Everything themes keep for one house: the house default (and its night theme), each profile's theme
/// (and night theme),
/// and the custom themes. One small file on the device, shared through the plugin as document kind
/// `themes` (id `all`), like names. Fields this build doesn't know are kept and written back.
public struct ThemeDocument: Equatable, Sendable {
    public var houseDefault: String? = nil
    public var houseNight: String? = nil
    /// Profile id to theme id.
    public var profiles: [UUID: String] = [:]
    /// Profile id to its night theme id.
    public var profileNights: [UUID: String] = [:]
    public var themes: [DashboardTheme] = []
    public var extra: [String: JSONValue] = [:]
    /// Entries of `themes` that couldn't be read; written back unchanged.
    public var unreadableThemes: [JSONValue] = []

    private static let known: Set<String> = ["houseDefault", "houseNight", "profiles", "profileNights", "themes"]

    public init() {}

    public init(json: JSONValue) {
        let fields = json.object ?? [:]
        houseDefault = fields["houseDefault"]?.string
        houseNight = fields["houseNight"]?.string
        for (key, value) in fields["profiles"]?.object ?? [:] {
            if let id = UUID(uuidString: key), let theme = value.string, !theme.isEmpty { profiles[id] = theme }
        }
        for (key, value) in fields["profileNights"]?.object ?? [:] {
            if let id = UUID(uuidString: key), let theme = value.string, !theme.isEmpty { profileNights[id] = theme }
        }
        for entry in fields["themes"]?.array ?? [] {
            // A built-in's id can't be taken by a custom theme.
            if let theme = DashboardTheme(json: entry), !BuiltInThemes.ids.contains(theme.id) { themes.append(theme) }
            else { unreadableThemes.append(entry) }
        }
        extra = fields.filter { !Self.known.contains($0.key) }
    }

    public init?(data: Data) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), value.object != nil else { return nil }
        self.init(json: value)
    }

    public var json: JSONValue {
        var fields = extra
        if let houseDefault { fields["houseDefault"] = .string(houseDefault) }
        if let houseNight { fields["houseNight"] = .string(houseNight) }
        if !profiles.isEmpty {
            fields["profiles"] = .object(Dictionary(uniqueKeysWithValues: profiles.map { ($0.key.uuidString, .string($0.value)) }))
        }
        if !profileNights.isEmpty {
            fields["profileNights"] = .object(Dictionary(uniqueKeysWithValues: profileNights.map { ($0.key.uuidString, .string($0.value)) }))
        }
        fields["themes"] = .array(themes.map(\.json) + unreadableThemes)
        return .object(fields)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(json)
    }

    /// A built-in or custom theme by id.
    public func theme(_ id: String) -> DashboardTheme? {
        BuiltInThemes.all.first { $0.id == id } ?? themes.first { $0.id == id }
    }

    /// Built-ins first, then the custom themes by name.
    public var allThemes: [DashboardTheme] {
        BuiltInThemes.all + themes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
