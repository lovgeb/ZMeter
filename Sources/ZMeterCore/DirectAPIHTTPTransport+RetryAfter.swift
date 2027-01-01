import Foundation

public extension DirectAPIHTTPTransport {
    /// Parses an HTTP `Retry-After` header value supporting both RFC 9110 delta-seconds
    /// and HTTP-date formats (IMF-fixdate, RFC 850, and ANSI C asctime). Returns `nil`
    /// for missing or invalid values.
    static func parseRetryAfter(_ rawValue: String?, now: Date = Date()) -> TimeInterval? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }), let seconds = Int(trimmed) {
            return TimeInterval(seconds)
        }

        for format in retryAfterDateFormats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return max(0, date.timeIntervalSince(now))
            }
        }
        return nil
    }

    private static let retryAfterDateFormats = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEEE, dd-MMM-yy HH:mm:ss zzz",
        "EEE MMM d HH:mm:ss yyyy"
    ]
}
