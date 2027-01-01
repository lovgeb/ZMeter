import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class CustomPricingAndTerminalRecoveryTests: XCTestCase {
    func testCustomPricingSubtitleAndInlineDiagnostics() {
        XCTAssertEqual(
            CustomPricingSectionView.statusSubtitle(
                for: .loaded(count: 3, skippedCount: 0),
                chinese: false
            ),
            "3 custom rates loaded · custom-pricing.json"
        )
        XCTAssertEqual(
            CustomPricingSectionView.statusSubtitle(
                for: .loaded(count: 2, skippedCount: 1),
                chinese: false
            ),
            "2 custom rates loaded (1 skipped) · custom-pricing.json"
        )
        XCTAssertTrue(
            CustomPricingSectionView.statusSubtitle(
                for: .loaded(count: 2, skippedCount: 1),
                chinese: true
            ).contains("已跳过 1 条")
        )

        let invalidMessage = CustomPricingSectionView.inlineDiagnosticMessage(
            for: .invalid("Invalid JSON at /Users/alice/secret.json"),
            fileNotice: nil,
            chinese: false
        )
        XCTAssertNotNil(invalidMessage)
        XCTAssertFalse(invalidMessage?.contains("/Users/alice") ?? true)

        let skippedMessage = CustomPricingSectionView.inlineDiagnosticMessage(
            for: .loaded(count: 1, skippedCount: 2),
            fileNotice: nil,
            chinese: false
        )
        XCTAssertEqual(skippedMessage, "Skipped 2 invalid entries in custom-pricing.json.")

        let fileNotice = Store.CustomPricingFileNotice(message: "Could not open custom-pricing.json.")
        let noticeMessage = CustomPricingSectionView.inlineDiagnosticMessage(
            for: .missing,
            fileNotice: fileNotice,
            chinese: false
        )
        XCTAssertEqual(noticeMessage, "Could not open custom-pricing.json.")
    }

    @MainActor
    func testOpenCustomPricingFileCapturesPrepareFailureAndOpenFailure() async throws {
        let dir = try makeTempDirectory()
        let pricingDir = dir.appending(component: "pricing", directoryHint: .isDirectory)
        let pricingFile = pricingDir.appending(
            component: LocalPricingResolver.fileName,
            directoryHint: .notDirectory
        )
        let store = try makeTestStore(dir: dir, pricingDir: pricingDir, pricingFile: pricingFile)

        store.customPricingFilePreparer = { _, _ in
            throw NSError(
                domain: "ZMeterTest",
                code: 13,
                userInfo: [NSLocalizedDescriptionKey: "Permission denied at /Users/alice/custom-pricing.json"]
            )
        }
        store.openCustomPricingFile()
        try await waitUntil { store.customPricingFileNotice != nil }
        let prepareNotice = try XCTUnwrap(store.customPricingFileNotice)
        XCTAssertTrue(prepareNotice.canRevealInFinder)
        XCTAssertFalse(prepareNotice.message.contains("/Users/alice"))

        store.dismissCustomPricingFileNotice()
        XCTAssertNil(store.customPricingFileNotice)

        store.customPricingFilePreparer = { _, _ in false }
        store.customPricingFileOpener = { _ in false }
        store.openCustomPricingFile()
        try await waitUntil { store.customPricingFileNotice != nil }
        XCTAssertNotNil(store.customPricingFileNotice)

        var revealedURLs: [URL] = []
        store.customPricingFileRevealer = { urls in revealedURLs = urls }
        store.revealCustomPricingFileInFinder()
        XCTAssertEqual(revealedURLs, [pricingDir])
    }

    @MainActor
    func testRunInTerminalRunsOffMainActorAndCapturesAutomationDenial() async throws {
        let dir = try makeTempDirectory()
        let pricingDir = dir.appending(component: "pricing", directoryHint: .isDirectory)
        let pricingFile = pricingDir.appending(
            component: LocalPricingResolver.fileName,
            directoryHint: .notDirectory
        )
        let store = try makeTestStore(dir: dir, pricingDir: pricingDir, pricingFile: pricingFile)

        let ranOnMainLock = NSLock()
        var ranOnMainThread = true
        var copiedCommands: [String] = []
        var openedSettingsURLs: [URL] = []

        store.terminalScriptRunner = { _ in
            let isMain = Thread.isMainThread
            ranOnMainLock.withLock { ranOnMainThread = isMain }
            return Store.TerminalCommandOutput(
                exitCode: 1,
                stderr: "execution error: Not authorized to send Apple events to Terminal. (-1743)"
            )
        }
        store.pasteboardCopier = { command in copiedCommands.append(command) }
        store.automationSettingsOpener = { url in
            openedSettingsURLs.append(url)
            return true
        }

        store.runAllowedCommandInTerminal("tokscale login")
        try await waitUntil { store.terminalLaunchNotice != nil }

        XCTAssertFalse(ranOnMainLock.withLock { ranOnMainThread })
        XCTAssertEqual(copiedCommands, ["tokscale login"])
        let notice = try XCTUnwrap(store.terminalLaunchNotice)
        XCTAssertEqual(notice.command, "tokscale login")
        XCTAssertTrue(notice.isAutomationDenied)

        XCTAssertTrue(store.openAutomationSettings())
        XCTAssertEqual(openedSettingsURLs.map(\.absoluteString), [Store.automationSettingsURLString])

        store.dismissTerminalLaunchNotice()
        XCTAssertNil(store.terminalLaunchNotice)
    }
}

private extension CustomPricingAndTerminalRecoveryTests {
    func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-diag-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.UnifiedDiagnostics.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor
    func makeTestStore(dir: URL, pricingDir: URL, pricingFile: URL) throws -> Store {
        let defaults = try makeIsolatedDefaults()
        let service = TokscaleService(
            keychain: InMemoryProfileKeyStore(),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false
        )
        return Store(
            service: service,
            defaults: defaults,
            installedAgentDetector: detector,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            quotaHistoryStore: QuotaHistoryStore(
                historyURL: dir.appending(component: "quota-history.json")
            ),
            customPricingFileURL: pricingFile,
            customPricingDirectoryURL: pricingDir
        )
    }

    @MainActor
    func waitUntil(
        timeout: TimeInterval = 2.0,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
