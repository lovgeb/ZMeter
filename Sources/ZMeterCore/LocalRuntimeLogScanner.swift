import Foundation

/// Compact value-type representation of a `YYYY-MM-DD` ISO calendar date.
struct ISODateKey: Equatable, Sendable {
    let packed: Int32

    init(packed: Int32) {
        self.packed = packed
    }

    init?(dayPrefix: String) {
        var copy = dayPrefix
        let parsed: ISODateKey? = copy.withUTF8 { buffer in
            guard buffer.count == 10 else { return nil }
            return Self.parse(in: buffer, at: 0, end: 10)
        }
        guard let parsed else { return nil }
        self = parsed
    }

    static func parse(in buffer: UnsafeBufferPointer<UInt8>, at start: Int, end: Int) -> ISODateKey? {
        guard end - start >= 10,
              buffer[start + 4] == 0x2D,
              buffer[start + 7] == 0x2D,
              let year = parseFourDigits(in: buffer, at: start),
              let month = parseTwoDigits(in: buffer, at: start + 5),
              let day = parseTwoDigits(in: buffer, at: start + 8) else { return nil }
        return ISODateKey(packed: year * 10000 + month * 100 + day)
    }

    private static func parseFourDigits(in buffer: UnsafeBufferPointer<UInt8>, at start: Int) -> Int32? {
        guard let digit0 = digit(buffer[start]),
              let digit1 = digit(buffer[start + 1]),
              let digit2 = digit(buffer[start + 2]),
              let digit3 = digit(buffer[start + 3]) else { return nil }
        return digit0 * 1000 + digit1 * 100 + digit2 * 10 + digit3
    }

    private static func parseTwoDigits(in buffer: UnsafeBufferPointer<UInt8>, at start: Int) -> Int32? {
        guard let digit0 = digit(buffer[start]),
              let digit1 = digit(buffer[start + 1]) else { return nil }
        return digit0 * 10 + digit1
    }

    private static func digit(_ byte: UInt8) -> Int32? {
        guard byte >= 0x30, byte <= 0x39 else { return nil }
        return Int32(byte - 0x30)
    }
}

/// Output of scanning a UTF-8 log byte chunk, separating newline-committed lines
/// from any trailing unterminated bytes parsed ephemerally.
struct IncrementalParseResult: Equatable, Sendable {
    let committedTokens: Int
    let committedByteCount: Int
    let committedActiveDate: ISODateKey?
    let ephemeralTokens: Int

    var totalTokens: Int {
        committedTokens.addingSaturating(ephemeralTokens)
    }
}

/// Zero-allocation single-pass UTF-8 byte scanner for local runtime server logs.
enum LocalRuntimeLogScanner {
    private struct DayFilter {
        let targetDate: ISODateKey?
        let dayPrefixBytes: [UInt8]
        let fileMatchesDay: Bool

        init(dayPrefix: String, fileMatchesDay: Bool) {
            targetDate = ISODateKey(dayPrefix: dayPrefix)
            dayPrefixBytes = Array(dayPrefix.utf8)
            self.fileMatchesDay = fileMatchesDay
        }
    }

    static func scanData(
        _ data: Data,
        initialActiveDate: ISODateKey?,
        dayPrefix: String,
        fileMatchesDay: Bool
    ) -> IncrementalParseResult {
        data.withUnsafeBytes { rawBuffer in
            let buffer = rawBuffer.bindMemory(to: UInt8.self)
            return scanBuffer(
                buffer,
                initialActiveDate: initialActiveDate,
                dayPrefix: dayPrefix,
                fileMatchesDay: fileMatchesDay
            )
        }
    }

    static func scanString(
        _ text: String,
        dayPrefix: String,
        fileMatchesDay: Bool
    ) -> Int {
        var copy = text
        let result = copy.withUTF8 { buffer in
            scanBuffer(
                buffer,
                initialActiveDate: nil,
                dayPrefix: dayPrefix,
                fileMatchesDay: fileMatchesDay
            )
        }
        return result.totalTokens
    }

    static func scanBuffer(
        _ buffer: UnsafeBufferPointer<UInt8>,
        initialActiveDate: ISODateKey?,
        dayPrefix: String,
        fileMatchesDay: Bool
    ) -> IncrementalParseResult {
        guard !buffer.isEmpty else {
            return IncrementalParseResult(
                committedTokens: 0,
                committedByteCount: 0,
                committedActiveDate: initialActiveDate,
                ephemeralTokens: 0
            )
        }

        let filter = DayFilter(dayPrefix: dayPrefix, fileMatchesDay: fileMatchesDay)
        let committedByteCount = lastNewlineEndOffset(in: buffer)

        var committedActiveDate = initialActiveDate
        let committedTokens = scanRange(
            in: buffer,
            start: 0,
            end: committedByteCount,
            filter: filter,
            activeDate: &committedActiveDate
        )

        var ephemeralTokens = 0
        if committedByteCount < buffer.count {
            var ephemeralActiveDate = committedActiveDate
            ephemeralTokens = scanRange(
                in: buffer,
                start: committedByteCount,
                end: buffer.count,
                filter: filter,
                activeDate: &ephemeralActiveDate
            )
        }

        return IncrementalParseResult(
            committedTokens: committedTokens,
            committedByteCount: committedByteCount,
            committedActiveDate: committedActiveDate,
            ephemeralTokens: ephemeralTokens
        )
    }

    private static func lastNewlineEndOffset(in buffer: UnsafeBufferPointer<UInt8>) -> Int {
        var index = buffer.count
        while index > 0 {
            index -= 1
            if buffer[index] == 0x0A {
                return index + 1
            }
        }
        return 0
    }

    private static func scanRange(
        in buffer: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        filter: DayFilter,
        activeDate: inout ISODateKey?
    ) -> Int {
        var total = 0
        var lineStart = start
        var cursor = start

        while cursor < end {
            let byte = buffer[cursor]
            if byte == 0x0A || byte == 0x0D {
                if cursor > lineStart {
                    let tokens = scanLine(
                        in: buffer,
                        start: lineStart,
                        end: cursor,
                        filter: filter,
                        activeDate: &activeDate
                    )
                    if tokens > 0 {
                        total = total.addingSaturating(tokens)
                    }
                }
                lineStart = cursor + 1
            }
            cursor += 1
        }

        if end > lineStart {
            let tokens = scanLine(
                in: buffer,
                start: lineStart,
                end: end,
                filter: filter,
                activeDate: &activeDate
            )
            if tokens > 0 {
                total = total.addingSaturating(tokens)
            }
        }

        return total
    }

    private static func scanLine(
        in buffer: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        filter: DayFilter,
        activeDate: inout ISODateKey?
    ) -> Int {
        if let extracted = extractLeadingISODate(in: buffer, start: start, end: end) {
            activeDate = extracted
        }

        let lineMatchesDay: Bool = if let activeDate {
            filter.targetDate != nil && activeDate == filter.targetDate
        } else {
            filter.fileMatchesDay
                || containsSubsequence(filter.dayPrefixBytes, in: buffer, start: start, end: end)
        }
        guard lineMatchesDay else { return 0 }

        return extractTokensFromLine(in: buffer, start: start, end: end)
    }

    private static func extractLeadingISODate(
        in buffer: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> ISODateKey? {
        var cursor = start
        while cursor < end, buffer[cursor] == 0x20 || buffer[cursor] == 0x09 {
            cursor += 1
        }
        if cursor < end, buffer[cursor] == 0x5B {
            cursor += 1
        }
        return ISODateKey.parse(in: buffer, at: cursor, end: end)
    }

    static func matchesBytes(
        _ needle: [UInt8],
        in buffer: UnsafeBufferPointer<UInt8>,
        at start: Int,
        end: Int
    ) -> Bool {
        let count = needle.count
        guard end - start >= count else { return false }
        for offset in 0 ..< count where buffer[start + offset] != needle[offset] {
            return false
        }
        return true
    }

    private static func containsSubsequence(
        _ needle: [UInt8],
        in buffer: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        let count = needle.count
        guard count > 0, end - start >= count else { return false }
        let first = needle[0]
        let lastStart = end - count
        var index = start
        while index <= lastStart {
            if buffer[index] == first, matchesBytes(needle, in: buffer, at: index, end: end) {
                return true
            }
            index += 1
        }
        return false
    }
}
