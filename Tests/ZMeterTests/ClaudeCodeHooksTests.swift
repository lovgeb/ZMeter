import Foundation
import XCTest
@testable import ZMeterCore

private final class HookPayloadBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ClaudeCodeHookPayload] = []

    func append(_ payload: ClaudeCodeHookPayload) {
        lock.withLock { items.append(payload) }
    }

    func snapshot() -> [ClaudeCodeHookPayload] {
        lock.withLock { items }
    }
}

final class ClaudeCodeHooksTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterClaudeHooksTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    // MARK: - Hook Installer

    func testHookInstallerMergesAndPreservesExistingSettings() throws {
        let dir = try makeTempDir()
        let settingsURL = dir.appending(component: "settings.json", directoryHint: .notDirectory)
        let fixedDate = Date(timeIntervalSince1970: 1_740_000_000)

        let existingJSON = """
        {
          "env": { "FOO": "bar" },
          "statusLine": { "type": "command", "command": "zmeter statusline" },
          "hooks": {
            "Stop": [
              {
                "hooks": [
                  { "type": "command", "command": "curl http://127.0.0.1:19847/hook" }
                ]
              }
            ]
          }
        }
        """
        try Data(existingJSON.utf8).write(to: settingsURL)

        XCTAssertFalse(ClaudeCodeHookInstaller.status(settingsURL: settingsURL).isInstalled)

        let installed = try ClaudeCodeHookInstaller.install(port: 19848, settingsURL: settingsURL, now: fixedDate)
        XCTAssertEqual(installed.port, 19848)
        XCTAssertEqual(installed.registeredEventCount, 8)
        XCTAssertTrue(try FileManager.default.fileExists(atPath: XCTUnwrap(installed.backupPath)))

        let status = ClaudeCodeHookInstaller.status(settingsURL: settingsURL)
        XCTAssertTrue(status.isInstalled)
        XCTAssertEqual(status.installedPort, 19848)

        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        )
        XCTAssertEqual((root["env"] as? [String: String])?["FOO"], "bar")
        XCTAssertEqual((root["statusLine"] as? [String: String])?["command"], "zmeter statusline")

        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let stopEntries = try XCTUnwrap(hooks["Stop"] as? [[String: Any]])
        XCTAssertEqual(stopEntries.count, 2)
        XCTAssertNil(stopEntries[0][ClaudeCodeHookInstaller.markerKey])
        XCTAssertEqual(stopEntries[1][ClaudeCodeHookInstaller.markerKey] as? Bool, true)

        let preToolEntries = try XCTUnwrap(hooks["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(preToolEntries.first?["matcher"] as? String, "AskUserQuestion")
        let preToolHooks = try XCTUnwrap(preToolEntries.first?["hooks"] as? [[String: Any]])
        let command = try XCTUnwrap(preToolHooks.first?["command"] as? String)
        XCTAssertTrue(command.contains("http://127.0.0.1:19848/hook"))
        XCTAssertTrue(command.contains("-m 1.5"))
        XCTAssertTrue(command.contains("TERM_PROGRAM"))
        XCTAssertTrue(command.contains("ITERM_SESSION_ID"))
        XCTAssertTrue(command.contains("TMUX_PANE"))
    }

    func testHookInstallerReinstallIsIdempotentAndRemovePreservesOtherHooks() throws {
        let dir = try makeTempDir()
        let settingsURL = dir.appending(component: "settings.json", directoryHint: .notDirectory)
        let fixedDate = Date(timeIntervalSince1970: 1_740_000_000)

        let existingJSON = """
        {
          "env": { "FOO": "bar" },
          "hooks": {
            "Stop": [
              { "hooks": [{ "type": "command", "command": "curl http://127.0.0.1:19847/hook" }] }
            ]
          }
        }
        """
        try Data(existingJSON.utf8).write(to: settingsURL)

        _ = try ClaudeCodeHookInstaller.install(port: 19848, settingsURL: settingsURL, now: fixedDate)
        _ = try ClaudeCodeHookInstaller.install(port: 19850, settingsURL: settingsURL, now: fixedDate)

        let afterReinstall = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        )
        let stopEntries = try XCTUnwrap((afterReinstall["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])
        XCTAssertEqual(stopEntries.count, 2)
        XCTAssertEqual(ClaudeCodeHookInstaller.status(settingsURL: settingsURL).installedPort, 19850)

        let removed = try ClaudeCodeHookInstaller.remove(settingsURL: settingsURL, now: fixedDate)
        XCTAssertEqual(removed.removedEntryCount, 8)
        XCTAssertNotNil(removed.backupPath)
        XCTAssertFalse(ClaudeCodeHookInstaller.status(settingsURL: settingsURL).isInstalled)

        let finalRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        )
        XCTAssertEqual((finalRoot["env"] as? [String: String])?["FOO"], "bar")
        let finalHooks = try XCTUnwrap(finalRoot["hooks"] as? [String: Any])
        let remainingStop = try XCTUnwrap(finalHooks["Stop"] as? [[String: Any]])
        XCTAssertEqual(remainingStop.count, 1)
        XCTAssertNil(remainingStop[0][ClaudeCodeHookInstaller.markerKey])
        XCTAssertNil(finalHooks["PreToolUse"])
    }

    func testHookInstallerRejectsInvalidJSON() throws {
        let dir = try makeTempDir()
        let settingsURL = dir.appending(component: "settings.json", directoryHint: .notDirectory)
        try Data("not valid json".utf8).write(to: settingsURL)

        XCTAssertThrowsError(try ClaudeCodeHookInstaller.install(settingsURL: settingsURL)) { error in
            XCTAssertEqual(
                error as? ClaudeCodeInstallError,
                .invalidJSON(path: settingsURL.path(percentEncoded: false))
            )
        }
    }

    // MARK: - Loopback HTTP Server

    func testLoopbackServerAcceptsHookPayloadAndRejectsOversizedBody() async throws {
        let box = HookPayloadBox()
        let server = ClaudeCodeHookServer(onPayload: { box.append($0) })
        let port = try server.start(port: 0)
        defer { server.stop() }

        XCTAssertEqual(server.state, .listening(host: "127.0.0.1", port: port))

        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/hook"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("iTerm.app", forHTTPHeaderField: "X-ZMeter-Term-Program")
        request.setValue("w0t0p0:ABC-123", forHTTPHeaderField: "X-ZMeter-ITerm-Session-Id")
        request.setValue("/tmp/tmux-501/default,123,0", forHTTPHeaderField: "X-ZMeter-Tmux")
        request.setValue("%3", forHTTPHeaderField: "X-ZMeter-Tmux-Pane")
        request.setValue("4242", forHTTPHeaderField: "X-ZMeter-Pid")
        let bodyJSON = """
        {
          "session_id": "sess-1",
          "hook_event_name": "PreToolUse",
          "tool_name": "AskUserQuestion",
          "cwd": "/Users/dev/api-server",
          "tool_input": { "questions": [{ "question": "Approve running database migration?" }] }
        }
        """
        request.httpBody = Data(bodyJSON.utf8)

        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        let received = try XCTUnwrap(box.snapshot().first)
        XCTAssertEqual(received.sessionID, "sess-1")
        XCTAssertEqual(received.eventName, .preToolUse)
        XCTAssertEqual(received.toolName, "AskUserQuestion")
        XCTAssertEqual(received.projectName, "api-server")
        XCTAssertEqual(received.summary, "Approve running database migration?")
        XCTAssertEqual(received.terminal.termProgram, "iTerm.app")
        XCTAssertEqual(received.terminal.itermSessionID, "w0t0p0:ABC-123")
        XCTAssertEqual(received.terminal.tmuxPane, "%3")
        XCTAssertEqual(received.terminal.pid, 4242)

        var oversized = URLRequest(url: url)
        oversized.httpMethod = "POST"
        oversized.setValue("application/json", forHTTPHeaderField: "Content-Type")
        oversized.httpBody = Data(repeating: 0x41, count: ClaudeCodeHookServer.maxPayloadBytes + 1)

        let (_, oversizedResponse) = try await URLSession.shared.data(for: oversized)
        XCTAssertEqual((oversizedResponse as? HTTPURLResponse)?.statusCode, 413)
    }

    func testLoopbackServerRejectsNonJSONAndCrossOriginRequests() async throws {
        let server = ClaudeCodeHookServer(onPayload: { _ in })
        let port = try server.start(port: 0)
        defer { server.stop() }

        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/hook"))
        let bodyJSON = "{\"session_id\":\"sess-1\",\"hook_event_name\":\"SessionStart\"}"

        var textPlainRequest = URLRequest(url: url)
        textPlainRequest.httpMethod = "POST"
        textPlainRequest.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        textPlainRequest.httpBody = Data(bodyJSON.utf8)
        let (_, textPlainResponse) = try await URLSession.shared.data(for: textPlainRequest)
        XCTAssertEqual((textPlainResponse as? HTTPURLResponse)?.statusCode, 415)

        var crossOriginRequest = URLRequest(url: url)
        crossOriginRequest.httpMethod = "POST"
        crossOriginRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        crossOriginRequest.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        crossOriginRequest.httpBody = Data(bodyJSON.utf8)
        let (_, crossOriginResponse) = try await URLSession.shared.data(for: crossOriginRequest)
        XCTAssertEqual((crossOriginResponse as? HTTPURLResponse)?.statusCode, 403)
    }

    func testLoopbackServerRouteRejectsForbiddenHostAndSupportsImmediateRestart() throws {
        let validBody = Data("{\"session_id\":\"s1\",\"hook_event_name\":\"SessionStart\"}".utf8)
        let badHost = LocalHTTPRequest(
            method: "POST",
            target: "/hook",
            routePath: "/hook",
            headers: [
                "host": "evil.example:19848",
                "content-type": "application/json"
            ],
            body: validBody
        )
        let badHostResponse = ClaudeCodeHookServer.route(badHost, expectedPort: 19848, onPayload: { _ in })
        XCTAssertEqual(badHostResponse.statusCode, 403)

        let wrongPortHost = LocalHTTPRequest(
            method: "POST",
            target: "/hook",
            routePath: "/hook",
            headers: [
                "host": "127.0.0.1:9999",
                "content-type": "application/json"
            ],
            body: validBody
        )
        let wrongPortResponse = ClaudeCodeHookServer.route(wrongPortHost, expectedPort: 19848, onPayload: { _ in })
        XCTAssertEqual(wrongPortResponse.statusCode, 403)

        let server = ClaudeCodeHookServer(onPayload: { _ in })
        let boundPort = try server.start(port: 0)
        server.stop()
        let restartedPort = try server.start(port: boundPort)
        defer { server.stop() }
        XCTAssertEqual(restartedPort, boundPort)
    }
}

extension ClaudeCodeHooksTests {
    func testSessionTrackerEnforcesMaxTrackedSessionsCap() {
        var tracker = ClaudeCodeSessionTracker(maxSessions: 3)
        let baseDate = Date(timeIntervalSince1970: 1_740_000_000)
        let settings = QuotaDisplaySettings.default

        _ = tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s1", eventName: .sessionStart),
            settings: settings,
            now: baseDate
        )
        _ = tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s1", eventName: .stop),
            settings: settings,
            now: baseDate.addingTimeInterval(1)
        )
        _ = tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s2", eventName: .sessionStart),
            settings: settings,
            now: baseDate.addingTimeInterval(2)
        )
        _ = tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s3", eventName: .sessionStart),
            settings: settings,
            now: baseDate.addingTimeInterval(3)
        )
        _ = tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s4", eventName: .sessionStart),
            settings: settings,
            now: baseDate.addingTimeInterval(4)
        )

        XCTAssertEqual(tracker.sessions.count, 3)
        XCTAssertNil(tracker.sessions["s1"])
        XCTAssertNotNil(tracker.sessions["s2"])
        XCTAssertNotNil(tracker.sessions["s3"])
        XCTAssertNotNil(tracker.sessions["s4"])
    }

    // MARK: - Session Tracker

    func testSessionTrackerLifecycleTransitions() {
        var tracker = ClaudeCodeSessionTracker()
        let baseDate = Date(timeIntervalSince1970: 1_740_000_000)
        let terminal = TerminalContext(termProgram: "iTerm.app", tmuxPane: "%3", pid: 100)
        let settings = QuotaDisplaySettings.default

        let start = ClaudeCodeHookPayload(
            sessionID: "s1",
            eventName: .sessionStart,
            cwd: "/tmp/api-server",
            terminal: terminal
        )
        XCTAssertNil(tracker.ingest(start, settings: settings, now: baseDate))
        XCTAssertTrue(tracker.hasActiveWorkingSessions)

        let ask = ClaudeCodeHookPayload(
            sessionID: "s1",
            eventName: .preToolUse,
            toolName: "AskUserQuestion",
            summary: "Run migrations?",
            terminal: terminal
        )
        let needsInput = tracker.ingest(ask, settings: settings, now: baseDate.addingTimeInterval(5))
        XCTAssertEqual(needsInput?.kind, .needsInput)
        XCTAssertEqual(needsInput?.projectName, "api-server")
        XCTAssertTrue(tracker.hasActiveWorkingSessions)

        let post = ClaudeCodeHookPayload(sessionID: "s1", eventName: .postToolUse, toolName: "AskUserQuestion")
        XCTAssertNil(tracker.ingest(post, settings: settings, now: baseDate.addingTimeInterval(10)))
        XCTAssertTrue(tracker.hasActiveWorkingSessions)

        let finished = tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s1", eventName: .stop),
            settings: settings,
            now: baseDate.addingTimeInterval(20)
        )
        XCTAssertEqual(finished?.kind, .finished)
        XCTAssertFalse(tracker.hasActiveWorkingSessions)

        let end = ClaudeCodeHookPayload(sessionID: "s1", eventName: .sessionEnd)
        XCTAssertNil(tracker.ingest(end, settings: settings, now: baseDate.addingTimeInterval(35)))
        XCTAssertNil(tracker.sessions["s1"])
    }

    func testSessionTrackerRespectsPerEventNotificationToggles() {
        var tracker = ClaudeCodeSessionTracker()
        let now = Date(timeIntervalSince1970: 1_740_000_000)
        let disabled = QuotaDisplaySettings(
            notifyOnSessionNeedsInput: false,
            notifyOnSessionFinished: false,
            notifyOnSessionFailed: false
        )

        XCTAssertNil(tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s1", eventName: .preToolUse, toolName: "AskUserQuestion"),
            settings: disabled,
            now: now
        ))
        XCTAssertNil(tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s1", eventName: .stop),
            settings: disabled,
            now: now.addingTimeInterval(5)
        ))
        XCTAssertNil(tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s1", eventName: .stopFailure, summary: "Crash"),
            settings: disabled,
            now: now.addingTimeInterval(10)
        ))

        let enabled = QuotaDisplaySettings(notifyOnSessionFailed: true)
        let failed = tracker.ingest(
            ClaudeCodeHookPayload(sessionID: "s2", eventName: .stopFailure, cwd: "/tmp/web", summary: "API timeout"),
            settings: enabled,
            now: now.addingTimeInterval(15)
        )
        XCTAssertEqual(failed?.kind, .failed)
        XCTAssertEqual(failed?.projectName, "web")
    }
}
