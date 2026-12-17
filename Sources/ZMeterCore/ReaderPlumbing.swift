import Foundation

/// Per-day × per-model usage accumulator, shared by readers whose source
/// yields day-level token tables (AutoClaw, DevEco, T3's provider turns, Antigravity).
public struct DayModelUsage: Codable, Equatable {
    public var messages = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0

    public var tokens: Int {
        SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning)
    }

    public mutating func add(_ other: DayModelUsage) {
        messages = messages.addingSaturating(other.messages)
        input = input.addingSaturating(other.input)
        output = output.addingSaturating(other.output)
        cacheRead = cacheRead.addingSaturating(other.cacheRead)
        cacheWrite = cacheWrite.addingSaturating(other.cacheWrite)
        reasoning = reasoning.addingSaturating(other.reasoning)
    }

    public static func merge(_ source: DailyUsageTable, into target: inout DailyUsageTable) {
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
public typealias DailyUsageTable = [String: [String: DayModelUsage]]

/// Activity in the current local hour for readers whose transcripts are not
/// visible to tokscale's hourly split.
public struct ReaderHourStats: Equatable {
    public var tokens = 0
    public var messages = 0

    public mutating func add(_ other: ReaderHourStats) {
        tokens = tokens.addingSaturating(other.tokens)
        messages = messages.addingSaturating(other.messages)
    }
}

/// Dedicated, non-shared date formatters for a single reader queue or parse pass.
/// Never share an instance across threads or queues.
public struct ReaderDateParsers {
    private let dayFormatter: DateFormatter
    private let hourFormatter: DateFormatter
    private let isoWithFraction: ISO8601DateFormatter
    private let iso: ISO8601DateFormatter

    public init() {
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

    public func syncTimeZone(_ timeZone: TimeZone) {
        dayFormatter.timeZone = timeZone
        hourFormatter.timeZone = timeZone
    }

    public var timeZoneIdentifier: String {
        dayFormatter.timeZone?.identifier ?? Calendar.current.timeZone.identifier
    }

    public func dayKey(for date: Date) -> String {
        dayFormatter.string(from: date)
    }

    public func hourStamp(for date: Date) -> String {
        hourFormatter.string(from: date)
    }

    public func iso8601String(from date: Date) -> String {
        iso.string(from: date)
    }

    public func parseISO8601(_ string: String) -> Date? {
        isoWithFraction.date(from: string) ?? iso.date(from: string)
    }

    public func parseISO8601OrDay(_ string: String?) -> Date? {
        guard let string else { return nil }
        return parseISO8601(string) ?? dayFormatter.date(from: string)
    }
}
