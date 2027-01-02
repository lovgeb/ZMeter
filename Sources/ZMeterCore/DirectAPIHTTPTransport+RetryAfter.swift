import Foundation

public extension DirectAPIHTTPTransport {
    /// Upper bound (24 hours) for parsed HTTP `Retry-After` delays so hostile or malformed
    /// headers can never produce `2^63` float rounding traps or multi-year polling lockouts.
    static let maxRetryAfterSeconds: TimeInterval = 86400

    /// Parses an HTTP `Retry-After` header value supporting both RFC 9110 delta-seconds
    /// and HTTP-date formats (IMF-fixdate, RFC 850, and ANSI C asctime). Returns `nil`
    /// for missing or invalid values, and clamps valid results to `0...maxRetryAfterSeconds`.
    static func parseRetryAfter(_ rawValue: String?, now: Date = Date()) -> TimeInterval? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
            let stripped = trimmed.drop(while: { $0 == "0" })
            guard !stripped.isEmpty else { return 0 }
            guard let seconds = Int(stripped) else { return maxRetryAfterSeconds }
            return clampRetryAfter(TimeInterval(seconds))
        }

        for format in retryAfterDateFormats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return clampRetryAfter(date.timeIntervalSince(now))
            }
        }
        return nil
    }

    static func clampRetryAfter(_ interval: TimeInterval) -> TimeInterval? {
        guard interval.isFinite else { return nil }
        if interval <= 0 { return 0 }
        return min(interval, maxRetryAfterSeconds)
    }

    private static let retryAfterDateFormats = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEEE, dd-MMM-yy HH:mm:ss zzz",
        "EEE MMM d HH:mm:ss yyyy"
    ]
}
