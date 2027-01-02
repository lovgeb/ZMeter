import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension LocalIDEQuotaReaderTests {
    // MARK: - JetBrains AI XML & Log Reader

    func testJetBrainsReaderSelectsNewestIDEAndParsesMonthlyAndTopUpCredits() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-jb-multi")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let jetBrainsRoot = tempDir.appending(component: "JetBrains", directoryHint: .isDirectory)
        let oldDate = Date(timeIntervalSince1970: 1_776_000_000)
        let newDate = Date(timeIntervalSince1970: 1_776_700_000)

        let olderJSON = #"{&quot;type&quot;:&quot;Free&quot;,&quot;current&quot;:2.0,"#
            + #"&quot;maximum&quot;:10.0,&quot;until&quot;:&quot;2026-04-30T00:00:00Z&quot;}"#
        try writeJetBrainsQuotaXML(
            in: jetBrainsRoot.appending(path: "PyCharm2025.3/options"),
            quotaJSON: olderJSON,
            nextRefillJSON: nil,
            modifiedAt: oldDate
        )

        let newerJSON = #"{&quot;type&quot;:&quot;Pro&quot;,&quot;current&quot;:6.6,"#
            + #"&quot;maximum&quot;:25.0,&quot;until&quot;:&quot;2026-05-01T00:00:00Z&quot;,"#
            + #"&quot;tariffQuota&quot;:{&quot;available&quot;:18.4,&quot;maximum&quot;:25.0},"#
            + #"&quot;topUpQuota&quot;:{&quot;available&quot;:5.0}}"#
        try writeJetBrainsQuotaXML(
            in: jetBrainsRoot.appending(path: "IntelliJIdea2026.1/options"),
            quotaJSON: newerJSON,
            nextRefillJSON: #"{&quot;next&quot;:&quot;2026-05-01T00:00:00Z&quot;}"#,
            modifiedAt: newDate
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
        let ideLogDir = logRoot.appending(component: "WebStorm2026.1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: ideLogDir, withIntermediateDirectories: true)

        let xmlDate = Date(timeIntervalSince1970: 1_776_600_000)
        let logDate = Date(timeIntervalSince1970: 1_776_700_000)
        let xmlJSON = #"{&quot;type&quot;:&quot;Pro&quot;,&quot;current&quot;:5.0,"#
            + #"&quot;maximum&quot;:25.0,&quot;until&quot;:&quot;2026-05-01T00:00:00Z&quot;}"#
        try writeJetBrainsQuotaXML(
            in: configRoot.appending(path: "WebStorm2026.1/options"),
            quotaJSON: xmlJSON,
            nextRefillJSON: nil,
            modifiedAt: xmlDate
        )

        let logFile = ideLogDir.appending(component: "idea.log")
        let logLine = "2026-04-20 12:00:00,000 INFO - AIAssistantQuotaManager2"
            + " - quota updated current=10.0 maximum=25.0\n"
        try Data(logLine.utf8).write(to: logFile)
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

    private func writeJetBrainsQuotaXML(
        in optionsDir: URL,
        quotaJSON: String,
        nextRefillJSON: String?,
        modifiedAt: Date
    ) throws {
        try FileManager.default.createDirectory(at: optionsDir, withIntermediateDirectories: true)
        let refillLine = nextRefillJSON.map { "    <option name=\"nextRefill\" value=\"\($0)\" />\n" } ?? ""
        let xml = """
        <application>
          <component name="AIAssistantQuotaManager2">
            <option name="quotaInfo" value="\(quotaJSON)" />
        \(refillLine)  </component>
        </application>
        """
        let fileURL = optionsDir.appending(component: "AIAssistantQuotaManager2.xml")
        try Data(xml.utf8).write(to: fileURL)
        try FileManager.default.setAttributes(
            [.modificationDate: modifiedAt],
            ofItemAtPath: fileURL.path(percentEncoded: false)
        )
    }
}
