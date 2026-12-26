import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class PortablePreferencesCLITests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "PortablePreferencesCLITests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedDefaults() throws -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.zmeter.tests.portable.cli.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return (suiteName, defaults)
    }

    func testCLIOptionParsingForConfigPreferences() throws {
        let exportStdout = try ZMeterCLIOptions.parse(["config", "preferences", "export"])
        XCTAssertEqual(exportStdout.command, .configPreferencesExport)
        XCTAssertNil(exportStdout.fileURL)
        XCTAssertEqual(exportStdout.format, .text)
        XCTAssertNil(exportStdout.defaultsDomain)

        let exportFile = try ZMeterCLIOptions.parse([
            "config", "preferences", "export",
            "--file", "/tmp/zmeter-prefs.json",
            "--format", "json",
            "--defaults-domain", "com.example.zmeter"
        ])
        XCTAssertEqual(exportFile.command, .configPreferencesExport)
        XCTAssertEqual(exportFile.fileURL?.path(percentEncoded: false), "/tmp/zmeter-prefs.json")
        XCTAssertEqual(exportFile.format, .json)
        XCTAssertEqual(exportFile.defaultsDomain, "com.example.zmeter")

        let importFile = try ZMeterCLIOptions.parse([
            "config", "preferences", "import",
            "--file=/tmp/zmeter-prefs.json",
            "--format=json",
            "--defaults-domain=com.example.zmeter"
        ])
        XCTAssertEqual(importFile.command, .configPreferencesImport)
        XCTAssertEqual(importFile.fileURL?.path(percentEncoded: false), "/tmp/zmeter-prefs.json")
        XCTAssertEqual(importFile.format, .json)
        XCTAssertEqual(importFile.defaultsDomain, "com.example.zmeter")

        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["config", "preferences", "import"])) { error in
            XCTAssertEqual(error as? ZMeterCLIParseError, .missingRequiredOption("--file"))
        }
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["config", "unknown"]))
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["config", "preferences", "reset"]))
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["config", "preferences", "export", "--fresh"]))

        XCTAssertEqual(try ZMeterCLIOptions.parse(["config", "--help"]).command, .help)
        XCTAssertTrue(CLIFormatter.helpText.contains("config preferences export"))
        XCTAssertTrue(CLIFormatter.helpText.contains("config preferences import"))
        XCTAssertTrue(CLIFormatter.helpText.contains("--defaults-domain"))
    }

    func testCLIRunnerExportStdoutAndFileRoundTrip() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(path: "dotfiles/zmeter-preferences.json")
        let (sourceSuite, sourceDefaults) = try makeIsolatedDefaults()
        let (targetSuite, targetDefaults) = try makeIsolatedDefaults()

        let sample = PortablePreferencesTests.makeSampleBundle()
        QuotaDisplayPersistence.save(sample.quotaSettings, to: sourceDefaults)
        SubscriptionPersistence.save(sample.subscriptions, to: sourceDefaults)

        let stdoutExport = ZMeterCLIRunner.run(arguments: [
            "config", "preferences", "export", "--defaults-domain", sourceSuite
        ])
        XCTAssertEqual(stdoutExport.exitCode, 0)
        XCTAssertTrue(stdoutExport.stderr.isEmpty)
        XCTAssertEqual(try PortablePreferencesStore.decode(from: Data(stdoutExport.stdout.utf8)), sample)

        let fileExport = ZMeterCLIRunner.run(arguments: [
            "config", "preferences", "export",
            "--file", fileURL.path(percentEncoded: false),
            "--format", "json",
            "--defaults-domain", sourceSuite
        ])
        XCTAssertEqual(fileExport.exitCode, 0)
        let exportPayload = try JSONDecoder().decode(
            CLIPreferencesResultPayload.self,
            from: Data(fileExport.stdout.utf8)
        )
        XCTAssertEqual(exportPayload.action, "export")
        XCTAssertEqual(exportPayload.schemaVersion, 1)
        XCTAssertEqual(exportPayload.subscriptionCount, 2)

        let fileImport = ZMeterCLIRunner.run(arguments: [
            "config", "preferences", "import",
            "--file", fileURL.path(percentEncoded: false),
            "--format", "json",
            "--defaults-domain", targetSuite
        ])
        XCTAssertEqual(fileImport.exitCode, 0)
        let importPayload = try JSONDecoder().decode(
            CLIPreferencesResultPayload.self,
            from: Data(fileImport.stdout.utf8)
        )
        XCTAssertEqual(importPayload.action, "import")
        XCTAssertEqual(importPayload.defaultsDomain, targetSuite)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: targetDefaults), sample.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: targetDefaults), sample.subscriptions)
    }

    func testCLIRunnerInvalidImportExitsNonZeroWithoutMutatingDefaults() throws {
        let dir = try makeTempDir()
        let (targetSuite, targetDefaults) = try makeIsolatedDefaults()
        let sample = PortablePreferencesTests.makeSampleBundle()
        QuotaDisplayPersistence.save(sample.quotaSettings, to: targetDefaults)
        SubscriptionPersistence.save(sample.subscriptions, to: targetDefaults)

        let badFile = dir.appending(component: "bad.json")
        try Data(#"{"schemaVersion":99,"quotaSettings":{},"subscriptions":{}}"#.utf8).write(to: badFile)
        let badImport = ZMeterCLIRunner.run(arguments: [
            "config", "preferences", "import",
            "--file", badFile.path(percentEncoded: false),
            "--defaults-domain", targetSuite
        ])
        XCTAssertEqual(badImport.exitCode, 1)
        XCTAssertTrue(badImport.stdout.isEmpty)
        XCTAssertTrue(badImport.stderr.contains("Unsupported schemaVersion 99"))
        XCTAssertEqual(QuotaDisplayPersistence.load(from: targetDefaults), sample.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: targetDefaults), sample.subscriptions)
    }

    func testCLIRunnerInvalidImportEmitsEnglishErrorEvenWhenChinesePreferred() throws {
        let previousLang = ProcessInfo.processInfo.environment["ZMETER_LANG"]
        setenv("ZMETER_LANG", "zh", 1)
        AppLanguage.invalidateCache()
        defer {
            if let previousLang {
                setenv("ZMETER_LANG", previousLang, 1)
            } else {
                unsetenv("ZMETER_LANG")
            }
            AppLanguage.invalidateCache()
        }

        let dir = try makeTempDir()
        let (targetSuite, _) = try makeIsolatedDefaults()
        let badFile = dir.appending(component: "bad-zh.json")
        try Data(#"{"schemaVersion":99,"quotaSettings":{},"subscriptions":{}}"#.utf8).write(to: badFile)
        let badImport = ZMeterCLIRunner.run(arguments: [
            "config", "preferences", "import",
            "--file", badFile.path(percentEncoded: false),
            "--defaults-domain", targetSuite
        ])
        XCTAssertEqual(badImport.exitCode, 1)
        XCTAssertTrue(badImport.stdout.isEmpty)
        XCTAssertTrue(badImport.stderr.contains("Unsupported schemaVersion 99"))
    }

    @MainActor
    func testStoreExportAndImportReloadsLiveStateAndNotices() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "zmeter-preferences.json")
        let (_, sourceDefaults) = try makeIsolatedDefaults()
        let (_, targetDefaults) = try makeIsolatedDefaults()

        let sample = PortablePreferencesTests.makeSampleBundle()
        QuotaDisplayPersistence.save(sample.quotaSettings, to: sourceDefaults)
        SubscriptionPersistence.save(sample.subscriptions, to: sourceDefaults)

        let sourceStore = Store(
            defaults: sourceDefaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "source-snap.json"))
        )
        if case let .failure(error) = sourceStore.exportPortablePreferences(to: fileURL) {
            XCTFail("Expected export success, got \(error)")
        }
        XCTAssertEqual(sourceStore.portablePreferencesNotice?.kind, .success)

        let targetStore = Store(
            defaults: targetDefaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "target-snap.json"))
        )
        if case let .failure(error) = targetStore.importPortablePreferences(from: fileURL) {
            XCTFail("Expected import success, got \(error)")
        }
        XCTAssertEqual(targetStore.quotaSettings, sample.quotaSettings)
        XCTAssertEqual(targetStore.subscriptions, sample.subscriptions)
        XCTAssertEqual(targetStore.portablePreferencesNotice?.kind, .success)

        let invalidURL = dir.appending(component: "invalid.json")
        try Data(#"{"schemaVersion":1,"quotaSettings":{},"subscriptions":{},"secret":"x"}"#.utf8).write(to: invalidURL)
        if case .success = targetStore.importPortablePreferences(from: invalidURL) {
            XCTFail("Expected invalid bundle import to fail")
        }
        XCTAssertEqual(targetStore.quotaSettings, sample.quotaSettings)
        XCTAssertEqual(targetStore.subscriptions, sample.subscriptions)
        XCTAssertEqual(targetStore.portablePreferencesNotice?.kind, .error)
    }
}
