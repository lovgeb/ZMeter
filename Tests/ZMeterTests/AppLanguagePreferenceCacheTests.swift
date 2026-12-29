import Foundation
import XCTest
@testable import ZMeterCore
@testable import ZMeterShared

final class AppLanguagePreferenceCacheTests: XCTestCase {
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

    func testUserPreferenceOverridesSystemLocaleAndInvalidatesCache() {
        unsetenv("ZMETER_LANG")
        AppLanguage.setUserPreference(.system)
        AppLanguage.invalidateCache()
        let resolutionsBefore = AppLanguageCache.shared.resolutionCount

        AppLanguage.setUserPreference(.english)
        XCTAssertFalse(AppLanguageCache.shared.isCached)
        XCTAssertFalse(prefersChinese)
        XCTAssertEqual(L("Language"), "Language")
        XCTAssertEqual(L("System"), "System")
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 1)

        // Setting the same preference again preserves the warm cache.
        AppLanguage.setUserPreference(.english)
        XCTAssertTrue(AppLanguageCache.shared.isCached)
        XCTAssertFalse(prefersChinese)
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 1)

        AppLanguage.setUserPreference(.simplifiedChinese)
        XCTAssertFalse(AppLanguageCache.shared.isCached)
        XCTAssertTrue(prefersChinese)
        XCTAssertEqual(L("Language"), "语言")
        XCTAssertEqual(L("System"), "跟随系统")
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount - resolutionsBefore, 2)

        AppLanguage.setUserPreference(.system)
        XCTAssertFalse(AppLanguageCache.shared.isCached)
    }

    func testEnvironmentOverrideTakesPrecedenceOverUserPreference() {
        setenv("ZMETER_LANG", "en", 1)
        AppLanguage.setUserPreference(.simplifiedChinese)
        AppLanguage.invalidateCache()

        XCTAssertTrue(AppLanguage.hasEnvironmentOverride)
        XCTAssertFalse(prefersChinese)
        XCTAssertEqual(L("Language"), "Language")

        setenv("ZMETER_LANG", "zh-Hans", 1)
        AppLanguage.setUserPreference(.english)
        AppLanguage.invalidateCache()

        XCTAssertTrue(AppLanguage.hasEnvironmentOverride)
        XCTAssertTrue(prefersChinese)
        XCTAssertEqual(L("Language"), "语言")

        unsetenv("ZMETER_LANG")
        AppLanguage.invalidateCache()

        XCTAssertFalse(AppLanguage.hasEnvironmentOverride)
        XCTAssertFalse(prefersChinese)
    }

    func testPureOverloadRespectsEnvOverPreferenceOverPreferredLanguages() {
        unsetenv("ZMETER_LANG")
        AppLanguage.invalidateCache()
        let resolutionsBefore = AppLanguageCache.shared.resolutionCount

        XCTAssertFalse(
            AppLanguage.prefersChinese(
                environment: ["ZMETER_LANG": "en"],
                preferredLanguages: ["zh-Hans-CN"],
                preference: .simplifiedChinese
            )
        )
        XCTAssertTrue(
            AppLanguage.prefersChinese(
                environment: ["ZMETER_LANG": "zh"],
                preferredLanguages: ["en-US"],
                preference: .english
            )
        )
        XCTAssertTrue(
            AppLanguage.prefersChinese(
                environment: [:],
                preferredLanguages: ["en-US"],
                preference: .simplifiedChinese
            )
        )
        XCTAssertFalse(
            AppLanguage.prefersChinese(
                environment: [:],
                preferredLanguages: ["zh-Hans-CN"],
                preference: .english
            )
        )
        XCTAssertTrue(
            AppLanguage.prefersChinese(
                environment: [:],
                preferredLanguages: ["zh-Hans-CN"],
                preference: .system
            )
        )
        XCTAssertFalse(
            AppLanguage.prefersChinese(
                environment: [:],
                preferredLanguages: ["en-US"],
                preference: .system
            )
        )
        XCTAssertFalse(AppLanguageCache.shared.isCached)
        XCTAssertEqual(AppLanguageCache.shared.resolutionCount, resolutionsBefore)
    }

    func testSharedDateFormatterResolvedLocaleParityWithUserPreference() {
        unsetenv("ZMETER_LANG")
        SharedDateFormatter.invalidateFormatterCache()
        defer { SharedDateFormatter.invalidateFormatterCache() }

        let enGB = Locale(identifier: "en_GB")
        let zhTW = Locale(identifier: "zh_Hant_TW")
        let enUS = Locale(identifier: "en_US")
        let zhHansCN = Locale(identifier: "zh_Hans_CN")

        AppLanguage.setUserPreference(.english)
        XCTAssertEqual(SharedDateFormatter.resolvedLocale(currentLocale: enGB).identifier, enGB.identifier)
        XCTAssertEqual(SharedDateFormatter.resolvedLocale(currentLocale: zhTW).identifier, enUS.identifier)

        AppLanguage.setUserPreference(.simplifiedChinese)
        XCTAssertEqual(SharedDateFormatter.resolvedLocale(currentLocale: enGB).identifier, zhHansCN.identifier)
        XCTAssertEqual(SharedDateFormatter.resolvedLocale(currentLocale: zhTW).identifier, zhTW.identifier)
    }
}
