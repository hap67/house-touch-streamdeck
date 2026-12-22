import Foundation

extension Int {
    /// A number from a device (a temperature, a set point, a volume) rounded to a whole number for showing,
    /// without ever crashing. `Int(_:)` traps on NaN, infinity and anything beyond about 9.2e18, and a
    /// device or plugin can report any of those (16 November 2026: a thermostat reading of 1e300 crashed the
    /// plan); here NaN gives 0 and huge values stop at plus or minus a quadrillion.
    public init(clampedValue value: Double) {
        guard value.isFinite else {
            self = value.isNaN ? 0 : (value > 0 ? 1_000_000_000_000_000 : -1_000_000_000_000_000)
            return
        }
        self = Int(Swift.min(Swift.max(value.rounded(), -1e15), 1e15))
    }
}

extension Double {
    /// A position on the flat plan (a fraction of the image, 0 to 1). Anything outside is held to the edge
    /// and NaN or infinity becomes `fallback`, so a hand-edited or damaged plan can't put an item where
    /// drawing it would crash or hang the app.
    public func unitClamped(fallback: Double = 0.5) -> Double {
        guard isFinite else { return fallback }
        return Swift.min(Swift.max(self, 0), 1)
    }
}

extension String {
    /// The first letter made capital, the rest left alone ("on" becomes "On", "72.5 °F" stays).
    public var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
