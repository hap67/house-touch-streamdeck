import SwiftUI

// The few places the model layer touches the platform's own UI kit, behind one set of names, so
// IndigoHomeCore builds for iOS (UIKit) and macOS (AppKit) alike. On iOS every helper here does exactly
// what the code did before it moved into this package.

#if canImport(UIKit)
import UIKit

/// The platform's image type: `UIImage` on iOS, `NSImage` on macOS.
public typealias PlatformImage = UIImage
/// The platform's color type: `UIColor` on iOS, `NSColor` on macOS.
public typealias PlatformColor = UIColor

extension PlatformColor {
    /// A color that follows Light and Dark mode.
    public static func dynamic(light: PlatformColor, dark: PlatformColor) -> PlatformColor {
        PlatformColor { traits in traits.userInterfaceStyle == .dark ? dark : light }
    }

    /// A color that follows Light and Dark mode and Increase Contrast.
    public static func dynamic(light: PlatformColor, dark: PlatformColor,
                               lightHigh: PlatformColor, darkHigh: PlatformColor) -> PlatformColor {
        PlatformColor { traits in
            let high = traits.accessibilityContrast == .high
            return traits.userInterfaceStyle == .dark ? (high ? darkHigh : dark) : (high ? lightHigh : light)
        }
    }

    /// An sRGB color from a hex number such as 0xB81A17.
    public static func hex(_ value: UInt32) -> PlatformColor {
        PlatformColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                      blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// The red, green, blue and alpha of a SwiftUI color (0 to 1), or nil when it can't be read that way.
    public static func components(of color: Color) -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return (r, g, b, a)
    }
}

extension PlatformImage {
    /// Reads an image file from disk, decoded ready to draw.
    public static func preparedForDisplay(contentsOfFile path: String) -> PlatformImage? {
        PlatformImage(contentsOfFile: path)?.preparingForDisplay()
    }
}

/// This device's name and model, for the People screens and who acknowledged an alert.
@MainActor
public enum PlatformDevice {
    public static var name: String { UIDevice.current.name }
    public static var model: String { UIDevice.current.model }
}

#elseif canImport(AppKit)
import AppKit

public typealias PlatformImage = NSImage
public typealias PlatformColor = NSColor

extension PlatformColor {
    public static func dynamic(light: PlatformColor, dark: PlatformColor) -> PlatformColor {
        PlatformColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    public static func dynamic(light: PlatformColor, dark: PlatformColor,
                               lightHigh: PlatformColor, darkHigh: PlatformColor) -> PlatformColor {
        PlatformColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.darkAqua, .aqua, .accessibilityHighContrastDarkAqua,
                                               .accessibilityHighContrastAqua]) {
            case .darkAqua: return dark
            case .accessibilityHighContrastDarkAqua: return darkHigh
            case .accessibilityHighContrastAqua: return lightHigh
            default: return light
            }
        }
    }

    public static func hex(_ value: UInt32) -> PlatformColor {
        PlatformColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                      blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    public static func components(of color: Color) -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }

    // The palette (Mac app step 2): UIKit's color names, so shared code says `Color(.systemGray3)` on both
    // platforms and this is the one place the Mac's values are chosen. Grays and fills take iOS's own light
    // and dark values (AppKit has no systemGray2 to 6 and no fills), so markers, widgets and the editor grid
    // look as on iPad; text, separators and the page backgrounds use the Mac's own semantic colors.
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }
    public static var systemGray2: NSColor { dynamic(light: rgb(174, 174, 178), dark: rgb(99, 99, 102)) }
    public static var systemGray3: NSColor { dynamic(light: rgb(199, 199, 204), dark: rgb(72, 72, 74)) }
    public static var systemGray4: NSColor { dynamic(light: rgb(209, 209, 214), dark: rgb(58, 58, 60)) }
    public static var systemGray5: NSColor { dynamic(light: rgb(229, 229, 234), dark: rgb(44, 44, 46)) }
    public static var systemGray6: NSColor { dynamic(light: rgb(242, 242, 247), dark: rgb(28, 28, 30)) }
    public static var separator: NSColor { .separatorColor }
    public static var label: NSColor { .labelColor }
    public static var secondaryLabel: NSColor { .secondaryLabelColor }
    public static var systemBackground: NSColor { .windowBackgroundColor }
    public static var secondarySystemBackground: NSColor { .controlBackgroundColor }
    public static var systemGroupedBackground: NSColor { .windowBackgroundColor }
    public static var secondarySystemGroupedBackground: NSColor { dynamic(light: .white, dark: rgb(44, 44, 46)) }
    public static var secondarySystemFill: NSColor { dynamic(light: rgb(120, 120, 128, 0.16), dark: rgb(120, 120, 128, 0.32)) }
    public static var tertiarySystemFill: NSColor { dynamic(light: rgb(118, 118, 128, 0.12), dark: rgb(118, 118, 128, 0.24)) }
}

extension Color {
    /// UIKit's `Color(_ uiColor:)` spelling, so shared code reads the same on both platforms.
    public init(_ color: NSColor) { self.init(nsColor: color) }
}

extension PlatformImage {
    /// The image as a Core Graphics image, as `UIImage.cgImage` gives it.
    public var cgImage: CGImage? {
        var rect = CGRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// PNG data, as `UIImage.pngData()` gives it.
    public func pngData() -> Data? {
        guard let cg = cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    /// JPEG data, as `UIImage.jpegData(compressionQuality:)` gives it.
    public func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let cg = cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }

    public static func preparedForDisplay(contentsOfFile path: String) -> PlatformImage? {
        PlatformImage(contentsOfFile: path)
    }
}

@MainActor
public enum PlatformDevice {
    public static var name: String { Host.current().localizedName ?? "Mac" }
    public static var model: String { "Mac" }
}
#endif
