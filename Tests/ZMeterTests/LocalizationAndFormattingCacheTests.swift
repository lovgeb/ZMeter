import Foundation
import XCTest
@testable import ZMeterCore
@testable import ZMeterShared

final class SharedDateFormatterCacheTests: XCTestCase {
    private static let fixedNow = Date(timeIntervalSince1970: 1_778_846_400) // 2026-05-15T12:00:00Z
    private static let sameDayDate = Date(timeIntervalSince1970: 1_778_855_400) // 2026-05-15T14:30:00Z
    private static let futureDayDate = Date(timeIntervalSince1970: 1_779_114_600) // 2026-05-18T14:30:00Z

    override func setUp() {
        super.setUp()
        SharedDateFormatter.invalidateFormatterCache()
    }

    override func tearDown() {
        SharedDateFormatter.invalidateFormatterCache()
        super.tearDown()
    }

    func testOutputParityAcrossLocalesTemplatesAndTimeZones() throws {
        let locales = [
            Locale(identifier: "en_US"),
            Locale(identifier: "en_GB"),
            Locale(identifier: "zh_Hans_CN")
        ]
        let timeZones = try [
            XCTUnwrap(TimeZone(secondsFromGMT: 0)),
            XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600)),
            XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600)),
            XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        ]

        for locale in locales {
            for zone in timeZones {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                let isChinese = locale.identifier.hasPrefix("zh")

                XCTAssertEqual(
                    SharedDateFormatter.timeOfDay(
                        for: Self.sameDayDate, calendar: calendar, locale: locale, chinese: isChinese
                    ),
                    referenceFormat(Self.sameDayDate, template: "jm", calendar: calendar, locale: locale)
                )
                XCTAssertEqual(
                    SharedDateFormatter.shortResetStamp(
                        for: Self.futureDayDate,
                        now: Self.fixedNow,
                        calendar: calendar,
                        locale: locale,
                        chinese: isChinese
                    ),
                    referenceFormat(Self.futureDayDate, template: "MMMd", calendar: calendar, locale: locale)
                )
                XCTAssertEqual(
                    SharedDateFormatter.detailedResetStamp(
                        for: Self.futureDayDate,
                        now: Self.fixedNow,
                        calendar: calendar,
                        locale: locale,
                        chinese: isChinese
                    ),
                    referenceFormat(Self.futureDayDate, template: "Mdjm", calendar: calendar, locale: locale)
                )
                XCTAssertEqual(
                    SharedDateFormatter.exportTimestamp(
                        for: Self.futureDayDate, calendar: calendar, locale: locale, chinese: isChinese
                    ),
                    referenceFormat(Self.futureDayDate, template: "yMMMdjm", calendar: calendar, locale: locale)
                )
            }
        }
    }

    func testCacheReusesFormatterAndIsolatesFixedOffsetTimeZones() throws {
        let utcZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let plusEightZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = utcZone
        var plusEightCalendar = Calendar(identifier: .gregorian)
        plusEightCalendar.timeZone = plusEightZone
        let locale = Locale(identifier: "en_GB")

        let missesBefore = SharedDateFormatter.formatterCacheMissCount
        let firstUTC = SharedDateFormatter.timeOfDay(
            for: Self.sameDayDate, calendar: utcCalendar, locale: locale, chinese: false
        )
        let secondUTC = SharedDateFormatter.timeOfDay(
            for: Self.sameDayDate, calendar: utcCalendar, locale: locale, chinese: false
        )

        XCTAssertEqual(firstUTC, "14:30")
        XCTAssertEqual(secondUTC, firstUTC)
        XCTAssertEqual(SharedDateFormatter.formatterCacheMissCount - missesBefore, 1)
        XCTAssertEqual(SharedDateFormatter.cachedFormatterCount, 1)

        let plusEightStamp = SharedDateFormatter.timeOfDay(
            for: Self.sameDayDate, calendar: plusEightCalendar, locale: locale, chinese: false
        )
        XCTAssertEqual(plusEightStamp, "22:30")
        XCTAssertNotEqual(plusEightStamp, firstUTC)
        XCTAssertEqual(SharedDateFormatter.formatterCacheMissCount - missesBefore, 2)
        XCTAssertEqual(SharedDateFormatter.cachedFormatterCount, 2)
    }

    func testCacheInvalidatesOnLocaleAndTimeZoneNotifications() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let locale = Locale(identifier: "en_US")

        let missesBefore = SharedDateFormatter.formatterCacheMissCount
        _ = SharedDateFormatter.timeOfDay(for: Self.sameDayDate, calendar: calendar, locale: locale, chinese: false)
        XCTAssertEqual(SharedDateFormatter.cachedFormatterCount, 1)
        XCTAssertEqual(SharedDateFormatter.formatterCacheMissCount - missesBefore, 1)

        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        XCTAssertEqual(SharedDateFormatter.cachedFormatterCount, 0)

        _ = SharedDateFormatter.timeOfDay(for: Self.sameDayDate, calendar: calendar, locale: locale, chinese: false)
        XCTAssertEqual(SharedDateFormatter.cachedFormatterCount, 1)
        XCTAssertEqual(SharedDateFormatter.formatterCacheMissCount - missesBefore, 2)

        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        XCTAssertEqual(SharedDateFormatter.cachedFormatterCount, 0)

        _ = SharedDateFormatter.timeOfDay(for: Self.sameDayDate, calendar: calendar, locale: locale, chinese: false)
        XCTAssertEqual(SharedDateFormatter.cachedFormatterCount, 1)
        XCTAssertEqual(SharedDateFormatter.formatterCacheMissCount - missesBefore, 3)
    }

    func testCacheSizeIsBounded() throws {
        let locale = Locale(identifier: "en_GB")
        for offsetMinutes in 0 ..< 80 {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: offsetMinutes * 60))
            _ = SharedDateFormatter.timeOfDay(
                for: Self.sameDayDate, calendar: calendar, locale: locale, chinese: false
            )
            XCTAssertLessThanOrEqual(SharedDateFormatter.cachedFormatterCount, 64)
        }
    }

    func testConcurrentFormattingIsThreadSafe() throws {
        var mutableCalendar = Calendar(identifier: .gregorian)
        mutableCalendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let utcCalendar = mutableCalendar
        let locales = [
            Locale(identifier: "en_US"),
            Locale(identifier: "en_GB"),
            Locale(identifier: "zh_Hans_CN")
        ]
        let expected = locales.map { locale in
            referenceFormat(Self.futureDayDate, template: "Mdjm", calendar: utcCalendar, locale: locale)
        }

        let mismatches = LockedCounter()

        DispatchQueue.concurrentPerform(iterations: 300) { iteration in
            let slot = iteration % locales.count
            let locale = locales[slot]
            let formatted = SharedDateFormatter.detailedResetStamp(
                for: Self.futureDayDate,
                now: Self.fixedNow,
                calendar: utcCalendar,
                locale: locale,
                chinese: locale.identifier.hasPrefix("zh")
            )
            if formatted != expected[slot] {
                mismatches.increment()
            }
        }

        XCTAssertEqual(mismatches.value, 0)
        XCTAssertLessThanOrEqual(SharedDateFormatter.cachedFormatterCount, locales.count)
    }

    func testCachedFormattingBenchmarkLoopReusesSingleFormatter() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let locale = Locale(identifier: "en_GB")
        let expected = referenceFormat(Self.sameDayDate, template: "jm", calendar: calendar, locale: locale)

        let missesBefore = SharedDateFormatter.formatterCacheMissCount
        for _ in 0 ..< 500 {
            let output = SharedDateFormatter.timeOfDay(
                for: Self.sameDayDate, calendar: calendar, locale: locale, chinese: false
            )
            XCTAssertEqual(output, expected)
        }

        XCTAssertEqual(SharedDateFormatter.formatterCacheMissCount - missesBefore, 1)
    }

    private func referenceFormat(
        _ date: Date,
        template: String,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? template
        return formatter.string(from: date)
    }
}

final class AppLanguageCacheTests: XCTestCase {
    private var previousZMeterLang: String?

    override func setUp() {
        super.setUp()
        previousZMeterLang = ProcessInfo.processInfo.environment["ZMETER_LANG"]
        AppLanguage.setUserPreference(.system)
        AppLanguage.invalidateCache()
    }

    override func tearDown() {
        if let previousZMeterLang {
            setenv("ZMETER_LANG", previousZMeterLang, 1)
        } else {
            unsetenv("ZMETER_LANG")
        }
        AppLanguage.setUserPreference(.system)
        AppLanguage.invalidateCache()
        super.tearDown()
    }

    func testPrefersChineseAndLocalizationReuseCachedValue() {
        setenv("ZMETER_LANG", "zh", 1)
        AppLanguage.invalidateCache()
        XCTAssertFalse(AppLanguageCache.shared.isCached)

        let resolutionsBefore = AppLanguageCache.shared.resolutionCount
        for _ in 0 ..< 1000 {
            XCTAssertTrue(prefersChinese)
            XCTAssertEqual(L("Today"), "今日")
        }

        XCTAssertTrue(AppLanguageCache.shared.isCached)
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 1)
    }

    func testExplicitInvalidateAndLocaleNotificationRefreshCache() {
        setenv("ZMETER_LANG", "zh", 1)
        AppLanguage.invalidateCache()
        let resolutionsBefore = AppLanguageCache.shared.resolutionCount

        XCTAssertTrue(prefersChinese)
        XCTAssertEqual(L("Today"), "今日")
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 1)

        setenv("ZMETER_LANG", "en", 1)
        XCTAssertTrue(prefersChinese)

        AppLanguage.invalidateCache()
        XCTAssertFalse(AppLanguageCache.shared.isCached)
        XCTAssertFalse(prefersChinese)
        XCTAssertEqual(L("Today"), "Today")
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 2)

        setenv("ZMETER_LANG", "zh-Hans", 1)
        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        XCTAssertFalse(AppLanguageCache.shared.isCached)
        XCTAssertTrue(prefersChinese)
        XCTAssertEqual(L("Today"), "今日")
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 3)
    }

    func testPureOverloadBypassesCache() {
        setenv("ZMETER_LANG", "en", 1)
        AppLanguage.invalidateCache()
        let resolutionsBefore = AppLanguageCache.shared.resolutionCount

        XCTAssertTrue(AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "zh"], preferredLanguages: ["en-US"]))
        XCTAssertFalse(AppLanguageCache.shared.isCached)
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount, resolutionsBefore)

        XCTAssertFalse(prefersChinese)
        XCTAssertTrue(AppLanguageCache.shared.isCached)
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 1)
    }

    func testConcurrentLanguageReadsAreThreadSafe() {
        setenv("ZMETER_LANG", "zh", 1)
        AppLanguage.invalidateCache()
        let resolutionsBefore = AppLanguageCache.shared.resolutionCount

        let mismatches = LockedCounter()

        DispatchQueue.concurrentPerform(iterations: 400) { _ in
            if !prefersChinese || L("Today") != "今日" {
                mismatches.increment()
            }
        }

        XCTAssertEqual(mismatches.value, 0)
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 1)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}
