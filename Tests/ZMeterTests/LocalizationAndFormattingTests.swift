import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class LocalizationAndFormattingTests: XCTestCase {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    func testDynamicLanguageResolutionRespectsEnvOverrideAndPreferredLanguages() {
        XCTAssertTrue(AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "zh"], preferredLanguages: ["en-US"]))
        XCTAssertTrue(
            AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "zh-Hans"], preferredLanguages: ["en-US"])
        )
        XCTAssertFalse(
            AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "en"], preferredLanguages: ["zh-Hans-CN"])
        )
        XCTAssertFalse(
            AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "EN-US"], preferredLanguages: ["zh-Hans-CN"])
        )
        XCTAssertTrue(AppLanguage.prefersChinese(environment: [:], preferredLanguages: ["zh-Hans-CN", "en-US"]))
        XCTAssertFalse(AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "   "], preferredLanguages: ["en-US"]))
        XCTAssertFalse(AppLanguage.prefersChinese(environment: [:], preferredLanguages: []))
    }

    func testWidgetStringsLocalizedInEnglishAndChineseWithoutMobileTapCopy() {
        let widgetKeys = [
            "Monitor AI coding agent quotas and today's token usage at a glance.",
            "Wk",
            "No quota",
            "today",
            "No active quota providers",
            "Today",
            "Week",
            "Refresh ZMeter",
            "Open ZMeter",
            "Open ZMeter to sync quotas"
        ]

        for key in widgetKeys {
            let english = L(key, chinese: false)
            let chinese = L(key, chinese: true)
            XCTAssertFalse(english.isEmpty)
            XCTAssertFalse(chinese.isEmpty)
            XCTAssertNotEqual(english, chinese)
            XCTAssertFalse(english.contains("Tap"))
            XCTAssertFalse(chinese.contains("Tap"))
        }

        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let reset = makeUTCDate(year: 2026, month: 5, day: 15, hour: 14, minute: 30)

        let englishLabel = WidgetResetFormatter.resetsLabel(
            for: reset, now: now, calendar: calendar, locale: Locale(identifier: "en_GB"), chinese: false
        )
        let chineseLabel = WidgetResetFormatter.resetsLabel(
            for: reset, now: now, calendar: calendar, locale: Locale(identifier: "zh_Hans_CN"), chinese: true
        )
        XCTAssertEqual(englishLabel, "Resets 14:30")
        XCTAssertTrue(chineseLabel.hasSuffix("重置"))
        XCTAssertFalse(chineseLabel.contains("Resets"))
    }

    func testStaleAgeLabelUsesNativeChineseAndEnglishUnits() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-30), now: now, chinese: true),
            "刚刚"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-30), now: now, chinese: false),
            "just now"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-5 * 60), now: now, chinese: true),
            "5 分钟前"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-5 * 60), now: now, chinese: false),
            "5m ago"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-2 * 3600), now: now, chinese: true),
            "2 小时前"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-2 * 3600), now: now, chinese: false),
            "2h ago"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-24 * 3600), now: now, chinese: true),
            "1 天前"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-24 * 3600), now: now, chinese: false),
            "1d ago"
        )
    }

    func testQuotaSourcesAndNoticesHideRawBackendIDsWhilePreservingRawValues() {
        XCTAssertEqual(QuotaSource.tokscale.rawValue, "tokscale")
        XCTAssertEqual(QuotaSource.omp.rawValue, "omp")
        XCTAssertEqual(QuotaSource.agy.rawValue, "agy")

        let rawIDs = ["tokscale", "omp", "agy"]
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        for source in [QuotaSource.tokscale, .omp, .agy] {
            for chinese in [false, true] {
                let name = source.displayName(chinese: chinese)
                let summary = SourceHealth.failed(
                    source: source,
                    error: TokscaleError.timedOut(tool: source.rawValue, seconds: 10),
                    at: now
                ).summaryText(chinese: chinese)

                for rawID in rawIDs {
                    XCTAssertFalse(name.lowercased().contains(rawID))
                    XCTAssertFalse(summary.lowercased().contains(rawID))
                }
            }
        }

        XCTAssertEqual(
            PortablePreferencesError.emptyInput.localizedDescription(chinese: false),
            "Preferences file is empty."
        )
        XCTAssertEqual(
            PortablePreferencesError.emptyInput.localizedDescription(chinese: true),
            "偏好设置文件为空。"
        )
    }

    func testSharedDateFormatterSameDayTimesRespectLocales() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let sameDay = makeUTCDate(year: 2026, month: 5, day: 15, hour: 14, minute: 30)

        let enUS = Locale(identifier: "en_US")
        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")

        let sameDayUS = SharedDateFormatter.shortResetStamp(
            for: sameDay, now: now, calendar: calendar, locale: enUS, chinese: false
        )
        let sameDayGB = SharedDateFormatter.shortResetStamp(
            for: sameDay, now: now, calendar: calendar, locale: enGB, chinese: false
        )
        let sameDayZH = SharedDateFormatter.shortResetStamp(
            for: sameDay, now: now, calendar: calendar, locale: zhCN, chinese: true
        )

        XCTAssertEqual(sameDayUS, expectedTemplateFormat(sameDay, template: "jm", locale: enUS))
        XCTAssertEqual(sameDayGB, expectedTemplateFormat(sameDay, template: "jm", locale: enGB))
        XCTAssertEqual(sameDayZH, expectedTemplateFormat(sameDay, template: "jm", locale: zhCN))
        XCTAssertTrue(sameDayUS.contains("2:30"))
        XCTAssertEqual(sameDayGB, "14:30")
        XCTAssertNotEqual(sameDayUS, sameDayGB)
    }

    func testSharedDateFormatterFutureDatesAndExportsRespectLocales() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let futureDay = makeUTCDate(year: 2026, month: 5, day: 18, hour: 14, minute: 30)

        let enUS = Locale(identifier: "en_US")
        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")

        let futureUS = SharedDateFormatter.shortResetStamp(
            for: futureDay, now: now, calendar: calendar, locale: enUS, chinese: false
        )
        let futureGB = SharedDateFormatter.shortResetStamp(
            for: futureDay, now: now, calendar: calendar, locale: enGB, chinese: false
        )
        let futureZH = SharedDateFormatter.shortResetStamp(
            for: futureDay, now: now, calendar: calendar, locale: zhCN, chinese: true
        )

        XCTAssertEqual(futureUS, expectedTemplateFormat(futureDay, template: "MMMd", locale: enUS))
        XCTAssertEqual(futureGB, expectedTemplateFormat(futureDay, template: "MMMd", locale: enGB))
        XCTAssertEqual(futureZH, expectedTemplateFormat(futureDay, template: "MMMd", locale: zhCN))
        XCTAssertTrue(futureZH.contains("月"))
        XCTAssertNotEqual(futureUS, futureGB)
        XCTAssertNotEqual(futureUS, futureZH)

        XCTAssertEqual(
            WidgetResetFormatter.shortStamp(for: futureDay, now: now, calendar: calendar, locale: enGB, chinese: false),
            futureGB
        )
        XCTAssertEqual(
            ExportCardStyle.formattedStamp(from: futureDay, calendar: calendar, locale: zhCN, chinese: true),
            expectedTemplateFormat(futureDay, template: "yMMMdjm", locale: zhCN)
        )
    }

    func testChineseGlossaryDoesNotMixAgentAndZhiNengTi() {
        let zhTranslations = LocalizationCatalog.chineseTranslations
        XCTAssertTrue(zhTranslations.values.contains { $0.contains("Agent") })
        XCTAssertFalse(zhTranslations.values.contains { $0.contains("智能体") })
    }

    func testAppLanguagePreferenceDisplayTitlesUseNativeFixedNames() {
        XCTAssertEqual(AppLanguagePreference.system.displayTitle(chinese: false), "System")
        XCTAssertEqual(AppLanguagePreference.system.displayTitle(chinese: true), "跟随系统")
        XCTAssertEqual(AppLanguagePreference.english.displayTitle(chinese: false), "English")
        XCTAssertEqual(AppLanguagePreference.english.displayTitle(chinese: true), "English")
        XCTAssertEqual(AppLanguagePreference.simplifiedChinese.displayTitle(chinese: false), "简体中文")
        XCTAssertEqual(AppLanguagePreference.simplifiedChinese.displayTitle(chinese: true), "简体中文")
        XCTAssertEqual(L("Language", chinese: false), "Language")
        XCTAssertEqual(L("Language", chinese: true), "语言")
        XCTAssertEqual(
            L("Overridden by ZMETER_LANG environment variable", chinese: true),
            "当前由 ZMETER_LANG 环境变量覆盖"
        )
    }

    func testQuotaDisplaySettingsAppLanguagePersistenceAndLegacyDecoding() throws {
        // Legacy JSON without appLanguage decodes cleanly with default .system
        let legacyJSON = Data(#"{"statusBarStyle":"rings","refreshInterval":"auto"}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.appLanguage, .system)

        // Round-trip encoding/decoding and sanitized preserve every preference case
        for preference in AppLanguagePreference.allCases {
            var settings = QuotaDisplaySettings.default
            settings.setAppLanguage(preference)
            XCTAssertEqual(settings.sanitized.appLanguage, preference)

            let encoded = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
            XCTAssertEqual(decoded.appLanguage, preference)
        }

        // PortablePreferencesImportPreview counts appLanguage changes
        let incomingSettings = QuotaDisplaySettings(appLanguage: .simplifiedChinese)
        let bundle = PortablePreferencesBundle(quotaSettings: incomingSettings, subscriptions: [:])
        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/zmeter-preferences.json"),
            bundle: bundle,
            currentSettings: .default,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 1)
    }

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        let calendar = utcCalendar
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func expectedTemplateFormat(_ date: Date, template: String, locale: Locale) -> String {
        let calendar = utcCalendar
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? template
        return formatter.string(from: date)
    }
}
