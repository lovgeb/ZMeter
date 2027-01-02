import Foundation
import SQLite3
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class LocalIDEQuotaReaderTests: XCTestCase {
    override func tearDown() {
        WindsurfLocalQuotaReader.invalidateCache()
        super.tearDown()
    }

    // MARK: - Catalog, Naming & Detection

    func testCatalogAliasesAndRuntimeCapabilityForLocalIDEProviders() {
        let windsurfQueries = ["Windsurf", "Codeium", "Devin Desktop"]
        for query in windsurfQueries {
            let matches = ProviderCatalog.search(query)
            XCTAssertTrue(
                matches.contains { $0.key == "windsurf" },
                "Expected query '\(query)' to match windsurf"
            )
            XCTAssertEqual(QuotaParser.canonicalKey(for: query), "windsurf")
        }

        let jetBrainsQueries = [
            "JetBrains", "IntelliJ", "PyCharm", "WebStorm", "Rider", "GoLand", "Android Studio"
        ]
        for query in jetBrainsQueries {
            let matches = ProviderCatalog.search(query)
            XCTAssertTrue(
                matches.contains { $0.key == "jetbrains-ai" },
                "Expected query '\(query)' to match jetbrains-ai"
            )
            XCTAssertEqual(QuotaParser.canonicalKey(for: query), "jetbrains-ai")
        }

        XCTAssertEqual(AgentNaming.displayName(for: "windsurf"), "Windsurf")
        XCTAssertEqual(AgentNaming.displayName(for: "jetbrains-ai"), "JetBrains AI")
        XCTAssertEqual(QuotaParser.displayName(forProvider: "windsurf"), "Windsurf")
        XCTAssertEqual(QuotaParser.displayName(forProvider: "jetbrains-ai"), "JetBrains AI")

        let windsurfCap = ProviderCredentialRegistry.runtimeCapability(for: "windsurf")
        let jetBrainsCap = ProviderCredentialRegistry.runtimeCapability(for: "jetbrains-ai")
        XCTAssertEqual(windsurfCap, .localIDE)
        XCTAssertEqual(jetBrainsCap, .localIDE)
        XCTAssertTrue(windsurfCap.showsActiveDot(for: .none))
        XCTAssertTrue(windsurfCap.isActiveBadge(for: .none))
        XCTAssertEqual(windsurfCap.badgeLabel(source: .none, chinese: false), "Local IDE")
    }

    func testInstalledAgentDetectorIncludesWindsurfAndJetBrainsSpecsAndConfigDirs() throws {
        let windsurfSpec = try XCTUnwrap(InstalledAgentDetector.knownSpecs["windsurf"])
        XCTAssertTrue(windsurfSpec.bundleIDs.contains("com.exafunction.windsurf"))
        XCTAssertTrue(windsurfSpec.cliBinaries.contains("windsurf"))

        let jetBrainsSpec = try XCTUnwrap(InstalledAgentDetector.knownSpecs["jetbrains-ai"])
        XCTAssertTrue(jetBrainsSpec.bundleIDs.contains("com.jetbrains.intellij"))
        XCTAssertTrue(jetBrainsSpec.bundleIDs.contains("com.google.android.studio"))
        XCTAssertTrue(jetBrainsSpec.cliBinaries.contains("idea"))

        let tempHome = try makeTempDir(prefix: "zmeter-ide-home")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let windsurfDir = tempHome.appending(path: "Library/Application Support/Windsurf/User/globalStorage")
        let jetBrainsDir = tempHome.appending(path: "Library/Application Support/JetBrains/IntelliJIdea2026.1")
        try FileManager.default.createDirectory(at: windsurfDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: jetBrainsDir, withIntermediateDirectories: true)

        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [],
            extensionDirs: [],
            localIDEConfigHome: tempHome,
            useLoginShellPATH: false,
            useLaunchServices: false
        )
        let inventory = detector.scanSync()
        XCTAssertTrue(inventory.isInstalled("windsurf"))
        XCTAssertTrue(inventory.isInstalled("jetbrains-ai"))
    }

    // MARK: - Windsurf Local SQLite Reader

    func testWindsurfReaderParsesWALSQLiteCreditsAndWindows() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-windsurf-wal")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appending(component: "state.vscdb")
        let payload = """
        {
          "planName": "Pro",
          "email": "dev@example.com",
          "dailyRemainingPercent": 72,
          "dailyResetAt": "2026-04-20T18:00:00Z",
          "weeklyRemainingPercent": 85,
          "weeklyResetAt": "2026-04-27T00:00:00Z",
          "promptCreditsLeft": 320,
          "promptCreditsTotal": 500,
          "flowActionCreditsLeft": 1100,
          "flowActionCreditsTotal": 1500
        }
        """
        try writeItemTableSQLite(
            at: dbURL,
            rows: [("codeium.windsurf.quotaState", payload)],
            enableWAL: true
        )

        let now = Date(timeIntervalSince1970: 1_776_693_600)
        let outcome = WindsurfLocalQuotaReader.readQuota(at: dbURL, now: now)
        let snapshot = try outcome.get()

        XCTAssertEqual(snapshot.quota.canonicalKey, "windsurf")
        XCTAssertEqual(snapshot.quota.plan, "Pro")
        XCTAssertEqual(snapshot.quota.sessionRemainingPercent, 72)
        XCTAssertEqual(snapshot.quota.weeklyRemainingPercent, 85)
        XCTAssertEqual(snapshot.quota.metrics.map(\.label), ["Daily", "Weekly", "Messages", "Flow Actions"])
        XCTAssertNotNil(snapshot.quota.metrics.first?.resetsAt)
        XCTAssertEqual(snapshot.metadata.sourcePath, dbURL.path(percentEncoded: false))
        XCTAssertNil(snapshot.metadata.error)
    }

    func testWindsurfReaderDetectsEncryptedStateWithoutKeychain() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-windsurf-enc")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appending(component: "state.vscdb")
        try writeItemTableSQLite(
            at: dbURL,
            rows: [("codeium.windsurf.quotaState", "v10\u{0001}\u{0002}ciphertext")],
            enableWAL: false
        )

        let outcome = WindsurfLocalQuotaReader.readQuota(at: dbURL)
        switch outcome {
        case .success:
            XCTFail("Expected encryptedState error")
        case let .failure(error):
            XCTAssertEqual(error, .encryptedState)
        }
    }

    func testWindsurfReaderHandlesMissingAndMalformedFiles() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-windsurf-err")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingURL = tempDir.appending(component: "missing.vscdb")
        if case let .failure(error) = WindsurfLocalQuotaReader.readQuota(at: missingURL) {
            XCTAssertEqual(error, .missingLocalState)
        } else {
            XCTFail("Expected missingLocalState error")
        }

        let corruptURL = tempDir.appending(component: "corrupt.vscdb")
        try Data("not-a-sqlite-file".utf8).write(to: corruptURL)
        if case let .failure(error) = WindsurfLocalQuotaReader.readQuota(at: corruptURL) {
            XCTAssertEqual(error, .malformedData)
        } else {
            XCTFail("Expected malformedData error")
        }
    }

    // MARK: - JetBrains AI XML & Log Reader

    func testJetBrainsReaderSelectsNewestIDEAndParsesMonthlyAndTopUpCredits() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-jb-multi")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let jetBrainsRoot = tempDir.appending(component: "JetBrains", directoryHint: .isDirectory)
        let olderOptions = jetBrainsRoot.appending(path: "PyCharm2025.3/options")
        let newerOptions = jetBrainsRoot.appending(path: "IntelliJIdea2026.1/options")
        try FileManager.default.createDirectory(at: olderOptions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newerOptions, withIntermediateDirectories: true)

        let olderJSON = #"{&quot;type&quot;:&quot;Free&quot;,&quot;current&quot;:2.0,"#
            + #"&quot;maximum&quot;:10.0,&quot;until&quot;:&quot;2026-04-30T00:00:00Z&quot;}"#
        let olderXML = """
        <application>
          <component name="AIAssistantQuotaManager2">
            <option name="quotaInfo" value="\(olderJSON)" />
          </component>
        </application>
        """
        let newerJSON = #"{&quot;type&quot;:&quot;Pro&quot;,&quot;current&quot;:6.6,"#
            + #"&quot;maximum&quot;:25.0,&quot;until&quot;:&quot;2026-05-01T00:00:00Z&quot;,"#
            + #"&quot;tariffQuota&quot;:{&quot;available&quot;:18.4,&quot;maximum&quot;:25.0},"#
            + #"&quot;topUpQuota&quot;:{&quot;available&quot;:5.0}}"#
        let newerXML = """
        <application>
          <component name="AIAssistantQuotaManager2">
            <option name="quotaInfo" value="\(newerJSON)" />
            <option name="nextRefill" value="{&quot;next&quot;:&quot;2026-05-01T00:00:00Z&quot;}" />
          </component>
        </application>
        """
        let olderFile = olderOptions.appending(component: "AIAssistantQuotaManager2.xml")
        let newerFile = newerOptions.appending(component: "AIAssistantQuotaManager2.xml")
        try Data(olderXML.utf8).write(to: olderFile)
        try Data(newerXML.utf8).write(to: newerFile)

        let oldDate = Date(timeIntervalSince1970: 1_776_000_000)
        let newDate = Date(timeIntervalSince1970: 1_776_700_000)
        try FileManager.default.setAttributes(
            [.modificationDate: oldDate],
            ofItemAtPath: olderFile.path(percentEncoded: false)
        )
        try FileManager.default.setAttributes(
            [.modificationDate: newDate],
            ofItemAtPath: newerFile.path(percentEncoded: false)
        )

        let outcome = JetBrainsAIQuotaReader.readQuota(
            configRoots: [jetBrainsRoot],
            logRoots: [],
            now: newDate
        )
        let snapshot = try outcome.get()

        XCTAssertEqual(snapshot.quota.canonicalKey, "jetbrains-ai")
        XCTAssertEqual(snapshot.quota.plan, "Pro")
        XCTAssertEqual(snapshot.metadata.detectedIDE, "IntelliJ IDEA 2026.1")
        XCTAssertEqual(snapshot.quota.metrics.first?.label, "Monthly")
        XCTAssertEqual(snapshot.quota.metrics.first?.remainingLabel, "18.4 / 25 credits left")
        XCTAssertEqual(snapshot.quota.metrics.last?.label, "Top-up")
        XCTAssertEqual(snapshot.quota.metrics.last?.remainingLabel, "5 credits")
    }

    func testJetBrainsReaderAppliesFresherIdeaLogTailUpdate() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-jb-log")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configRoot = tempDir.appending(component: "Config", directoryHint: .isDirectory)
        let logRoot = tempDir.appending(component: "Logs", directoryHint: .isDirectory)
        let optionsDir = configRoot.appending(path: "WebStorm2026.1/options")
        let ideLogDir = logRoot.appending(component: "WebStorm2026.1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: optionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ideLogDir, withIntermediateDirectories: true)

        let xmlJSON = #"{&quot;type&quot;:&quot;Pro&quot;,&quot;current&quot;:5.0,"#
            + #"&quot;maximum&quot;:25.0,&quot;until&quot;:&quot;2026-05-01T00:00:00Z&quot;}"#
        let xml = """
        <application>
          <component name="AIAssistantQuotaManager2">
            <option name="quotaInfo" value="\(xmlJSON)" />
          </component>
        </application>
        """
        let xmlFile = optionsDir.appending(component: "AIAssistantQuotaManager2.xml")
        let logFile = ideLogDir.appending(component: "idea.log")
        try Data(xml.utf8).write(to: xmlFile)
        let logLine = "2026-04-20 12:00:00,000 INFO - AIAssistantQuotaManager2"
            + " - quota updated current=10.0 maximum=25.0\n"
        try Data(logLine.utf8).write(to: logFile)

        let xmlDate = Date(timeIntervalSince1970: 1_776_600_000)
        let logDate = Date(timeIntervalSince1970: 1_776_700_000)
        try FileManager.default.setAttributes(
            [.modificationDate: xmlDate],
            ofItemAtPath: xmlFile.path(percentEncoded: false)
        )
        try FileManager.default.setAttributes(
            [.modificationDate: logDate],
            ofItemAtPath: logFile.path(percentEncoded: false)
        )

        let snapshot = try JetBrainsAIQuotaReader.readQuota(
            configRoots: [configRoot],
            logRoots: [logRoot],
            now: logDate
        ).get()

        XCTAssertEqual(snapshot.metadata.detectedIDE, "WebStorm 2026.1")
        XCTAssertEqual(snapshot.quota.metrics.first?.remainingLabel, "15 / 25 credits left")
        XCTAssertEqual(snapshot.quota.sessionRemainingPercent, 60)
    }

    func testTokscaleServicePollsAndProbesLocalIDEQuotasWithoutNetwork() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-service-local-ide")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appending(component: "state.vscdb")
        try writeItemTableSQLite(
            at: dbURL,
            rows: [(
                "codeium.windsurf.quotaState",
                #"{"planName":"Pro","dailyRemainingPercent":65,"weeklyRemainingPercent":80}"#
            )],
            enableWAL: false
        )

        let service = TokscaleService(
            keychain: FakeAPIKeyStore(),
            localConfigURL: tempDir.appending(component: "missing.json"),
            extensionsDirectoryURL: tempDir.appending(component: "extensions", directoryHint: .isDirectory),
            windsurfStateDBURL: dbURL,
            jetBrainsConfigRoots: [],
            jetBrainsLogRoots: [],
            useProductionLocalFallbacks: false
        )

        let polled = service.pollLocalIDEQuotas()
        XCTAssertEqual(polled.map(\.canonicalKey), ["windsurf"])

        let expectation = expectation(description: "local IDE probe completes")
        service.testProviderConnection(forProvider: "windsurf") { result in
            switch result {
            case let .success(probe):
                XCTAssertEqual(probe.status, .connectedWithQuota)
                XCTAssertEqual(probe.quotas.first?.canonicalKey, "windsurf")
            case let .failure(error):
                XCTFail("Unexpected error: \(error)")
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3.0)
    }

    // MARK: - Helpers

    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(component: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeItemTableSQLite(
        at url: URL,
        rows: [(String, String)],
        enableWAL: Bool
    ) throws {
        var database: OpaquePointer?
        let openResult = sqlite3_open(url.path(percentEncoded: false), &database)
        guard openResult == SQLITE_OK, let database else {
            throw NSError(domain: "LocalIDEQuotaReaderTests", code: Int(openResult))
        }
        defer { sqlite3_close(database) }

        if enableWAL {
            sqlite3_exec(database, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        }
        sqlite3_exec(database, "CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);", nil, nil, nil)

        for (key, value) in rows {
            var stmt: OpaquePointer?
            sqlite3_prepare_v2(database, "INSERT INTO ItemTable (key, value) VALUES (?, ?);", -1, &stmt, nil)
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, key, -1, transient)
            sqlite3_bind_text(stmt, 2, value, -1, transient)
            sqlite3_step(stmt)
        }
    }
}
