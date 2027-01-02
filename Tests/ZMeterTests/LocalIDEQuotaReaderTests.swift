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
            let matches = ProviderCatalog.allEntries.filter {
                ProviderCatalog.matches($0, query: query, chinese: false)
            }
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
            let matches = ProviderCatalog.allEntries.filter {
                ProviderCatalog.matches($0, query: query, chinese: false)
            }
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
        guard case let .quota(quota, metadata) = outcome else {
            return XCTFail("Expected Windsurf quota result, got \(outcome)")
        }

        XCTAssertEqual(quota.canonicalKey, "windsurf")
        XCTAssertEqual(quota.plan, "Pro")
        XCTAssertEqual(quota.sessionRemainingPercent, 72)
        XCTAssertEqual(quota.weeklyRemainingPercent, 85)
        XCTAssertEqual(quota.metrics.map(\.label), ["Daily", "Weekly", "Messages", "Flow Actions"])
        XCTAssertNotNil(quota.metrics.first?.resetsAt)
        XCTAssertEqual(metadata.sourcePath, dbURL.standardizedFileURL.path(percentEncoded: false))
        XCTAssertNil(metadata.error)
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
        guard case let .encrypted(metadata) = outcome else {
            return XCTFail("Expected encrypted result, got \(outcome)")
        }
        XCTAssertEqual(metadata.state, .encrypted)
        XCTAssertEqual(metadata.error, .encrypted(providerKey: "windsurf"))
    }

    func testWindsurfReaderHandlesMissingAndMalformedFiles() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-windsurf-err")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingURL = tempDir.appending(component: "missing.vscdb")
        if case let .missing(metadata) = WindsurfLocalQuotaReader.readQuota(at: missingURL) {
            XCTAssertEqual(metadata.state, .missing)
            XCTAssertEqual(metadata.error, .missing(providerKey: "windsurf"))
        } else {
            XCTFail("Expected missing result")
        }

        let corruptURL = tempDir.appending(component: "corrupt.vscdb")
        try Data("not-a-sqlite-file".utf8).write(to: corruptURL)
        if case let .unreadable(metadata) = WindsurfLocalQuotaReader.readQuota(at: corruptURL) {
            XCTAssertNotNil(metadata.error)
        } else {
            XCTFail("Expected unreadable result")
        }
    }

    // MARK: - Helpers

    func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(component: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func writeItemTableSQLite(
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
