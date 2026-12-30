import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class LocalRuntimeCollectorTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    func testProviderCatalogAndNormalizationIncludeLocalRuntimes() {
        let keys = Set(ProviderCatalog.allEntries.map(\.key))
        XCTAssertTrue(keys.contains("ollama"))
        XCTAssertTrue(keys.contains("lmstudio"))
        XCTAssertTrue(keys.contains("omlx"))

        XCTAssertEqual(ProviderCatalog.normalizeProviderKey("ollama_launch"), "ollama")
        XCTAssertEqual(ProviderCatalog.normalizeProviderKey("LM-Studio"), "lmstudio")
        XCTAssertEqual(ProviderCatalog.normalizeProviderKey("lm_studio"), "lmstudio")
        XCTAssertEqual(ProviderCatalog.normalizeProviderKey("lms"), "lmstudio")
        XCTAssertEqual(ProviderCatalog.normalizeProviderKey("o-mlx"), "omlx")

        XCTAssertEqual(ProviderCatalog.displayName(for: "ollama", chinese: false), "Ollama")
        XCTAssertEqual(ProviderCatalog.displayName(for: "lmstudio", chinese: false), "LM Studio")
        XCTAssertEqual(ProviderCatalog.displayName(for: "omlx", chinese: false), "oMLX")

        if let ollama = ProviderCatalog.entry(for: "ollama") {
            XCTAssertTrue(ProviderCatalog.matches(ollama, query: "llama", chinese: false))
        } else {
            XCTFail("Expected ollama entry in ProviderCatalog")
        }
        if let lmstudio = ProviderCatalog.entry(for: "lmstudio") {
            XCTAssertTrue(ProviderCatalog.matches(lmstudio, query: "lm studio", chinese: false))
            XCTAssertTrue(ProviderCatalog.matches(lmstudio, query: "lms", chinese: false))
        } else {
            XCTFail("Expected lmstudio entry in ProviderCatalog")
        }
        if let omlx = ProviderCatalog.entry(for: "omlx") {
            XCTAssertTrue(ProviderCatalog.matches(omlx, query: "apple silicon", chinese: false))
        } else {
            XCTFail("Expected omlx entry in ProviderCatalog")
        }
    }

    func testInstalledAgentDetectorSpecsIncludeLocalRuntimes() {
        let ollamaSpec = InstalledAgentDetector.knownSpecs["ollama"]
        XCTAssertNotNil(ollamaSpec)
        XCTAssertTrue(ollamaSpec?.cliBinaries.contains("ollama") == true)
        XCTAssertTrue(ollamaSpec?.bundleIDs.contains("com.electron.ollama") == true)

        let lmStudioSpec = InstalledAgentDetector.knownSpecs["lmstudio"]
        XCTAssertNotNil(lmStudioSpec)
        XCTAssertTrue(lmStudioSpec?.cliBinaries.contains("lms") == true)
        XCTAssertTrue(lmStudioSpec?.bundleIDs.contains("ai.elementlabs.lmstudio") == true)

        let omlxSpec = InstalledAgentDetector.knownSpecs["omlx"]
        XCTAssertNotNil(omlxSpec)
        XCTAssertTrue(omlxSpec?.cliBinaries.contains("omlx") == true)
        XCTAssertTrue(omlxSpec?.appNames.contains("omlx") == true)
    }

    func testLoopbackURLGuardRejectsNonLoopbackHosts() throws {
        XCTAssertTrue(try LocalRuntimeCollector.isLoopbackURL(XCTUnwrap(URL(string: "http://127.0.0.1:11434/api/ps"))))
        XCTAssertTrue(try LocalRuntimeCollector
            .isLoopbackURL(XCTUnwrap(URL(string: "http://localhost:1234/v1/models"))))
        XCTAssertFalse(
            try LocalRuntimeCollector.isLoopbackURL(XCTUnwrap(URL(string: "https://127.0.0.1:11434/api/ps")))
        )
        XCTAssertFalse(
            try LocalRuntimeCollector.isLoopbackURL(XCTUnwrap(URL(string: "http://192.168.1.5:11434/api/ps")))
        )
        XCTAssertFalse(
            try LocalRuntimeCollector.isLoopbackURL(XCTUnwrap(URL(string: "https://api.openai.com/v1/models")))
        )
    }

    func testUninstalledRuntimesIssueZeroHTTPRequests() async {
        let probeCounter = ProbeCounter()
        let collector = LocalRuntimeCollector(
            transport: { url, _ in
                probeCounter.record(url)
                return nil
            },
            now: { self.fixedNow }
        )

        let targets = LocalRuntimeKind.allCases.map {
            LocalRuntimeTarget(kind: $0, isMonitored: false)
        }
        let snapshots = await collector.poll(targets: targets)

        XCTAssertTrue(snapshots.isEmpty)
        XCTAssertEqual(probeCounter.recordedURLs.count, 0)
    }

    func testOllamaLMStudioAndOMLXCollectionWithBoundedLogs() async throws {
        let fixtures = try Self.makeTempLogFixtures(for: fixedNow)
        defer { try? FileManager.default.removeItem(at: fixtures.tempDir) }

        let collector = LocalRuntimeCollector(
            transport: { url, _ in Self.mockResponse(for: url) },
            lmStudioLogsDirectory: fixtures.lmLogsDir,
            omlxLogFile: fixtures.omlxLogFile,
            now: { self.fixedNow },
            calendar: fixtures.calendar
        )

        let targets = [
            LocalRuntimeTarget(kind: .ollama, port: 11434, isMonitored: true),
            LocalRuntimeTarget(kind: .lmstudio, port: 1234, isMonitored: true),
            LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)
        ]
        let snapshots = await collector.poll(targets: targets)
        XCTAssertEqual(snapshots.count, 3)

        let ollama = snapshots.first { $0.kind == .ollama }
        XCTAssertEqual(ollama?.isRunning, true)
        XCTAssertEqual(ollama?.loadedModels.first?.name, "qwen3:8b")
        XCTAssertEqual(ollama?.loadedModels.first?.vramBytes, 5_368_709_120)
        XCTAssertEqual(ollama?.loadedModels.first?.contextLength, 32768)
        XCTAssertEqual(ollama?.availableModelCount, 2)

        let lmstudio = snapshots.first { $0.kind == .lmstudio }
        XCTAssertEqual(lmstudio?.isRunning, true)
        XCTAssertEqual(lmstudio?.loadedModels.map(\.name), ["llama-3.3-70b"])
        XCTAssertEqual(lmstudio?.loadedModels.first?.contextLength, 16384)
        XCTAssertEqual(lmstudio?.availableModelCount, 2)
        XCTAssertEqual(lmstudio?.dailyTokens, 1000)

        let omlx = snapshots.first { $0.kind == .omlx }
        XCTAssertEqual(omlx?.isRunning, true)
        XCTAssertEqual(omlx?.loadedModels.map(\.name), ["mlx-community/Qwen2.5-Coder-32B"])
        XCTAssertEqual(omlx?.dailyTokens, 1250)
    }

    func testStoppedRuntimeClearsStaleModelsAndBacksOff() async {
        let state = MutableClockAndServer(now: fixedNow, serverOnline: true)
        let collector = LocalRuntimeCollector(
            transport: { url, _ in
                state.recordProbe(url)
                guard state.isOnline else { return nil }
                return Self.mockResponse(for: url)
            },
            now: { state.currentNow }
        )

        let targets = [LocalRuntimeTarget(kind: .ollama, port: 11434, isMonitored: true)]

        let running = await collector.poll(targets: targets)
        XCTAssertEqual(running.first?.isRunning, true)
        XCTAssertEqual(running.first?.loadedModels.count, 1)

        // Server stops -> stale loaded models clear immediately on next poll.
        state.setOnline(false)
        state.advance(by: 10)
        let stopped = await collector.poll(targets: targets)
        XCTAssertEqual(stopped.first?.isRunning, false)
        XCTAssertEqual(stopped.first?.loadedModels.isEmpty, true)
        let probesAfterStop = state.probeCount

        // Within the 30s backoff window -> zero additional HTTP probes.
        state.advance(by: 15)
        let backedOff = await collector.poll(targets: targets)
        XCTAssertEqual(backedOff.first?.isRunning, false)
        XCTAssertEqual(state.probeCount, probesAfterStop)

        // After backoff expires and server restarts -> recovers cleanly.
        state.setOnline(true)
        state.advance(by: 20)
        let recovered = await collector.poll(targets: targets)
        XCTAssertEqual(recovered.first?.isRunning, true)
        XCTAssertEqual(recovered.first?.loadedModels.count, 1)
    }

    func testLiveAgentResolverAndLocalAPIIncludeLocalRuntimes() throws {
        let ollamaSnapshot = LocalRuntimeSnapshot(
            kind: .ollama,
            port: 11434,
            isRunning: true,
            loadedModels: [
                LocalRuntimeModel(
                    name: "qwen3:8b",
                    memoryBytes: 5_368_709_120,
                    vramBytes: 5_368_709_120,
                    contextLength: 32768
                )
            ],
            availableModelCount: 3,
            dailyTokens: 4500,
            lastPolledAt: fixedNow
        )

        let resolution = LiveAgentResolver.resolve(
            snapshot: nil,
            currentHourByClient: [:],
            readers: LiveAgentResolver.ReaderSummaries(localRuntimes: [ollamaSnapshot]),
            now: fixedNow
        )
        XCTAssertTrue(resolution.hasActiveAgents)
        XCTAssertEqual(resolution.liveAgents.map(\.id), ["ollama"])
        XCTAssertEqual(resolution.liveAgents.first?.models, ["qwen3:8b"])
        XCTAssertEqual(resolution.liveAgents.first?.today.tokens, 4500)
        XCTAssertEqual(resolution.liveAgents.first?.today.estimatedCostUSD, 0)

        let cached = CachedSnapshot(
            generatedAt: fixedNow,
            liveAgents: resolution.liveAgents,
            localRuntimes: [ollamaSnapshot]
        )
        let state = LocalAPIStateSnapshot(cachedSnapshot: cached)
        let usage = LocalAPIRouter.buildUsagePayload(state: state, now: fixedNow)
        XCTAssertEqual(usage.localRuntimes, [ollamaSnapshot])

        let encoded = try LocalAPIRouter.encodeISO8601JSON(usage)
        let decoder = SnapshotCache.makeDecoder()
        let decoded = try decoder.decode(LocalAPIUsagePayload.self, from: encoded)
        XCTAssertEqual(decoded.localRuntimes, [ollamaSnapshot])
    }

    func testSubscriptionAttributionExcludesAllLocalRuntimes() {
        XCTAssertNil(SubscriptionAttribution.providerKey(forClient: "claude", providerId: "ollama", modelId: "qwen3"))
        XCTAssertNil(SubscriptionAttribution.providerKey(forClient: "codex", providerId: "lmstudio", modelId: "llama"))
        XCTAssertNil(SubscriptionAttribution.providerKey(forClient: "codex", providerId: "lm-studio", modelId: "llama"))
        XCTAssertNil(SubscriptionAttribution.providerKey(forClient: "codex", providerId: "omlx", modelId: "qwen"))
        XCTAssertNil(SubscriptionAttribution.providerKey(forClient: "ollama", providerId: "", modelId: "qwen3"))
        XCTAssertNil(SubscriptionAttribution.providerKey(forClient: "lmstudio", providerId: "", modelId: "llama"))
        XCTAssertNil(SubscriptionAttribution.providerKey(forClient: "omlx", providerId: "", modelId: "qwen"))
    }

    func testLocalRuntimeSettingsSanitizationAndFormatting() throws {
        var settings = QuotaDisplaySettings.default
        settings.localRuntimeSettings.setEnabled(true, for: .ollama)
        XCTAssertTrue(settings.localRuntimeSettings.setPort(11435, for: .ollama))
        XCTAssertFalse(settings.localRuntimeSettings.setPort(80, for: .lmstudio))
        XCTAssertEqual(settings.localRuntimeSettings.port(for: .ollama), 11435)
        XCTAssertEqual(settings.localRuntimeSettings.port(for: .lmstudio), 1234)

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: data)
        XCTAssertEqual(decoded.localRuntimeSettings, settings.localRuntimeSettings)

        XCTAssertEqual(Fmt.memoryBytes(5_368_709_120), "5.0 GB")
        XCTAssertEqual(Fmt.memoryBytes(536_870_912), "512 MB")
        XCTAssertEqual(Fmt.contextTokens(32768), "32K")
        XCTAssertEqual(Fmt.contextTokens(1_000_000), "1M")
    }
}

private struct TempLogFixtures {
    let tempDir: URL
    let lmLogsDir: URL
    let omlxLogFile: URL
    let calendar: Calendar
}

private extension LocalRuntimeCollectorTests {
    private static func makeTempLogFixtures(for now: Date) throws -> TempLogFixtures {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-local-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: now, calendar: calendar)

        let lmLogsDir = tempDir.appending(component: "lmstudio-logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)
        let lmLogFile = lmLogsDir.appending(component: "\(dayKey).1.log", directoryHint: .notDirectory)
        let lmLogText = """
        [2020-01-01 09:00:00] {"usage":{"prompt_tokens":999,"completion_tokens":1}}
        [\(dayKey) 10:15:00] {"usage":{"prompt_tokens":420,"completion_tokens":180,"total_tokens":600}}
        [\(dayKey) 11:20:00] prompt_n=250 predicted_n=150
        """
        try Data(lmLogText.utf8).write(to: lmLogFile)

        let omlxLogFile = tempDir.appending(component: "omlx-server.log", directoryHint: .notDirectory)
        let omlxLogText = """
        2020-01-01 08:00:00 INFO request total_tokens=5000
        \(dayKey) 12:00:00 INFO request prompt_tokens=300 completion_tokens=200
        \(dayKey) 12:05:00 INFO request total_tokens=750
        """
        try Data(omlxLogText.utf8).write(to: omlxLogFile)

        return TempLogFixtures(
            tempDir: tempDir,
            lmLogsDir: lmLogsDir,
            omlxLogFile: omlxLogFile,
            calendar: calendar
        )
    }

    static func mockResponse(for url: URL) -> (Data, Int)? {
        switch (url.port, url.path(percentEncoded: false)) {
        case (11434, "/api/ps"):
            let json = """
            {"models":[{"name":"qwen3:8b","size":5368709120,"size_vram":5368709120,"context_length":32768}]}
            """
            return (Data(json.utf8), 200)
        case (11434, "/api/tags"):
            let json = #"{"models":[{"name":"qwen3:8b"},{"name":"llama3.2:3b"}]}"#
            return (Data(json.utf8), 200)
        case (1234, "/api/v0/models"):
            let json = """
            {"data":[
              {"id":"llama-3.3-70b","state":"loaded","loaded_context_length":16384,"size_bytes":4294967296},
              {"id":"phi-4","state":"not-loaded","max_context_length":16384}
            ]}
            """
            return (Data(json.utf8), 200)
        case (8000, "/status"):
            let json = """
            {"models":[{"id":"mlx-community/Qwen2.5-Coder-32B","loaded":true,"memory_mb":18432,"context_length":65536}]}
            """
            return (Data(json.utf8), 200)
        default:
            return nil
        }
    }
}

private final class ProbeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    var recordedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }

    func record(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }
}

private final class MutableClockAndServer: @unchecked Sendable {
    private let lock = NSLock()
    private var now: Date
    private var online: Bool
    private var probes = 0

    init(now: Date, serverOnline: Bool) {
        self.now = now
        online = serverOnline
    }

    var currentNow: Date {
        lock.lock()
        defer { lock.unlock() }
        return now
    }

    var isOnline: Bool {
        lock.lock()
        defer { lock.unlock() }
        return online
    }

    var probeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return probes
    }

    func setOnline(_ value: Bool) {
        lock.lock()
        online = value
        lock.unlock()
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        now = now.addingTimeInterval(seconds)
        lock.unlock()
    }

    func recordProbe(_: URL) {
        lock.lock()
        probes += 1
        lock.unlock()
    }
}
