import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class LocalizationCatalogParityTests: XCTestCase {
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

    func testAllEightLocalesHaveCompleteKeyAndFormatSpecifierParity() throws {
        let englishTable = LocalizationCatalog.stringsTable(for: .en)
        XCTAssertGreaterThan(englishTable.count, 1000)

        for language in AppLanguageCode.allCases where language != .en {
            let table = LocalizationCatalog.stringsTable(for: language)
            XCTAssertEqual(
                Set(table.keys),
                Set(englishTable.keys),
                "Key mismatch between en and \(language.rawValue)"
            )

            for (key, englishValue) in englishTable {
                let localizedValue = try XCTUnwrap(
                    table[key],
                    "Missing key '\(key)' in \(language.rawValue)"
                )
                XCTAssertFalse(
                    localizedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Empty translation for '\(key)' in \(language.rawValue)"
                )
                XCTAssertEqual(
                    formatSpecifiers(in: localizedValue),
                    formatSpecifiers(in: englishValue),
                    "Format specifier mismatch for '\(key)' in \(language.rawValue)"
                )
            }
        }
    }

    func testStringsDictPluralRulesResolveAcrossAllEightLocales() {
        for language in AppLanguageCode.allCases {
            let singular = LPlural("%d active days", count: 1, language: language)
            let plural = LPlural("%d active days", count: 5, language: language)
            XCTAssertTrue(singular.contains("1"), "Expected count 1 in \(language.rawValue): \(singular)")
            XCTAssertTrue(plural.contains("5"), "Expected count 5 in \(language.rawValue): \(plural)")

            let failures = LPlural("%d check failures", count: 3, language: language)
            XCTAssertTrue(failures.contains("3"), "Expected count 3 in \(language.rawValue): \(failures)")

            let messages = LPlural("%d messages", count: 12, language: language)
            XCTAssertTrue(messages.contains("12"), "Expected count 12 in \(language.rawValue): \(messages)")
        }

        XCTAssertEqual(LPlural("%d active days", count: 1, language: .en), "1 active day")
        XCTAssertEqual(LPlural("%d active days", count: 5, language: .en), "5 active days")
        XCTAssertEqual(LPlural("%d check failures", count: 1, language: .en), "1 check failure")
        XCTAssertEqual(LPlural("%d check failures", count: 2, language: .en), "2 check failures")
    }

    func testAppLanguagePreferenceBackwardCompatibleCodableAndBCP47Decoding() throws {
        let legacyEnglish = try JSONDecoder().decode(AppLanguagePreference.self, from: Data(#""english""#.utf8))
        XCTAssertEqual(legacyEnglish, .english)

        let legacyChinese = try JSONDecoder().decode(
            AppLanguagePreference.self,
            from: Data(#""simplifiedChinese""#.utf8)
        )
        XCTAssertEqual(legacyChinese, .simplifiedChinese)

        let codePairs: [(String, AppLanguagePreference)] = [
            ("en", .english),
            ("zh-Hans", .simplifiedChinese),
            ("zh-Hant", .traditionalChinese),
            ("ja", .japanese),
            ("ko", .korean),
            ("de", .german),
            ("fr", .french),
            ("es", .spanish),
            ("system", .system)
        ]

        for (raw, expected) in codePairs {
            let decoded = try JSONDecoder().decode(AppLanguagePreference.self, from: Data(#""\#(raw)""#.utf8))
            XCTAssertEqual(decoded, expected)
        }
    }

    func testEnvironmentOverrideSupportsAllEightLocales() {
        let expectedLanguageLabels: [(AppLanguageCode, String)] = [
            (.en, "Language"),
            (.zhHans, "语言"),
            (.zhHant, "語言"),
            (.ja, "言語"),
            (.ko, "언어"),
            (.de, "Sprache"),
            (.fr, "Langue"),
            (.es, "Idioma")
        ]

        for (code, expectedLabel) in expectedLanguageLabels {
            setenv("ZMETER_LANG", code.rawValue, 1)
            AppLanguage.invalidateCache()
            XCTAssertTrue(AppLanguage.hasEnvironmentOverride)
            XCTAssertEqual(AppLanguage.activeLanguage(), code)
            XCTAssertEqual(L("Language"), expectedLabel)
        }
    }

    func testSectionTrackingUsesCJKScriptDetectionAcrossAllEightLocales() {
        for code in AppLanguageCode.allCases {
            setenv("ZMETER_LANG", code.rawValue, 1)
            AppLanguage.invalidateCache()
            XCTAssertEqual(ZType.sectionTracking, code.isCJK ? 0 : 0.7)
        }
    }

    func testWidgetAndInfoPlistCatalogsCoverAllEightLocales() throws {
        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        for code in AppLanguageCode.allCases {
            let widgetURL = repoRoot.appending(
                path: "Resources/ZMeterWidget/\(code.rawValue).lproj/Localizable.strings"
            )
            let widgetTable = try XCTUnwrap(NSDictionary(contentsOf: widgetURL) as? [String: String])
            XCTAssertEqual(widgetTable.count, 6, "Expected 6 widget keys in \(code.rawValue)")

            let infoPlistURL = repoRoot.appending(
                path: "Resources/AppLocalization/\(code.rawValue).lproj/InfoPlist.strings"
            )
            let infoPlistTable = try XCTUnwrap(NSDictionary(contentsOf: infoPlistURL) as? [String: String])
            let usageDesc = try XCTUnwrap(infoPlistTable["NSAppleEventsUsageDescription"])
            XCTAssertFalse(usageDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func formatSpecifiers(in text: String) -> [String] {
        let pattern = #"%%|%(?:\d+\$)?[-+# 0']*(?:\*|\d+)?(?:\.(?:\*|\d+))?"#
            + #"(?:hh|h|ll|l|q|L|z|t|j)?([@dDuUxXoOfeEgGcCsSp])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        var result: [String] = []
        for match in regex.matches(in: text, range: range) {
            guard let fullRange = Range(match.range, in: text) else { continue }
            let token = String(text[fullRange])
            if token == "%%" { continue }
            if let typeRange = Range(match.range(at: 1), in: text) {
                result.append("%\(text[typeRange])")
            }
        }
        return result.sorted()
    }
}
