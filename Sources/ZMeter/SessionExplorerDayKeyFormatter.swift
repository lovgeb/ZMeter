import Foundation

/// Main-actor-confined reusable `"yyyy-MM-dd"` formatter whose `timeZone` updates
/// only when the active calendar time zone changes.
@MainActor
final class SessionExplorerDayKeyFormatter {
    private let formatter: DateFormatter
    private var cachedTimeZone: TimeZone?
    private(set) var timeZoneUpdateCount = 0

    init() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        self.formatter = formatter
    }

    func dayKey(for date: Date, timeZone: TimeZone) -> String {
        if cachedTimeZone != timeZone {
            formatter.timeZone = timeZone
            cachedTimeZone = timeZone
            timeZoneUpdateCount += 1
        }
        return formatter.string(from: date)
    }
}
