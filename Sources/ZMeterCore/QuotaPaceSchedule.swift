import Foundation

/// Controls which quota windows use work-schedule pacing when enabled.
public enum QuotaPaceScheduleScope: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case weeklyOnly
    case allWindows

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .weeklyOnly: L("Weekly only", chinese: chinese)
        case .allWindows: L("All windows", chinese: chinese)
        }
    }
}

/// Opt-in weekly working-days and working-hours schedule for DST-safe quota pace calculation.
/// Uses local calendar weekday indices (`1 = Sunday` ... `7 = Saturday`) and same-day minutes from midnight.
public struct QuotaPaceSchedule: Codable, Equatable, Hashable, Sendable {
    public static let defaultActiveWeekdays: Set<Int> = [2, 3, 4, 5, 6]
    public static let defaultStartMinutes = 9 * 60
    public static let defaultEndMinutes = 17 * 60
    public static let minWindowMinutes = 60
    public static let minutesPerDay = 24 * 60
    /// Minimum window duration considered a weekly (multi-day) quota window for `.weeklyOnly` scope.
    public static let weeklyScopeMinWindowDuration: TimeInterval = 2 * 86400

    /// Mon–Sun display order using `Calendar` weekday integers (`2 = Mon ... 7 = Sat, 1 = Sun`).
    public static let orderedWeekdays: [Int] = [2, 3, 4, 5, 6, 7, 1]

    public static let `default` = QuotaPaceSchedule()

    public static let nineToFive = QuotaPaceSchedule(
        isEnabled: true,
        activeWeekdays: defaultActiveWeekdays,
        startMinutes: 9 * 60,
        endMinutes: 17 * 60,
        scope: .weeklyOnly
    )

    public static let eightToFourThirty = QuotaPaceSchedule(
        isEnabled: true,
        activeWeekdays: defaultActiveWeekdays,
        startMinutes: 8 * 60,
        endMinutes: 16 * 60 + 30,
        scope: .weeklyOnly
    )

    public var isEnabled: Bool
    public var activeWeekdays: Set<Int>
    public var startMinutes: Int
    public var endMinutes: Int
    public var scope: QuotaPaceScheduleScope

    public init(
        isEnabled: Bool = false,
        activeWeekdays: Set<Int> = QuotaPaceSchedule.defaultActiveWeekdays,
        startMinutes: Int = QuotaPaceSchedule.defaultStartMinutes,
        endMinutes: Int = QuotaPaceSchedule.defaultEndMinutes,
        scope: QuotaPaceScheduleScope = .weeklyOnly
    ) {
        let cleanedDays = Self.sanitizeWeekdays(activeWeekdays)
        let (cleanedStart, cleanedEnd) = Self.sanitizeMinutes(start: startMinutes, end: endMinutes)
        self.isEnabled = isEnabled
        self.activeWeekdays = cleanedDays
        self.startMinutes = cleanedStart
        self.endMinutes = cleanedEnd
        self.scope = scope
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case activeWeekdays
        case startMinutes
        case endMinutes
        case scope
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        let decodedScope = try container.decodeIfPresent(QuotaPaceScheduleScope.self, forKey: .scope) ?? .weeklyOnly

        let decodedWeekdays: Set<Int>
        if container.contains(.activeWeekdays) {
            let rawDays = try container.decode([Int].self, forKey: .activeWeekdays)
            guard !rawDays.isEmpty, rawDays.allSatisfy({ (1 ... 7).contains($0) }) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .activeWeekdays,
                    in: container,
                    debugDescription: "activeWeekdays must contain at least one weekday in 1...7."
                )
            }
            decodedWeekdays = Set(rawDays)
        } else {
            decodedWeekdays = Self.defaultActiveWeekdays
        }

        let decodedStart = try container.decodeIfPresent(Int.self, forKey: .startMinutes) ?? Self.defaultStartMinutes
        let decodedEnd = try container.decodeIfPresent(Int.self, forKey: .endMinutes) ?? Self.defaultEndMinutes

        guard decodedStart >= 0, decodedStart <= Self.minutesPerDay - Self.minWindowMinutes else {
            throw DecodingError.dataCorruptedError(
                forKey: .startMinutes,
                in: container,
                debugDescription: "startMinutes must be within 0...\(Self.minutesPerDay - Self.minWindowMinutes)."
            )
        }
        guard decodedEnd >= Self.minWindowMinutes, decodedEnd <= Self.minutesPerDay else {
            throw DecodingError.dataCorruptedError(
                forKey: .endMinutes,
                in: container,
                debugDescription: "endMinutes must be within \(Self.minWindowMinutes)...\(Self.minutesPerDay)."
            )
        }
        guard decodedEnd - decodedStart >= Self.minWindowMinutes else {
            throw DecodingError.dataCorruptedError(
                forKey: .endMinutes,
                in: container,
                debugDescription: "endMinutes must be at least \(Self.minWindowMinutes) minutes after startMinutes."
            )
        }

        isEnabled = decodedEnabled
        activeWeekdays = decodedWeekdays
        startMinutes = decodedStart
        endMinutes = decodedEnd
        scope = decodedScope
    }

    public func encode(to encoder: Encoder) throws {
        let clean = sanitized
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(clean.isEnabled, forKey: .isEnabled)
        try container.encode(clean.activeWeekdays.sorted(), forKey: .activeWeekdays)
        try container.encode(clean.startMinutes, forKey: .startMinutes)
        try container.encode(clean.endMinutes, forKey: .endMinutes)
        try container.encode(clean.scope, forKey: .scope)
    }

    public var sanitized: QuotaPaceSchedule {
        QuotaPaceSchedule(
            isEnabled: isEnabled,
            activeWeekdays: activeWeekdays,
            startMinutes: startMinutes,
            endMinutes: endMinutes,
            scope: scope
        )
    }

    public var dailyActiveMinutes: Int {
        max(0, endMinutes - startMinutes)
    }

    public var weeklyActiveMinutes: Int {
        activeWeekdays.count * dailyActiveMinutes
    }

    public var weeklyActiveHours: Double {
        Double(weeklyActiveMinutes) / 60.0
    }

    public func applies(toWindowDuration windowDuration: TimeInterval) -> Bool {
        guard isEnabled, windowDuration.isFinite, windowDuration > 0 else { return false }
        switch scope {
        case .allWindows:
            return true
        case .weeklyOnly:
            return windowDuration >= Self.weeklyScopeMinWindowDuration
        }
    }

    public func matchesPreset(_ preset: QuotaPaceSchedule) -> Bool {
        activeWeekdays == preset.activeWeekdays
            && startMinutes == preset.startMinutes
            && endMinutes == preset.endMinutes
    }

    public func formattedWeeklyHours(chinese: Bool = prefersChinese) -> String {
        let totalMinutes = weeklyActiveMinutes
        let hours = totalMinutes / 60
        let remMinutes = totalMinutes % 60
        let unit = chinese ? "周" : "week"
        if remMinutes == 0 {
            return "\(hours)h / \(unit)"
        }
        if remMinutes == 30 {
            return "\(hours).5h / \(unit)"
        }
        return "\(hours)h \(remMinutes)m / \(unit)"
    }

    public func compactSummary(chinese: Bool = prefersChinese) -> String {
        let daysText = Self.formatWeekdays(activeWeekdays, chinese: chinese)
        let startText = Self.formatMinutes(startMinutes)
        let endText = Self.formatMinutes(endMinutes)
        return "\(daysText) \(startText)–\(endText)"
    }

    public static func formatMinutes(_ minutes: Int) -> String {
        let clamped = min(max(minutes, 0), minutesPerDay)
        let hour = clamped / 60
        let minute = clamped % 60
        return String(format: "%02d:%02d", hour, minute)
    }

    private static let englishWeekdaySymbols: [Int: String] = [
        2: "M", 3: "T", 4: "W", 5: "T", 6: "F", 7: "S", 1: "S"
    ]
    private static let chineseWeekdaySymbols: [Int: String] = [
        2: "一", 3: "二", 4: "三", 5: "四", 6: "五", 7: "六", 1: "日"
    ]
    private static let englishWeekdayNames: [Int: String] = [
        2: "Mon", 3: "Tue", 4: "Wed", 5: "Thu", 6: "Fri", 7: "Sat", 1: "Sun"
    ]
    private static let chineseWeekdayNames: [Int: String] = [
        2: "周一", 3: "周二", 4: "周三", 5: "周四", 6: "周五", 7: "周六", 1: "周日"
    ]

    public static func shortWeekdaySymbol(for weekday: Int, chinese: Bool = prefersChinese) -> String {
        (chinese ? chineseWeekdaySymbols : englishWeekdaySymbols)[weekday] ?? "?"
    }

    public static func weekdayName(for weekday: Int, chinese: Bool = prefersChinese) -> String {
        (chinese ? chineseWeekdayNames : englishWeekdayNames)[weekday] ?? ""
    }

    private static func formatWeekdays(_ days: Set<Int>, chinese: Bool) -> String {
        if days == defaultActiveWeekdays {
            return chinese ? "周一至周五" : "Mon–Fri"
        }
        if days.count == 7 {
            return chinese ? "每天" : "Daily"
        }
        let ordered = orderedWeekdays.filter { days.contains($0) }
        return ordered.map { weekdayName(for: $0, chinese: chinese) }.joined(separator: ",")
    }

    private static func sanitizeWeekdays(_ raw: Set<Int>) -> Set<Int> {
        let valid = raw.filter { (1 ... 7).contains($0) }
        return valid.isEmpty ? defaultActiveWeekdays : valid
    }

    private static func sanitizeMinutes(start: Int, end: Int) -> (Int, Int) {
        let clampedStart = min(max(start, 0), minutesPerDay - minWindowMinutes)
        let clampedEnd = min(max(end, clampedStart + minWindowMinutes), minutesPerDay)
        return (clampedStart, clampedEnd)
    }
}
