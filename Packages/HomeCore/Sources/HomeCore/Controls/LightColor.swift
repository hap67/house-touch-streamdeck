import SwiftUI

// MARK: - What a color light reports

/// Color lights (Hue bulbs, RGB nightlights): Indigo dimmers that say `supportsRGB`, `supportsWhite` or
/// `supportsWhiteTemperature`. Their levels (`redLevel`, `greenLevel`, `blueLevel`, `whiteLevel`,
/// `whiteLevel2`, 0 to 100) and `whiteTemperature` (kelvin) are read from the device's dictionary, or from
/// its states when a plugin keeps them there. The white temperature range is the device's plugin
/// properties `WhiteTemperatureMin` / `WhiteTemperatureMax` (Indigo's capability page), 2000 to 6500 K
/// when it gives none.
extension IndigoDevice {
    private func flag(_ key: String) -> Bool { raw[key]?.bool ?? false }

    public var supportsRGB: Bool { kind == .dimmer && (flag("supportsRGB") || flag("supportsColor")) }
    public var supportsWhite: Bool { kind == .dimmer && flag("supportsWhite") }
    public var supportsWhiteTemperature: Bool { kind == .dimmer && flag("supportsWhiteTemperature") }
    /// Two white channels (warm and cool) in place of one white level with a temperature.
    public var supportsTwoWhiteLevels: Bool { kind == .dimmer && flag("supportsTwoWhiteLevels") }
    /// Anything the color section can set.
    public var supportsLightColor: Bool { supportsRGB || supportsWhiteTemperature }

    /// One color level, 0 to 100 (or kelvin for `whiteTemperature`).
    public func colorLevel(_ key: String) -> Double? {
        let level = (raw[key]?.double ?? state(key)?.double).map { max($0, 0) }
        // A kelvin is held to what a light can be (as `LightColor.rgb(kelvin:)` assumes): a huge reported
        // value crashed every widget and marker showing the light, through `Int(_:)` in its name.
        guard key == "whiteTemperature" else { return level }
        return level.map { $0 > 0 ? LightColor.clampKelvin($0) : 0 }
    }

    public var whiteTemperatureRange: ClosedRange<Double> {
        func prop(_ names: [String]) -> Double? {
            for name in names {
                if let value = ownProp(name)?.double ?? raw[name]?.double, value > 0 {
                    return LightColor.clampKelvin(value)
                }
            }
            return nil
        }
        let low = prop(["WhiteTemperatureMin", "whiteTemperatureMin"]) ?? 2000
        let high = prop(["WhiteTemperatureMax", "whiteTemperatureMax"]) ?? 6500
        return low < high ? low...high : 2000...6500
    }

    /// The color the light shows now, or nil when it reports none (all levels zero, or no color support).
    public var lightColor: LightColor? {
        guard supportsLightColor else { return nil }
        let r = colorLevel("redLevel") ?? 0, g = colorLevel("greenLevel") ?? 0, b = colorLevel("blueLevel") ?? 0
        let top = max(r, g, b)
        let white = max(colorLevel("whiteLevel") ?? 0, colorLevel("whiteLevel2") ?? 0)
        if supportsRGB, top > 0.5, top >= white {
            return LightColor(red: r / top, green: g / top, blue: b / top)
        }
        if supportsWhiteTemperature, let kelvin = colorLevel("whiteTemperature"), kelvin > 0 {
            return LightColor(kelvin: kelvin)
        }
        if supportsTwoWhiteLevels, white > 0 {
            // Warm and cool channels: the mix stands for a temperature across the device's range.
            let warm = colorLevel("whiteLevel") ?? 0, cool = colorLevel("whiteLevel2") ?? 0
            let range = whiteTemperatureRange
            return LightColor(kelvin: range.lowerBound + (range.upperBound - range.lowerBound) * cool / max(warm + cool, 1))
        }
        if supportsWhite, white > 0 { return LightColor(kelvin: 4000) }
        return nil
    }
}

// MARK: - A light color

/// A light's color without its brightness: red, green and blue from 0 to 1 with the brightest at 1, or a
/// white given by its temperature. The light's brightness is kept separately and never changed by
/// choosing a color.
public struct LightColor: Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double
    /// Set for a white: its temperature in kelvin.
    public var kelvin: Double?

    public init(red: Double, green: Double, blue: Double) {
        let top = max(red, green, blue, 0.0001)
        self.red = min(max(red / top, 0), 1)
        self.green = min(max(green / top, 0), 1)
        self.blue = min(max(blue / top, 0), 1)
        kelvin = nil
    }

    public init(kelvin: Double) {
        let rgb = Self.rgb(kelvin: kelvin)
        self.init(red: rgb.0, green: rgb.1, blue: rgb.2)
        self.kelvin = kelvin
    }

    /// From a SwiftUI color (the picker): its hue and saturation; how dark it is in the picker is ignored.
    /// Nil for black, which has no hue.
    public init?(_ color: Color) {
        guard let (r, g, b, _) = PlatformColor.components(of: color) else { return nil }
        let clamped = [r, g, b].map { min(max(Double($0), 0), 1) }
        guard (clamped.max() ?? 0) > 0.01 else { return nil }
        self.init(red: clamped[0], green: clamped[1], blue: clamped[2])
    }

    /// For swatches and dots. A white is drawn paler than its red, green and blue (the black-body fit
    /// makes 2200 K look like the Orange swatch on screen, though the bulb looks white in the room).
    public var color: Color {
        guard kelvin != nil else { return Color(.sRGB, red: red, green: green, blue: blue) }
        func pale(_ v: Double) -> Double { v + (1 - v) * 0.45 }
        return Color(.sRGB, red: pale(red), green: pale(green), blue: pale(blue))
    }

    public var isWhite: Bool { kelvin != nil }

    /// Red, green and blue as Indigo's 0 to 100 levels, scaled so the brightest follows `level`.
    public func levels(at level: Double) -> (red: Int, green: Int, blue: Int) {
        func scaled(_ value: Double) -> Int { Int((value * level).rounded()) }
        return (scaled(red), scaled(green), scaled(blue))
    }

    public func distance(to other: LightColor) -> Double {
        let dr = red - other.red, dg = green - other.green, db = blue - other.blue
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    /// The preset this color is, or nil ("Custom").
    public var preset: LightPreset? {
        if let kelvin {
            return LightPreset.all.filter(\.isWhite)
                .min { abs($0.kelvin! - kelvin) < abs($1.kelvin! - kelvin) }
                .flatMap { abs($0.kelvin! - kelvin) <= 250 ? $0 : nil }
        }
        return LightPreset.all
            .min { $0.color.distance(to: self) < $1.color.distance(to: self) }
            .flatMap { $0.color.distance(to: self) <= 0.12 ? $0 : nil }
    }

    public var name: String {
        preset?.name ?? (kelvin.map { "White, \(Int(clampedValue: $0.rounded(.towardZero))) K" } ?? "Custom")
    }

    /// A color temperature held to what a light can be given, 1000 to 40000 kelvin.
    static func clampKelvin(_ kelvin: Double) -> Double { min(max(kelvin, 1000), 40000) }

    /// A color temperature as red, green and blue (Tanner Helland's fit to the black-body curve; close
    /// enough for a swatch, and for an RGB-only light asked for a white).
    public static func rgb(kelvin: Double) -> (Double, Double, Double) {
        let t = min(max(kelvin, 1000), 40000) / 100
        let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
        let g = t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)
        let b = t >= 66 ? 255 : (t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307)
        func unit(_ v: Double) -> Double { min(max(v, 0), 255) / 255 }
        return (unit(r), unit(g), unit(b))
    }
}

/// The swatches every color light offers, each with its name under it (never color alone).
public struct LightPreset: Identifiable, Equatable {
    public let name: String
    public let color: LightColor
    public var id: String { name }
    public var isWhite: Bool { color.isWhite }
    public var kelvin: Double? { color.kelvin }

    public static let all: [LightPreset] = [
        LightPreset(name: "Warm white", color: LightColor(kelvin: 2200)),
        LightPreset(name: "Soft white", color: LightColor(kelvin: 2700)),
        LightPreset(name: "Daylight", color: LightColor(kelvin: 5000)),
        LightPreset(name: "Red", color: LightColor(red: 1, green: 0, blue: 0)),
        LightPreset(name: "Orange", color: LightColor(red: 1, green: 0.45, blue: 0)),
        LightPreset(name: "Yellow", color: LightColor(red: 1, green: 0.85, blue: 0)),
        LightPreset(name: "Blue", color: LightColor(red: 0, green: 0.25, blue: 1)),
        LightPreset(name: "Purple", color: LightColor(red: 0.6, green: 0, blue: 1)),
        LightPreset(name: "Pink", color: LightColor(red: 1, green: 0.25, blue: 0.6)),
    ]

    public init(name: String, color: LightColor) {
        self.name = name
        self.color = color
    }
}

// MARK: - What gets sent

/// Works out `indigo.dimmer.setColorLevels` parameters for one light, keeping its brightness.
///
/// - A color: red, green and blue scaled so the brightest channel is the light's level now; the white
///   channel(s) go to 0 on a light that has one, so the color isn't washed out.
/// - A white, on a light with a white channel: that channel at the light's level (with the temperature
///   when it takes one, or split between warm and cool channels), red, green and blue at 0. On a light
///   without one, the white's red, green and blue are mixed instead.
/// - The temperature slider: the temperature, and on a color light with a white channel, the white
///   channel at the light's level and red, green and blue at 0 (it switches to white).
public enum LightColorCommand {
    /// The level the colors are scaled to: the light's brightness, or full when it is off (choosing a
    /// color for an off light turns it on, as a color light does when it is given levels).
    public static func level(of light: IndigoDevice) -> Double {
        let level = Double(light.brightness ?? 0)
        if level > 0 { return min(level, 100) }
        let top = ["redLevel", "greenLevel", "blueLevel", "whiteLevel", "whiteLevel2"]
            .compactMap { light.colorLevel($0) }.max() ?? 0
        return top > 0 ? min(top, 100) : 100
    }

    public static func parameters(for color: LightColor, light: IndigoDevice) -> [String: Any] {
        let level = Self.level(of: light)
        if let kelvin = color.kelvin, light.supportsWhite || light.supportsTwoWhiteLevels {
            var out = white(kelvin: kelvin, light: light, level: level)
            if light.supportsRGB { out.merge(["redLevel": 0, "greenLevel": 0, "blueLevel": 0]) { $1 } }
            return out
        }
        let rgb = color.levels(at: level)
        var out: [String: Any] = ["redLevel": rgb.red, "greenLevel": rgb.green, "blueLevel": rgb.blue]
        if light.supportsWhite { out["whiteLevel"] = 0 }
        if light.supportsTwoWhiteLevels { out["whiteLevel2"] = 0 }
        return out
    }

    /// The temperature slider.
    public static func parameters(kelvin: Double, light: IndigoDevice) -> [String: Any] {
        let level = Self.level(of: light)
        guard light.supportsWhite || light.supportsTwoWhiteLevels else {
            return ["whiteTemperature": Int(kelvin.rounded())]
        }
        var out = white(kelvin: kelvin, light: light, level: level)
        if light.supportsRGB { out.merge(["redLevel": 0, "greenLevel": 0, "blueLevel": 0]) { $1 } }
        return out
    }

    private static func white(kelvin: Double, light: IndigoDevice, level: Double) -> [String: Any] {
        let range = light.whiteTemperatureRange
        let k = min(max(kelvin, range.lowerBound), range.upperBound)
        if light.supportsTwoWhiteLevels {
            // Warm on whiteLevel, cool on whiteLevel2, the larger at the light's level.
            let cool = (k - range.lowerBound) / (range.upperBound - range.lowerBound)
            let top = max(cool, 1 - cool)
            return ["whiteLevel": Int(((1 - cool) / top * level).rounded()),
                    "whiteLevel2": Int((cool / top * level).rounded())]
        }
        var out: [String: Any] = ["whiteLevel": Int(level.rounded())]
        if light.supportsWhiteTemperature { out["whiteTemperature"] = Int(k.rounded()) }
        return out
    }
}

// MARK: - The one set of control rules

extension DeviceFacts {
    /// The device a color goes to, or nil when this shows no color controls. Sensors and anything
    /// read-only never do. A fixture behind a wall switch shows them only when the fixture itself is a
    /// color light, and then its color goes to the fixture (a smart bulb on a switched circuit takes its
    /// color from Indigo while on/off stays with the switch); a plain fixture behind a switch has none,
    /// even if the switch were to say it supports color, because the switch only cuts its power.
    public var colorDevice: IndigoDevice? {
        guard !isReadOnly, fixture.kind != .sensor, style.semantics == .power, fixture.supportsLightColor else { return nil }
        return fixture
    }

    /// The color to show as a dot beside the icon: the light is on (by its switch, when it has one) and
    /// reports a color.
    public var shownLightColor: LightColor? {
        guard colorDevice != nil else { return nil }
        return Self.shownLightColor(fixture: fixture, acting: device, style: style)
    }

    /// The same rule for plan markers, which are drawn before any `DeviceFacts` exists.
    public static func shownLightColor(fixture: IndigoDevice, acting: IndigoDevice, style: DeviceStyle) -> LightColor? {
        guard fixture.kind != .sensor, style.semantics == .power, fixture.supportsLightColor,
              acting.onState == true else { return nil }
        return fixture.lightColor
    }
}

extension IndigoStore {
    /// The one way a color is set, from the device page and the plan item's sheet. Permissions and
    /// practice mode apply as for every other command.
    public func setColor(_ facts: DeviceFacts, _ color: LightColor) {
        guard let light = facts.colorDevice, OperateRules.check(facts, indigo: self) else { return }
        setColorLevels(light.id, LightColorCommand.parameters(for: color, light: light))
    }

    public func setWhiteTemperature(_ facts: DeviceFacts, _ kelvin: Double) {
        guard let light = facts.colorDevice, light.supportsWhiteTemperature || light.supportsTwoWhiteLevels,
              OperateRules.check(facts, indigo: self) else { return }
        setColorLevels(light.id, LightColorCommand.parameters(kelvin: kelvin, light: light))
    }
}

// MARK: - Sending while a picker drags

/// Sends at most once every 0.3 seconds while a color picker or slider moves, always ending with the
/// latest value (a picker has no "let go", so the last change is sent 0.3 seconds after it at most);
/// `flush` sends the final value at once when a slider is let go.
@MainActor
public final class ColorSendThrottle {
    public static let interval: TimeInterval = 0.3
    private var lastSent = Date.distantPast
    private var pending: (() -> Void)?
    private var timer: Task<Void, Never>?

    public func send(_ action: @escaping () -> Void) {
        let wait = Self.interval - Date().timeIntervalSince(lastSent)
        if wait <= 0, timer == nil {
            fire(action)
            return
        }
        pending = action
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(wait, 0.01)))
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            if let next = self.pending { self.pending = nil; self.fire(next) }
        }
    }

    public func flush(_ action: @escaping () -> Void) {
        timer?.cancel()
        timer = nil
        pending = nil
        fire(action)
    }

    private func fire(_ action: () -> Void) {
        lastSent = Date()
        action()
    }

    public init() {}
}
