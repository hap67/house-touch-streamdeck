import SwiftUI

/// What a widget, row or marker is saying, in the app's one colour vocabulary.
/// Never green, and never colour alone: the icon's shape and the state's words change too.
public enum StateTone {
    /// A light that is lit: yellow.
    case lit
    /// On, open, running, locked-as-wanted: blue.
    case on
    /// Off, closed, idle: neutral.
    case off
    /// Needs attention (an alert state, an error): red.
    case problem
    /// Heating: warm amber-orange. Distinct from a lit light's yellow and from red, which means a problem;
    /// the flame shape that goes with it carries the meaning too.
    case warm

    public var fill: Color {
        switch self {
        case .lit: return Color(red: 1.0, green: 0.80, blue: 0.20)
        case .on: return Color(red: 0.16, green: 0.42, blue: 0.90)
        case .off: return Color(.systemGray3)
        case .problem: return Color(red: 0.84, green: 0.18, blue: 0.16)
        case .warm: return Color(red: 0.96, green: 0.56, blue: 0.10)
        }
    }

    /// The tone as text or a small icon on the page, a panel or a list (accessibility review, 27 November
    /// 2026): `fill` is for backgrounds. As a foreground, the fill red was 3.5:1 on a Dark-mode card and
    /// 2.5:1 on a blue-tinted one, and the blue 3.5:1 in Dark mode; these are 4.5:1 or more on the page,
    /// cards and tinted panels, in Light and Dark mode, darker or lighter still with Increase Contrast.
    /// Lit and warm (yellow, orange) are fills only; as text they are a dark amber or orange.
    public var text: Color {
        switch self {
        case .problem:
            return Color(PlatformColor.dynamic(light: .hex(0xB81A17), dark: .hex(0xFF746B),
                                               lightHigh: .hex(0x951310), darkHigh: .hex(0xFF9C94)))
        case .on:
            return Color(PlatformColor.dynamic(light: .hex(0x1A56C4), dark: .hex(0x6EA6FF),
                                               lightHigh: .hex(0x1446A3), darkHigh: .hex(0x96BEFF)))
        case .lit:
            return Color(PlatformColor.dynamic(light: .hex(0x8A6100), dark: .hex(0xFFD24D),
                                               lightHigh: .hex(0x6E4D00), darkHigh: .hex(0xFFE08A)))
        case .warm:
            return Color(PlatformColor.dynamic(light: .hex(0xA34D00), dark: .hex(0xFFA552),
                                               lightHigh: .hex(0x843E00), darkHigh: .hex(0xFFBE85)))
        case .off:
            return .primary
        }
    }

    /// Secondary words people need to read (a device's "On 55%", a reading's place): iOS's own secondary
    /// gray is 3.4:1 on white, under the 4.5:1 AA asks for. This is 6.9:1 on white and 7.7:1 on a
    /// Dark-mode page. Footers and decoration keep `.secondary`.
    public static var subtext: Color {
        Color(PlatformColor.dynamic(light: .hex(0x595960), dark: .hex(0xAEAEB2),
                                    lightHigh: .hex(0x3A3A40), darkHigh: .hex(0xD1D1D6)))
    }

    /// A slider's filled part for this tone: a lit light's yellow is 1.5:1 on a white track, under the 3:1
    /// a control needs, so lit sliders are a deeper amber (3.7:1 on white).
    public var sliderTint: Color {
        switch self {
        case .lit:
            return Color(PlatformColor.dynamic(light: .hex(0xB07A00), dark: .hex(0xFFCC33),
                                               lightHigh: .hex(0x8A6100), darkHigh: .hex(0xFFE08A)))
        default:
            return text
        }
    }

    /// Icon and text colour on top of `fill`.
    public var ink: Color {
        switch self {
        case .lit, .warm: return .black
        case .on, .problem: return .white
        case .off: return .white
        }
    }
}
