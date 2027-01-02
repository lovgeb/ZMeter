import Foundation

extension ComparisonDateRange {
    static func gregorianCalendar(for calendar: Calendar) -> Calendar {
        if calendar.identifier == .gregorian {
            return calendar
        }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    static func formatDayKey(for date: Date, calendar: Calendar) -> String {
        let gregorian = gregorianCalendar(for: calendar)
        let comps = gregorian.dateComponents([.year, .month, .day], from: date)
        return formatDayKey(
            year: comps.year ?? 0,
            month: comps.month ?? 0,
            day: comps.day ?? 0
        )
    }

    static func parseDate(_ string: String, calendar: Calendar) -> Date? {
        let gregorian = gregorianCalendar(for: calendar)
        if let components = parseTenCharDayKeyComponents(string) {
            let maxDay = daysInMonth(year: components.year, month: components.month)
            guard components.month >= 1, components.month <= 12, components.day >= 1, components.day <= maxDay else {
                return nil
            }
            var dateComponents = DateComponents()
            dateComponents.calendar = gregorian
            dateComponents.timeZone = gregorian.timeZone
            dateComponents.year = components.year
            dateComponents.month = components.month
            dateComponents.day = components.day
            return gregorian.date(from: dateComponents)
        }
        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(gregorian.timeZone)
        return parsers.parseISO8601OrDay(string)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12:
            31
        case 4, 6, 9, 11:
            30
        case 2:
            isLeapYear(year) ? 29 : 28
        default:
            0
        }
    }

    static func formatDayKey(year: Int, month: Int, day: Int) -> String {
        guard year >= 0, year <= 9999, month >= 1, month <= 12, day >= 1, day <= 31 else {
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
        let zero: UInt8 = 48
        let dash: UInt8 = 45
        let bytes: [UInt8] = [
            zero &+ UInt8((year / 1000) % 10),
            zero &+ UInt8((year / 100) % 10),
            zero &+ UInt8((year / 10) % 10),
            zero &+ UInt8(year % 10),
            dash,
            zero &+ UInt8(month / 10),
            zero &+ UInt8(month % 10),
            dash,
            zero &+ UInt8(day / 10),
            zero &+ UInt8(day % 10)
        ]
        return String(bytes: bytes, encoding: .utf8) ?? String(format: "%04d-%02d-%02d", year, month, day)
    }

    private struct ParsedDayKey {
        let year: Int
        let month: Int
        let day: Int
    }

    private static func parseTenCharDayKeyComponents(_ string: String) -> ParsedDayKey? {
        let utf8 = string.utf8
        guard utf8.count == 10 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(10)
        for byte in utf8 {
            bytes.append(byte)
        }
        guard bytes[4] == 45, bytes[7] == 45 else { return nil }
        let parsedYear = parseDigits(bytes, start: 0, count: 4)
        let parsedMonth = parseDigits(bytes, start: 5, count: 2)
        let parsedDay = parseDigits(bytes, start: 8, count: 2)
        guard let year = parsedYear, let month = parsedMonth, let day = parsedDay else {
            return nil
        }
        return ParsedDayKey(year: year, month: month, day: day)
    }

    private static func parseDigits(_ bytes: [UInt8], start: Int, count: Int) -> Int? {
        var value = 0
        for offset in 0 ..< count {
            guard let digit = asciiDigit(bytes[start + offset]) else { return nil }
            value = value * 10 + digit
        }
        return value
    }

    private static func asciiDigit(_ byte: UInt8) -> Int? {
        guard byte >= 48, byte <= 57 else { return nil }
        return Int(byte - 48)
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }
}
