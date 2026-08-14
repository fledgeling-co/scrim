import Foundation

/// Number formatting for the readouts (clause 26 — formatting lives in `AppCore`).
///
/// Prose is **not** here: an ETA sentence ("about 2 minutes left") is user-facing copy and lives in
/// the String Catalog with the rest (clause 27), so this type produces a structured `ETADescription`
/// and `AppUI` renders it. Byte and rate strings are a number and a unit symbol, and are formatted
/// here so a test can assert them without a bundle.
public enum ByteFormatting {
    /// Decimal units, because this is what Drive charges in and what `about.get` reports
    /// (`storageQuota` is int64 bytes against a decimal quota). Tabular figures are the view's job.
    private static let units = ["B", "KB", "MB", "GB", "TB", "PB"]

    public static func string(_ bytes: Int64) -> String {
        let sign = bytes < 0 ? "-" : ""
        var value = Double(abs(bytes))
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return sign + number(value) + " " + units[unit]
    }

    /// `bytes` of `total` sharing one unit, so "4.1 / 8.6 MB" reads as one measurement rather than
    /// two (`menubar-transfers-expanded.html`).
    public static func pair(_ bytes: Int64, of total: Int64) -> String {
        var scaledTotal = Double(max(0, total))
        var unit = 0
        while scaledTotal >= 1000, unit < units.count - 1 {
            scaledTotal /= 1000
            unit += 1
        }
        let divisor = pow(1000.0, Double(unit))
        let scaledBytes = Double(max(0, bytes)) / divisor
        return "\(number(scaledBytes)) / \(number(scaledTotal)) \(units[unit])"
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        string(Int64(bytesPerSecond.rounded())) + "/s"
    }

    /// One decimal only where it carries information: 88 MB stays 88 MB, 41.2 GB keeps its tenth.
    private static func number(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if value < 100, rounded != rounded.rounded() {
            return String(format: "%.1f", rounded)
        }
        return String(format: "%.0f", rounded.rounded())
    }
}

/// A remaining time, described rather than written. `AppUI` turns it into the catalog's sentence.
public enum ETADescription: Equatable, Sendable {
    case lessThanAMinute
    case minutes(Int)
    case hours(Int)

    public init(seconds: TimeInterval) {
        let clamped = max(0, seconds)
        if clamped < 60 {
            self = .lessThanAMinute
        } else if clamped < 90 * 60 {
            self = .minutes(max(1, Int((clamped / 60).rounded())))
        } else {
            self = .hours(max(1, Int((clamped / 3600).rounded())))
        }
    }
}
