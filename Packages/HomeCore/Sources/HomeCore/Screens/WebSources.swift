import Foundation

/// The pages a Web Page widget can show without anybody typing an address (owner, 16 November 2026: one widget with
/// a choice of sources, none with a place of privilege). One row each in `WebSource.all`; where each site allows
/// this, and when that was read, is in `Docs/Weather Sources.md`. A feature in testing
/// (`TestingFeature.weatherSources`).
///
/// **How a choice is stored, so that nothing is lost where the choice isn't offered** (build 85 and earlier, and a
/// device with the feature off):
/// - Windy's two keep the widget types those builds know (`windy`, `windyForecast`), with the settings they know.
/// - Every other source is an ordinary `web` widget whose `address` is the page's, with `{lat}` and `{lon}` in it,
///   which those builds show as they show any address. Beside it are `source` (which one) and `sourceAddress` (the
///   address that was written), which they keep without knowing them.
/// - When `address` is no longer what was written, somebody changed it on such a device. The change wins: the widget
///   is then a plain address (`of`).
public struct WebSource: Identifiable, Sendable {
    /// One of a source's own settings.
    public struct Option: Identifiable, Sendable {
        public enum Values: Sendable {
            case choice(String, [(String, String)])
            case number(Int, ClosedRange<Int>)
        }
        public let key: String
        public let label: String
        public let values: Values
        public var id: String { key }
    }

    /// Stored in the widget, so never changed.
    public let id: String
    /// In the list of sources: what it shows, then whose it is.
    public let name: String
    /// What the widget calls it while it has no name of its own.
    public let title: String
    public let symbol: String
    /// Whose page it is and what to know about it, under the choice.
    public let about: String
    /// The widget type it is stored as.
    public let type: String
    public let options: [Option]
    /// "Shown" while nobody has chosen: "inline" (in the widget) or "auto" (a button when the widget is too small).
    public let shown: String
    /// Other sites of the same company its page may move to.
    public let hosts: [String]
    /// The least size it can be read at, in points; nil for a map, which works at any size.
    let least: @Sendable (ScreenWidget) -> CGSize?
    /// The page's address with `{lat}` and `{lon}` in it.
    let address: @Sendable (ScreenWidget) -> String

    public func needs(_ widget: ScreenWidget) -> CGSize? { least(widget) }
    public func template(_ widget: ScreenWidget) -> String { address(widget) }

    /// The address for a place, coordinates to two decimals.
    public func url(_ widget: ScreenWidget, latitude: Double, longitude: Double) -> URL? {
        URL(string: Self.fill(template(widget), latitude: latitude, longitude: longitude))
    }

    /// By what they show and then by name, so none comes first for being ours.
    public static let all: [WebSource] = [
        WebSource(
            id: "nwsForecast", name: "Forecast: National Weather Service", title: "Forecast", symbol: "calendar.day.timeline.left",
            about: "weather.gov, the forecast of the US National Weather Service for the place: now, the next seven days, and warnings. Only places in the United States.",
            type: "web",
            options: [units("\u{00B0}F, mph", "\u{00B0}C, km/h")],
            shown: "auto", hosts: [], least: { _ in CGSize(width: 600, height: 420) },
            address: { "https://forecast.weather.gov/MapClick.php?lat={lat}&lon={lon}&unit=\($0.string("units", default: "us") == "metric" ? 1 : 0)&lg=english" }),
        WebSource(
            id: "windyForecast", name: "Forecast: Windy", title: "Forecast", symbol: "calendar.day.timeline.left",
            about: "Windy.com\u{2019}s forecast: the days ahead, hour by hour.",
            type: "windyForecast",
            options: [units("\u{00B0}F, mph, inches", "\u{00B0}C, km/h, mm"),
                      Option(key: "fit", label: "Size", values: .choice("fill", [
                        ("fill", "Zoom to fill the widget"), ("actual", "Actual size"),
                      ]))],
            shown: "auto", hosts: ["windy.com"],
            // Windy's table is about 190 points tall whatever the width (seen: three days across at 740
            // points). A dashboard's rows are as tall as its cells are wide (74 to 128 points), so that is two rows
            // where cells are large and three where they are small; taller than that is only empty space.
            least: { _ in CGSize(width: 560, height: 180) },
            // `type=forecast`, read from Windy's embed script.
            address: {
                let us = $0.string("units", default: "us") == "us"
                return "https://embed.windy.com/embed2.html?type=forecast&location=coordinates&lat={lat}&lon={lon}"
                    + "&detailLat={lat}&detailLon={lon}&detail=true&zoom=8&metricWind=\(us ? "mph" : "km/h")"
                    + "&metricTemp=%C2%B0\(us ? "F" : "C")&metricRain=\(us ? "in" : "mm")"
            }),
        WebSource(
            id: "yr", name: "Forecast: Yr", title: "Forecast", symbol: "calendar.day.timeline.left",
            about: "yr.no, from the Norwegian Meteorological Institute and the broadcaster NRK, for anywhere in the world. Always in \u{00B0}C, meters per second and millimeters.",
            type: "web",
            options: [Option(key: "days", label: "Shows", values: .choice("week", [
                        ("week", "The next 8 days"), ("day", "The next 24 hours"),
                      ])),
                      Option(key: "mode", label: "Colors", values: .choice("light", [("light", "Light"), ("dark", "Dark")]))],
            shown: "auto", hosts: [],
            least: { $0.string("days", default: "week") == "day" ? CGSize(width: 300, height: 320) : CGSize(width: 340, height: 420) },
            address: {
                "https://www.yr.no/en/content/{lat},{lon}/\($0.string("days", default: "week") == "day" ? "card" : "table").html"
                    + ($0.string("mode", default: "light") == "dark" ? "?mode=dark" : "")
            }),
        WebSource(
            id: "nwsRadar", name: "Radar: National Weather Service", title: "Weather radar", symbol: "dot.radiowaves.left.and.right",
            about: "radar.weather.gov, the radar of the US National Weather Service around the place, with its warnings. Only the United States and its territories.",
            type: "web", options: [], shown: "auto", hosts: [], least: { _ in CGSize(width: 320, height: 320) },
            address: { _ in "https://radar.weather.gov/location?lat={lat}&lon={lon}" }),
        WebSource(
            id: "rainviewer", name: "Radar: RainViewer", title: "Weather radar", symbol: "dot.radiowaves.left.and.right",
            about: "RainViewer.com\u{2019}s moving rain and snow radar, in shades of blue, for most countries that have radar.",
            type: "web",
            options: [Option(key: "zoom", label: "Zoom", values: .number(6, 3...9))],
            shown: "inline", hosts: [], least: { _ in nil },
            // The embed page's own parameters: the place and zoom, no full-screen button, playing, coverage and
            // legend shown, the blue color scheme (never red beside green), 83% opaque, smoothed, with snow.
            address: { "https://www.rainviewer.com/map.html?loc={lat},{lon},\(number($0, "zoom", 6, 3...9))&oF=0&oAP=1&oC=1&oCS=1&c=1&o=83&sm=1&sn=1" }),
        WebSource(
            id: "windyMap", name: "Weather map: Windy", title: "Weather map", symbol: "cloud.sun.rain",
            about: "Windy.com\u{2019}s live map: radar, wind, rain, temperature or clouds.",
            type: "windy",
            options: [Option(key: "overlay", label: "Shows", values: .choice("radar", [
                        ("radar", "Weather radar"), ("wind", "Wind"), ("rain", "Rain and thunder"),
                        ("temp", "Temperature"), ("clouds", "Clouds"), ("satellite", "Satellite"),
                      ])),
                      Option(key: "zoom", label: "Zoom", values: .number(7, 3...11)),
                      units("\u{00B0}F, mph", "\u{00B0}C, km/h")],
            shown: "inline", hosts: ["windy.com"], least: { _ in nil },
            address: {
                let overlay = $0.string("overlay", default: "radar"), us = $0.string("units", default: "us") == "us"
                let product = overlay == "radar" || overlay == "satellite" ? overlay : "ecmwf"
                return "https://embed.windy.com/embed2.html?lat={lat}&lon={lon}&detailLat={lat}&detailLon={lon}"
                    + "&zoom=\($0.int("zoom", default: 7))&level=surface&overlay=\(escaped(overlay))&product=\(product)&menu=&message=true"
                    + "&marker=true&calendar=now&pressure=&type=map&location=coordinates&detail="
                    + "&metricWind=\(us ? "mph" : "km/h")&metricTemp=%C2%B0\(us ? "F" : "C")&radarRange=-1"
            }),
    ]

    private static func units(_ us: String, _ metric: String) -> Option {
        Option(key: "units", label: "Units", values: .choice("us", [("us", us), ("metric", metric)]))
    }

    /// A stored number within the source's range: another source's zoom may lie outside it.
    private static func number(_ widget: ScreenWidget, _ key: String, _ usual: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(widget.int(key, default: usual), range.lowerBound), range.upperBound)
    }

    /// A stored word as part of an address; only a damaged or a newer file has one that needs it.
    private static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    // MARK: Coordinates

    /// A latitude or longitude as sent to a site: two decimals, about a kilometer (0.7 miles).
    public static func coordinate(_ value: Double) -> String { String(format: "%.2f", value) }

    public static func wantsPlace(_ address: String) -> Bool { address.contains("{lat}") || address.contains("{lon}") }

    public static func fill(_ address: String, latitude: Double, longitude: Double) -> String {
        address.replacingOccurrences(of: "{lat}", with: coordinate(latitude))
            .replacingOccurrences(of: "{lon}", with: coordinate(longitude))
    }

    // MARK: The choice in a widget

    static let webType = "web"
    private static let sourceKey = "source", writtenKey = "sourceAddress", addressKey = "address", typedKey = "typedAddress"
    private static let widthKey = "embedWidth", heightKey = "embedHeight", showKey = "show"

    /// Whether this widget is one a source is chosen for.
    public static func applies(to widget: ScreenWidget) -> Bool {
        widget.type == webType || all.contains { $0.type == widget.type }
    }

    /// The widget's source; nil is Other, an address of the person's own.
    public static func of(_ widget: ScreenWidget) -> WebSource? {
        guard widget.type == webType else { return all.first { $0.type == widget.type } }
        guard let id = widget.settings[sourceKey]?.string,
              let written = widget.settings[writtenKey]?.string, written == widget.settings[addressKey]?.string else { return nil }
        return all.first { $0.id == id && $0.type == webType }
    }

    /// Chooses a source, or nil for Other. The place, the name and how it is shown stay. An address somebody typed
    /// is put aside and comes back with Other.
    public static func choose(_ source: WebSource?, for widget: inout ScreenWidget) {
        let before = of(widget)
        guard applies(to: widget), before?.id != source?.id else { return }
        if before == nil, let typed = widget.settings[addressKey]?.string, !typed.isEmpty {
            widget.settings[typedKey] = .string(typed)
        }
        for option in before?.options ?? [] where !(source?.accepts(widget.settings[option.key], for: option.key) ?? false) {
            widget.settings[option.key] = nil
        }
        widget.type = source?.type ?? webType
        widget.settings[sourceKey] = nil
        widget.settings[writtenKey] = nil
        widget.settings[addressKey] = nil
        if let source {
            source.write(to: &widget)
        } else {
            widget.settings[addressKey] = widget.settings[typedKey]
            widget.settings[typedKey] = nil
        }
    }

    /// After one of the source's settings changed: the address other builds show follows.
    public static func refresh(_ widget: inout ScreenWidget) { of(widget)?.write(to: &widget) }

    /// An address without line breaks or space round it: its field is several lines high, and a line break goes to the
    /// site as %0A. Also used where one is shown, for an address saved with one.
    public static func clean(_ address: String) -> String {
        address.filter { !$0.isNewline }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Other's address, as typed but for line breaks.
    public static func setAddress(_ address: String, for widget: inout ScreenWidget) {
        widget.settings[sourceKey] = nil
        widget.settings[writtenKey] = nil
        widget.settings[widthKey] = nil
        widget.settings[heightKey] = nil
        widget.settings[addressKey] = .string(clean(address))
    }

    /// Other's address and size, from a site's embed code. A size makes the widget Automatic, so that a page too large
    /// for it is a button, unless somebody chose how it is shown; true when it did.
    @discardableResult public static func take(_ code: EmbedCode, for widget: inout ScreenWidget) -> Bool {
        setAddress(code.address, for: &widget)
        if let width = code.width, let height = code.height {
            widget.settings[widthKey] = .number(Double(width))
            widget.settings[heightKey] = .number(Double(height))
            if widget.settings[showKey] == nil {
                widget.settings[showKey] = .string("auto")
                return true
            }
        }
        return false
    }

    /// The size the embed code asked for: what "Automatic" goes by for an address of the person's own.
    public static func embedSize(_ widget: ScreenWidget) -> CGSize? {
        guard let width = widget.settings[widthKey]?.int, let height = widget.settings[heightKey]?.int,
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private func write(to widget: inout ScreenWidget) {
        guard type == Self.webType else { return }
        widget.settings[Self.sourceKey] = .string(id)
        widget.settings[Self.writtenKey] = .string(template(widget))
        widget.settings[Self.addressKey] = .string(template(widget))
    }

    /// Whether a stored value is one this source has for that setting.
    private func accepts(_ value: JSONValue?, for key: String) -> Bool {
        guard let value, let option = options.first(where: { $0.key == key }) else { return false }
        switch option.values {
        case .choice(_, let choices): return choices.contains { $0.0 == value.string }
        case .number(_, let range): return value.int.map(range.contains) ?? false
        }
    }
}

/// What a web widget sends of a place, in words, for its settings: the owner's iPad once showed another city's
/// weather, and nothing said whether the app or the page had chosen it (16 November 2026).
public enum SentPlace {
    /// Where a place came from.
    public enum Origin: Sendable {
        case widget, device, typed
    }

    public static func words(_ address: String, latitude: Double, longitude: Double, name: String, from origin: Origin) -> String {
        var sent: [String] = []
        if address.contains("{lat}") { sent.append(WebSource.coordinate(latitude)) }
        if address.contains("{lon}") { sent.append(WebSource.coordinate(longitude)) }
        guard !sent.isEmpty else { return none }
        let from: String
        switch origin {
        case .widget: from = "this widget\u{2019}s place" + (name.isEmpty ? "" : ", \(name)")
        case .device: from = "where this device was last found"
        case .typed: from = "the place typed for this device in Settings" + (name.isEmpty ? "" : ", \(name)")
        }
        return "\(sent.joined(separator: ", ")), from \(from)."
    }

    public static let none = "None. The address has no {lat} or {lon} in it."
    public static let unknown = "None yet: there is no place. Give one here, or for this device in Settings."
}
