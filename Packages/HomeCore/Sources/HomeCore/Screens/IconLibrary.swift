#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// One icon in the library: the name that is stored, and the shape it takes when its device is on.
public struct LibraryIcon: Identifiable, Hashable {
    /// The stored name (the off / closed shape).
    public let name: String
    /// The on / open shape; the same as `name` when the symbol has only one.
    public let active: String
    public var id: String { name }
    public var hasTwoShapes: Bool { name != active }
    /// Words to search by: the name with dots as spaces.
    public var words: String { name.replacingOccurrences(of: "ih.", with: "").replacingOccurrences(of: ".", with: " ") }
    /// What a search matches: the name's words and the words people use for it (owner, 29 November 2026:
    /// searching "alarm" for a panic button found only an alarm clock).
    public var searchWords: String { words + " " + (IconLibrary.alsoCalled[name] ?? "") }
}

/// The icons widgets, screens and (later) plan markers can use: the app's own `ih.*` symbols and a
/// chosen set of Apple's SF Symbols, in groups. All are built into the app, so picking one costs no
/// network traffic. Only the icon's name is stored. The Stream Deck plugin offers the same list.
public enum IconLibrary {
    public struct Group: Identifiable {
        public let name: String
        public let icons: [LibraryIcon]
        public var id: String { name }
        public init(name: String, icons: [LibraryIcon]) { (self.name, self.icons) = (name, icons) }
    }

    /// Draws a library icon: the app's own symbols come from the asset catalogue, the rest from Apple.
    public static func isCustom(_ name: String) -> Bool { name.hasPrefix("ih.") }

    /// The shape of a stored icon for a state. Icons outside the library fall back to Apple's
    /// `.fill` variant when there is one.
    public static func shape(_ name: String, active: Bool) -> String {
        guard active else { return name }
        if let known = byName[name] { return known.active }
        if isCustom(name) { return name }
        return exists(name + ".fill") ? name + ".fill" : name
    }

    /// Extra search words for icons whose names don't say what people look for.
    public static let alsoCalled: [String: String] = [
        "light.beacon.max": "panic alarm siren emergency strobe",
        "light.beacon.min": "panic alarm siren emergency strobe",
        "sos": "panic alarm emergency help",
        "sos.circle": "panic alarm emergency help",
        "exclamationmark.octagon": "panic alarm emergency stop warning",
        "exclamationmark.triangle": "alarm warning alert",
        "bell.and.waves.left.and.right": "panic alarm siren ringing",
        "exclamationmark.shield": "panic alarm security intruder",
        "alarm": "clock wake",
        "ih.light.shelf": "cabinet under counter strip display bookcase hutch",
    ]

    /// Whether it is one of the library's own.
    public static func contains(_ name: String) -> Bool { byName[name] != nil }

    public static let groups: [Group] = build()

    private static let byName: [String: LibraryIcon] =
        Dictionary(groups.flatMap(\.icons).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

    /// Whether this system has an SF Symbol of that name.
    private static func exists(_ name: String) -> Bool {
        #if canImport(UIKit)
        UIImage(systemName: name) != nil
        #else
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        #endif
    }

    /// "name" has one shape; "name+" adds `.fill` when on; "off>on" names both shapes.
    private static func build() -> [Group] {
        func group(_ name: String, _ list: String, custom: Bool = false) -> Group {
            var seen = Set<String>()
            let icons: [LibraryIcon] = list.split(whereSeparator: { $0 == " " || $0 == "\n" }).compactMap { item in
                let text = String(item)
                var icon: LibraryIcon
                if let arrow = text.range(of: ">") {
                    icon = LibraryIcon(name: String(text[..<arrow.lowerBound]), active: String(text[arrow.upperBound...]))
                } else if text.hasSuffix("+") {
                    let base = String(text.dropLast())
                    icon = LibraryIcon(name: base, active: base + ".fill")
                } else {
                    icon = LibraryIcon(name: text, active: text)
                }
                // Leave out anything this system doesn't have, so the grid never shows a blank. The app's own are always
                // there (IconLibraryTests, and the Stream Deck plugin's tests).
                if !custom {
                    guard exists(icon.name) else { return nil }
                    if !exists(icon.active) { icon = LibraryIcon(name: icon.name, active: icon.name) }
                }
                return seen.insert(icon.name).inserted ? icon : nil
            }
            return Group(name: name, icons: icons)
        }
        return [
            group("House Touch", """
                ih.light.can>ih.light.can.lit ih.light.dome>ih.light.dome.lit ih.light.porch>ih.light.porch.lit
                ih.light.led4>ih.light.led4.lit ih.light.led8>ih.light.led8.lit ih.light.string>ih.light.string.lit
                ih.light.shelf>ih.light.shelf.lit
                ih.tree.small>ih.tree.small.lit ih.tree.medium>ih.tree.medium.lit ih.tree.large>ih.tree.large.lit
                """, custom: true),
            group("Lights", """
                lightbulb+ lightbulb.2+ lightbulb.led+ lightbulb.led.wide+ lamp.table+ lamp.desk+ lamp.floor+
                lamp.ceiling+ light.recessed+ light.recessed.3+ light.panel+ light.cylindrical.ceiling+
                light.strip.2+ light.ribbon+ chandelier+ light.beacon.min+ light.beacon.max+
                flashlight.off.fill>flashlight.on.fill lightswitch.off>lightswitch.on lightbulb.slash>lightbulb.fill
                """),
            group("Power", """
                power power.circle+ poweroutlet.type.b+ poweroutlet.strip+ powerplug+ bolt+ bolt.circle+
                bolt.slash+ switch.2 battery.25percent>battery.100percent ev.charger+ ev.plug.ac.type.1+
                minus.plus.batteryblock+ sprinkler.and.droplets+ washer+ dryer+
                """),
            group("Climate", """
                thermometer.medium thermometer.low thermometer.high thermometer.sun+ thermometer.snowflake
                fan+ fan.ceiling+ fan.desk+ fan.floor+ air.conditioner.horizontal+ air.purifier+ humidifier+
                dehumidifier+ heater.vertical+ fireplace+ flame+ snowflake humidity+ drop+ wind aqi.medium
                degreesign.fahrenheit
                """),
            group("Shades and doors", """
                roller.shade.closed>roller.shade.open blinds.horizontal.closed>blinds.horizontal.open
                blinds.vertical.closed>blinds.vertical.open curtains.closed>curtains.open
                window.shade.closed>window.shade.open window.vertical.closed>window.vertical.open
                window.horizontal.closed>window.horizontal window.casement.closed>window.casement
                window.awning.closed>window.awning window.ceiling.closed>window.ceiling
                door.left.hand.closed>door.left.hand.open door.right.hand.closed>door.right.hand.open
                door.sliding.left.hand.closed>door.sliding.left.hand.open door.french.closed>door.french.open
                door.garage.closed>door.garage.open door.garage.double.bay.closed>door.garage.double.bay.open
                """),
            group("Security", """
                lock.fill>lock.open.fill lock>lock.open key+ lock.shield+ shield+ bell+ bell.badge+ sensor+
                sensor.tag.radiowaves.forward+ figure.stand>figure.walk.motion eye+ video+ web.camera+ camera+
                sos sos.circle+ exclamationmark.octagon+
                bell.and.waves.left.and.right+ exclamationmark.shield+
                smoke+ alarm+ exclamationmark.triangle+ hand.raised+ person+ person.2+ pawprint+
                entry.lever.keypad+ door.badge.checkmark>door.badge.checkmark
                """),
            group("Audio and video", """
                tv+ play+ pause+ stop+ playpause+ forward+ backward+ play.circle+ speaker+ speaker.wave.2+
                speaker.slash+ hifispeaker+ hifispeaker.2+ homepod+ music.note music.note.list film+ popcorn+
                gamecontroller+ headphones radio+ appletv+ av.remote+ mic+ display videoprojector+
                tv.and.hifispeaker.fill
                """),
            group("Folders", """
                house+ sofa+ bed.double+ bathtub+ shower+ toilet+ sink+ refrigerator+ oven+ stove+ microwave+
                dishwasher+ fork.knife cup.and.saucer+ chair+ chair.lounge+ table.furniture+ cabinet+ stairs
                books.vertical+ desktopcomputer car+ tree+ building.2+ square.split.bottomrightquarter+ map+
                hammer+ wrench.and.screwdriver+ scissors paintbrush+ dumbbell+
                figure.2.and.child.holdinghands
                """),
            group("Weather", """
                sun.max+ moon+ moon.stars+ moon.zzz+ cloud+ cloud.sun+ cloud.rain+ cloud.bolt+ cloud.snow+
                sunrise+ sunset+ umbrella+ tornado sparkles
                """),
            group("General", """
                star+ heart+ circle+ square+ checkmark.circle+ xmark.circle+ plus.circle+ info.circle+
                questionmark.circle+ gearshape+ clock+ calendar timer number textformat tag+ flag+ bookmark+
                envelope+ phone+ wifi antenna.radiowaves.left.and.right globe trash+ cart+ gift+ leaf+
                square.grid.2x2+ rectangle.on.rectangle list.bullet arrow.up.circle+ arrow.down.circle+
                """),
        ]
    }
}
