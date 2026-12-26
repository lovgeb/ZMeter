import Darwin
import Foundation
import IOKit.pwr_mgt
import UserNotifications
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

private final class HookTestPowerManager: PowerAssertionManaging {
    private var nextID: IOPMAssertionID = 500
    private(set) var activeIDs: [IOPMAssertionID] = []

    func createAssertion(kind _: KeepAwakeAssertionKind, reason _: String) -> IOPMAssertionID? {
        let id = nextID
        nextID += 1
        activeIDs.append(id)
        return id
    }

    func releaseAssertion(_ assertionID: IOPMAssertionID) {
        activeIDs.removeAll { $0 == assertionID }
    }
}

private final class RecordedCommandsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [(executable: String, arguments: [String])] = []

    func record(executable: String, arguments: [String]) {
        lock.withLock { commands.append((executable, arguments)) }
    }

    func snapshot() -> [(executable: String, arguments: [String])] {
        lock.withLock { commands }
    }
}

private final class RecordedStringsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.withLock { values.append(value) }
    }

    func snapshot() -> [String] {
        lock.withLock { values }
    }
}

final class ClaudeCodeHooksIntegrationTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterClaudeHooksInt-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    @MainActor
    func testNotificationManagerRoutesSessionClicksSeparatelyFromQuotaClicks() throws {
        var enqueuedRequests: [UNNotificationRequest] = []
        let manager = QuotaNotificationManager(
            initialAuthStatus: .authorized,
            isAppBundle: { true },
            enqueueRequest: { request, completion in
                enqueuedRequests.append(request)
                completion(nil)
            },
            registerSystemDelegate: { _ in }
        )

        var quotaClicks = 0
        var focusedTerminals: [TerminalContext] = []
        manager.onNotificationClick = { quotaClicks += 1 }
        manager.onSessionNotificationClick = { focusedTerminals.append($0) }

        let terminal = TerminalContext(
            termProgram: "iTerm.app",
            itermSessionID: "w0t1p0:UUID-1",
            tmux: "/tmp/tmux-501/default,1,0",
            tmuxPane: "%3",
            pid: 999
        )
        manager.deliverSessionEvent(
            ClaudeCodeSessionNotificationEvent(
                sessionID: "sess-click",
                kind: .needsInput,
                projectName: "api-server",
                summary: "Approve running database migration?",
                terminal: terminal,
                timestamp: Date()
            )
        )

        let sessionRequest = try XCTUnwrap(enqueuedRequests.first)
        XCTAssertEqual(sessionRequest.identifier, "zmeter.session.sess-click.needsInput")
        XCTAssertEqual(sessionRequest.content.title, "Claude Code needs input · api-server")
        XCTAssertTrue(sessionRequest.content.body.contains("Approve running database migration?"))
        XCTAssertTrue(sessionRequest.content.body.contains("iTerm2"))

        manager.handleNotificationUserInfo(sessionRequest.content.userInfo)
        XCTAssertEqual(focusedTerminals, [terminal])
        XCTAssertEqual(quotaClicks, 0)

        let quotaEvent = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: 10, thresholdPercent: 15, resetsAt: nil)
        )
        manager.deliver(quotaEvent)
        XCTAssertEqual(enqueuedRequests.count, 2)
        manager.handleNotificationUserInfo(enqueuedRequests[1].content.userInfo)
        XCTAssertEqual(quotaClicks, 1)
        XCTAssertEqual(focusedTerminals.count, 1)
    }

    @MainActor
    func testTerminalFocusHelperSelectsTmuxPaneAndActivatesSupportedTerminals() async {
        let commands = RecordedCommandsBox()
        let activatedBundles = RecordedStringsBox()

        let helper = TerminalFocusHelper(
            runCommand: { executable, arguments in
                commands.record(executable: executable, arguments: arguments)
                return executable.contains("tmux") || executable == "/usr/bin/osascript"
            },
            activateBundle: { bundleID in
                activatedBundles.append(bundleID)
                return true
            },
            socketValidator: { path, uid in
                path == "/tmp/tmux-\(uid)/default"
            },
            uid: 501
        )

        let itermContext = TerminalContext(
            termProgram: "iTerm.app",
            itermSessionID: "w0t0p0:SESSION-UUID",
            tmux: "/tmp/tmux-501/default,123,0",
            tmuxPane: "%3"
        )
        let focusedITerm = await helper.focus(itermContext)
        XCTAssertTrue(focusedITerm)

        let recorded = commands.snapshot()
        XCTAssertTrue(recorded
            .contains { $0.arguments == ["-S", "/tmp/tmux-501/default", "select-window", "-t", "%3"] })
        XCTAssertTrue(recorded.contains { $0.arguments == ["-S", "/tmp/tmux-501/default", "select-pane", "-t", "%3"] })
        XCTAssertTrue(recorded
            .contains { $0.executable == "/usr/bin/osascript" && $0.arguments.last == "SESSION-UUID" })

        for (termProgram, expectedBundle) in [
            ("ghostty", "com.mitchellh.ghostty"),
            ("Apple_Terminal", "com.apple.Terminal"),
            ("WarpTerminal", "dev.warp.Warp-Stable"),
            ("WezTerm", "com.github.wez.wezterm")
        ] {
            let focused = await helper.focus(TerminalContext(termProgram: termProgram))
            XCTAssertTrue(focused)
            XCTAssertTrue(activatedBundles.snapshot().contains(expectedBundle))
        }

        XCTAssertNil(TerminalFocusHelper.validatedTmuxPane("; rm -rf /"))
        XCTAssertNil(TerminalFocusHelper.validatedTmuxPane("3"))
        XCTAssertEqual(TerminalFocusHelper.validatedTmuxPane("%12"), "%12")
    }

    func testTerminalFocusHelperValidatesTmuxSocketPaths() throws {
        XCTAssertNil(
            TerminalFocusHelper.tmuxSocketPath(
                from: "/etc/passwd,1,0",
                environment: [:],
                uid: 501,
                socketValidator: { _, _ in true }
            )
        )
        XCTAssertNil(
            TerminalFocusHelper.tmuxSocketPath(
                from: "/tmp/tmux-0/default,1,0",
                environment: [:],
                uid: 501,
                socketValidator: { _, _ in true }
            )
        )
        XCTAssertNil(
            TerminalFocusHelper.tmuxSocketPath(
                from: "/tmp/tmux-501/../other/default,1,0",
                environment: [:],
                uid: 501,
                socketValidator: { _, _ in true }
            )
        )
        XCTAssertEqual(
            TerminalFocusHelper.tmuxSocketPath(
                from: "/var/folders/custom/tmux-501/default,1,0",
                environment: ["TMUX_TMPDIR": "/var/folders/custom"],
                uid: 501,
                socketValidator: { _, _ in true }
            ),
            "/var/folders/custom/tmux-501/default"
        )

        let dir = try makeTempDir()
        let regularFile = dir.appending(component: "not-a-socket", directoryHint: .notDirectory)
        try Data("x".utf8).write(to: regularFile)
        XCTAssertFalse(
            TerminalFocusHelper.isOwnedUnixSocket(
                path: regularFile.path(percentEncoded: false),
                uid: Darwin.getuid()
            )
        )
    }
}

extension ClaudeCodeHooksIntegrationTests {
    @MainActor
    func testHookServerDoesNotAutoStartWhenDisabledEvenIfHooksInstalled() throws {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.ClaudeHooksDisabled.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { _, _, _, _ in Data() }
        )
        let store = Store(
            service: service,
            defaults: defaults,
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            quotaHistoryStore: QuotaHistoryStore(
                historyURL: dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
            ),
            widgetSnapshotStore: WidgetSnapshotStore(
                fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            ),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )

        store.claudeHooksStatus = ClaudeCodeHooksStatus(
            isInstalled: true,
            installedPort: 19848,
            settingsPath: "/tmp/settings.json"
        )
        XCTAssertFalse(store.quotaSettings.claudeHooksEnabled)
        store.startClaudeCodeHookServerIfEnabled()
        XCTAssertEqual(store.claudeHookServerState, .stopped)
    }

    @MainActor
    func testHookSessionsActivateAutomaticKeepAwakeImmediately() throws {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.ClaudeHooks.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let powerManager = HookTestPowerManager()
        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { _, _, _, _ in Data() }
        )
        let store = Store(
            service: service,
            defaults: defaults,
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            quotaHistoryStore: QuotaHistoryStore(
                historyURL: dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
            ),
            widgetSnapshotStore: WidgetSnapshotStore(
                fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            ),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {},
            powerAssertionManager: powerManager
        )

        store.setKeepAwakeMode(.automatic)
        XCTAssertEqual(store.keepAwakeStatus, .inactive)

        store.handleClaudeHookPayload(
            ClaudeCodeHookPayload(sessionID: "ka-1", eventName: .userPromptSubmit, cwd: "/tmp/app")
        )
        XCTAssertEqual(store.keepAwakeStatus, .activeAutomatic(.systemSleep))
        XCTAssertEqual(powerManager.activeIDs.count, 1)

        store.handleClaudeHookPayload(ClaudeCodeHookPayload(sessionID: "ka-1", eventName: .stop))
        if case .cooldownAutomatic(.systemSleep, _) = store.keepAwakeStatus {
            // Expected cooldown transition after Stop
        } else {
            XCTFail("Expected cooldownAutomatic after Stop, got \(store.keepAwakeStatus)")
        }
    }

    func testQuotaDisplaySettingsPersistsClaudeHooksAndDecodesLegacyJSON() throws {
        let defaults = QuotaDisplaySettings.default
        XCTAssertFalse(defaults.claudeHooksEnabled)
        XCTAssertEqual(defaults.claudeHooksPort, 19848)
        XCTAssertTrue(defaults.notifyOnSessionNeedsInput)
        XCTAssertTrue(defaults.notifyOnSessionFinished)
        XCTAssertTrue(defaults.notifyOnSessionFailed)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeClaudeHooksPort(80), 19848)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeClaudeHooksPort(19999), 19999)

        let configured = QuotaDisplaySettings(
            claudeHooksEnabled: true,
            claudeHooksPort: 19900,
            notifyOnSessionNeedsInput: false,
            notifyOnSessionFinished: true,
            notifyOnSessionFailed: false
        )
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: JSONEncoder().encode(configured))
        XCTAssertTrue(decoded.claudeHooksEnabled)
        XCTAssertEqual(decoded.claudeHooksPort, 19900)
        XCTAssertFalse(decoded.notifyOnSessionNeedsInput)
        XCTAssertTrue(decoded.notifyOnSessionFinished)
        XCTAssertFalse(decoded.notifyOnSessionFailed)

        let legacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.claudeHooksEnabled)
        XCTAssertEqual(legacy.claudeHooksPort, 19848)
        XCTAssertTrue(legacy.notifyOnSessionNeedsInput)
    }
}
