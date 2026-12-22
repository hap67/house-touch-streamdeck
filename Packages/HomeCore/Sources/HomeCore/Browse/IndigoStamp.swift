import Foundation

/// Indigo's time stamps in words.
@MainActor
public enum IndigoStamp {
    /// Indigo's time stamp ("2026-11-17T09:59:13.123456") as people read it: "Today, 9:59 AM",
    /// "Yesterday, 6:02 PM", "Nov 12, 2026, 7:15 AM", in this device's own date style (polish audit,
    /// 17 November 2026: it showed the raw stamp).
    public static func tidy(_ stamp: String) -> String {
        let raw = String(stamp.replacingOccurrences(of: " ", with: "T").prefix(19))
        guard let date = AlertsModel.date(raw) else { return String(stamp.replacingOccurrences(of: "T", with: " ").prefix(19)) }
        return readable.string(from: date)
    }

    private static let readable: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
}
