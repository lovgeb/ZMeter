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
        guard case let .quota(quota, metadata) = outcome else {
            return XCTFail("Expected JetBrains quota result, got \(outcome)")
        }

        XCTAssertEqual(quota.canonicalKey, "jetbrains-ai")
        XCTAssertEqual(quota.plan, "Pro")
        XCTAssertEqual(metadata.detectedIDE, "IntelliJ IDEA 2026.1")
        XCTAssertEqual(quota.metrics.first?.label, "Monthly")
        XCTAssertEqual(quota.metrics.first?.remainingLabel, "18.4 / 25 credits left")
        XCTAssertEqual(quota.metrics.last?.label, "Top-up")
        XCTAssertEqual(quota.metrics.last?.remainingLabel, "5 credits")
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

        let outcome = JetBrainsAIQuotaReader.readQuota(
            configRoots: [configRoot],
            logRoots: [logRoot],
            now: logDate
        )
        guard case let .quota(quota, metadata) = outcome else {
            return XCTFail("Expected JetBrains quota result, got \(outcome)")
        }

        XCTAssertEqual(metadata.detectedIDE, "WebStorm 2026.1")
        XCTAssertEqual(quota.metrics.first?.remainingLabel, "15 / 25 credits left")
        XCTAssertEqual(quota.sessionRemainingPercent, 60)
    }

    func testJetBrainsReaderRejectsSymlinkedQuotaXMLAndDirectories() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-jb-symlink-xml")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetDir = tempDir.appending(component: "target", directoryHint: .isDirectory)
        let xmlDate = Date(timeIntervalSince1970: 1_776_700_000)
        let xmlJSON = #"{&quot;type&quot;:&quot;Pro&quot;,&quot;current&quot;:4.0,"#
            + #"&quot;maximum&quot;:20.0,&quot;until&quot;:&quot;2026-05-01T00:00:00Z&quot;}"#
        try writeJetBrainsQuotaXML(
            in: targetDir,
            quotaJSON: xmlJSON,
            nextRefillJSON: nil,
            modifiedAt: xmlDate
        )
        let realXML = targetDir.appending(component: "AIAssistantQuotaManager2.xml")

        let configRoot = tempDir.appending(component: "JetBrains", directoryHint: .isDirectory)
        let fileLinkOptions = configRoot.appending(path: "IntelliJIdea2026.1/options")
        try FileManager.default.createDirectory(at: fileLinkOptions, withIntermediateDirectories: true)
        let xmlSymlink = fileLinkOptions.appending(component: "AIAssistantQuotaManager2.xml")
        try FileManager.default.createSymbolicLink(at: xmlSymlink, withDestinationURL: realXML)

        let dirLinkIDE = configRoot.appending(component: "PyCharm2026.1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dirLinkIDE, withIntermediateDirectories: true)
        let optionsSymlink = dirLinkIDE.appending(component: "options", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: optionsSymlink, withDestinationURL: targetDir)

        let outcome = JetBrainsAIQuotaReader.readQuota(
            configRoots: [configRoot],
            logRoots: [],
            now: xmlDate
        )
        guard case .missing = outcome else {
            return XCTFail("Expected symlinked XML and options dir to be rejected, got \(outcome)")
        }
        XCTAssertThrowsError(try JetBrainsAIQuotaReader.parseQuotaXML(at: xmlSymlink))
    }

    func testJetBrainsReaderRejectsSymlinkedIdeaLog() throws {
        let tempDir = try makeTempDir(prefix: "zmeter-jb-symlink-log")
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

        let realLog = tempDir.appending(component: "external-idea.log")
        let logLine = "2026-04-20 12:00:00,000 INFO - AIAssistantQuotaManager2"
            + " - quota updated current=15.0 maximum=25.0\n"
        try Data(logLine.utf8).write(to: realLog)

        let symlinkLog = ideLogDir.appending(component: "idea.log")
        try FileManager.default.createSymbolicLink(at: symlinkLog, withDestinationURL: realLog)

        XCTAssertNil(JetBrainsAIQuotaReader.readBoundedTail(at: symlinkLog, maxBytes: 4096))

        let outcome = JetBrainsAIQuotaReader.readQuota(
            configRoots: [configRoot],
            logRoots: [logRoot],
            now: logDate
        )
        guard case let .quota(quota, _) = outcome else {
            return XCTFail("Expected JetBrains quota result, got \(outcome)")
        }
        XCTAssertEqual(quota.metrics.first?.remainingLabel, "20 / 25 credits left")
        XCTAssertEqual(quota.sessionRemainingPercent, 80)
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
            keychain: InMemoryProfileKeyStore(),
            localConfigURL: tempDir.appending(component: "missing.json"),
            windsurfStateDBURL: dbURL,
            jetBrainsConfigRoots: [],
            jetBrainsLogRoots: [],
            extensionsDirectoryURL: tempDir.appending(component: "extensions", directoryHint: .isDirectory)
        )

        let polled = service.pollLocalIDEQuotas()
        XCTAssertEqual(polled.map(\.provider), ["windsurf"])
        let polledQuotas = try polled.first?.result.get()
        XCTAssertEqual(polledQuotas?.map(\.canonicalKey), ["windsurf"])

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
