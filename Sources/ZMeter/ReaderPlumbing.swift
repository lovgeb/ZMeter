import Foundation

/// Per-day × per-model usage accumulator, shared by readers whose source
/// yields day-level token tables (AutoClaw, DevEco, T3's provider turns, Antigravity).
struct DayModelUsage: Codable, Equatable {
    var messages = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0

    var tokens: Int {
        SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning)
    }

    mutating func add(_ other: DayModelUsage) {
        messages = messages.addingSaturating(other.messages)
        input = input.addingSaturating(other.input)
        output = output.addingSaturating(other.output)
        cacheRead = cacheRead.addingSaturating(other.cacheRead)
        cacheWrite = cacheWrite.addingSaturating(other.cacheWrite)
        reasoning = reasoning.addingSaturating(other.reasoning)
    }

    static func merge(_ source: DailyUsageTable, into target: inout DailyUsageTable) {
        for (day, models) in source {
            var dayTarget = target[day] ?? [:]
            for (model, usage) in models {
                dayTarget[model, default: DayModelUsage()].add(usage)
            }
            target[day] = dayTarget
        }
    }
}

/// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
typealias DailyUsageTable = [String: [String: DayModelUsage]]

/// Activity in the current local hour for readers whose transcripts are not
/// visible to tokscale's hourly split.
struct ReaderHourStats: Equatable {
    var tokens = 0
    var messages = 0

    mutating func add(_ other: ReaderHourStats) {
        tokens = tokens.addingSaturating(other.tokens)
        messages = messages.addingSaturating(other.messages)
    }
}

/// Dedicated, non-shared date formatters for a single reader queue or parse pass.
/// Never share an instance across threads or queues.
struct ReaderDateParsers {
    private let dayFormatter: DateFormatter
    private let hourFormatter: DateFormatter
    private let isoWithFraction: ISO8601DateFormatter
    private let iso: ISO8601DateFormatter

    init() {
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        self.dayFormatter = day

        let hour = DateFormatter()
        hour.dateFormat = "yyyy-MM-dd HH"
        self.hourFormatter = hour

        let utc = TimeZone(identifier: "UTC")

        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        withFraction.timeZone = utc
        self.isoWithFraction = withFraction

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        plain.timeZone = utc
        self.iso = plain
    }

    func syncTimeZone(_ timeZone: TimeZone) {
        dayFormatter.timeZone = timeZone
        hourFormatter.timeZone = timeZone
    }

    var timeZoneIdentifier: String {
        dayFormatter.timeZone?.identifier ?? Calendar.current.timeZone.identifier
    }

    func dayKey(for date: Date) -> String {
        dayFormatter.string(from: date)
    }

    func hourStamp(for date: Date) -> String {
        hourFormatter.string(from: date)
    }

    func iso8601String(from date: Date) -> String {
        iso.string(from: date)
    }

    func parseISO8601(_ string: String) -> Date? {
        isoWithFraction.date(from: string) ?? iso.date(from: string)
    }

    func parseISO8601OrDay(_ string: String?) -> Date? {
        guard let string else { return nil }
        return parseISO8601(string) ?? dayFormatter.date(from: string)
    }
}
