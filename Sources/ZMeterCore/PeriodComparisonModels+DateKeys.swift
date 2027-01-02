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
            guard components.month >= 1,
                  components.month <= 12,
                  components.day >= 1,
                  components.day <= daysInMonth(year: components.year, month: components.month) else {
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
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parseTenCharDayKeyComponents(
        _ string: String
    ) -> (year: Int, month: Int, day: Int)? {
        let utf8 = string.utf8
        guard utf8.count == 10 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(10)
        for byte in utf8 {
            bytes.append(byte)
        }
        guard bytes[4] == 45, bytes[7] == 45 else { return nil }
        guard let year0 = asciiDigit(bytes[0]),
              let year1 = asciiDigit(bytes[1]),
              let year2 = asciiDigit(bytes[2]),
              let year3 = asciiDigit(bytes[3]),
              let month0 = asciiDigit(bytes[5]),
              let month1 = asciiDigit(bytes[6]),
              let day0 = asciiDigit(bytes[8]),
              let day1 = asciiDigit(bytes[9]) else {
            return nil
        }
        let year = year0 * 1000 + year1 * 100 + year2 * 10 + year3
        let month = month0 * 10 + month1
        let day = day0 * 10 + day1
        return (year, month, day)
    }

    private static func asciiDigit(_ byte: UInt8) -> Int? {
        guard byte >= 48, byte <= 57 else { return nil }
        return Int(byte - 48)
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }
}
