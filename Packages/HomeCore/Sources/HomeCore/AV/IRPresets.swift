import Foundation

/// Widely published IR codes for common equipment, as a starting point for a code set so not every
/// button has to be learned from the remote. They are worked out here from the maker's protocol, not
/// copied from a licensed database. Always Test a button before relying on it; anything that doesn't
/// work can be replaced by learning it.
public enum IRPresets {
    public struct Preset: Identifiable {
        public let name: String
        public let note: String
        public let buttons: [(String, String)]
        public var id: String { name }

        public init(name: String, note: String, buttons: [(String, String)]) {
            self.name = name
            self.note = note
            self.buttons = buttons
        }
    }

    /// One NEC-protocol button as a Global Caché code ("38000,1,69,343,172,…"): 38 kHz, a header, the
    /// address and command each followed by its inverse (low bit first), a stop, then one repeat frame.
    public static func nec(address: UInt8, command: UInt8) -> String {
        var parts = ["38000", "1", "69", "343", "172"]
        for byte in [address, ~address, command, ~command] {
            for bit in 0..<8 {
                parts += ["21", (byte >> UInt8(bit)) & 1 == 1 ? "65" : "22"]
            }
        }
        parts += ["21", "1673", "343", "86", "21", "3732"]
        return parts.joined(separator: ",")
    }

    /// LG televisions: NEC protocol, address 0x04. Power On and Power Off are separate codes, so the
    /// app can show whether it last switched the TV on or off.
    public static let lgTV = Preset(
        name: "LG TV",
        note: "LG\u{2019}s published TV codes. Includes separate Power On and Power Off.",
        buttons: [
            ("Power On", 0xC4), ("Power Off", 0xC5), ("Power", 0x08),
            ("Volume Up", 0x02), ("Volume Down", 0x03), ("Mute", 0x09),
            ("Input", 0x0B), ("HDMI 1", 0xCE), ("HDMI 2", 0xCC), ("HDMI 3", 0xE9), ("HDMI 4", 0xDA),
            ("Up", 0x40), ("Down", 0x41), ("Left", 0x07), ("Right", 0x06), ("OK", 0x44),
            ("Back", 0x28), ("Home", 0x7C), ("Settings", 0x43),
        ].map { ($0.0, nec(address: 0x04, command: UInt8($0.1))) })

    /// One Samsung-protocol button: like NEC but with a shorter header, the address sent twice, and
    /// the whole frame repeated once (Samsung sets ignore a single frame).
    public static func samsung(address: UInt8, command: UInt8) -> String {
        var frame = ["172", "172"]
        for byte in [address, address, command, ~command] {
            for bit in 0..<8 {
                frame += ["21", (byte >> UInt8(bit)) & 1 == 1 ? "65" : "22"]
            }
        }
        let first = frame + ["21", "1790"], second = frame + ["21", "3732"]
        return (["38000", "1", "1"] + first + second).joined(separator: ",")
    }

    /// Samsung televisions: Samsung protocol, address 0x07, with separate Power On and Power Off.
    public static let samsungTV = Preset(
        name: "Samsung TV",
        note: "Samsung\u{2019}s published TV codes. Includes separate Power On and Power Off.",
        buttons: [
            ("Power On", 0x99), ("Power Off", 0x98), ("Power", 0x02),
            ("Volume Up", 0x07), ("Volume Down", 0x0B), ("Mute", 0x0F),
            ("Source", 0x01), ("HDMI 1", 0xE9), ("HDMI 2", 0xBE),
            ("Up", 0x60), ("Down", 0x61), ("Left", 0x65), ("Right", 0x62), ("OK", 0x68),
            ("Back", 0x58), ("Home", 0x79),
        ].map { ($0.0, samsung(address: 0x07, command: UInt8($0.1))) })

    public static let all = [lgTV, samsungTV]
}
