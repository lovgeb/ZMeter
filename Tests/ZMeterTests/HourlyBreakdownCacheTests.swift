import Foundation
import XCTest
@testable import ZMeterCore

final class HourlyBreakdownCacheTests: XCTestCase {
    private final class MockClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date

        init(_ initial: Date) {
            current = initial
        }

        func now() -> Date {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
    }

    private final class CallTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [[String]] = []
        private var active = 0
        private var peak = 0

        func record(_ argv: [String]) {
            lock.lock()
            calls.append(argv)
            lock.unlock()
        }

        func enterActive() {
            lock.lock()
            active += 1
            if active > peak {
                peak = active
            }
            lock.unlock()
        }

        func leaveActive() {
            lock.lock()
            active -= 1
            lock.unlock()
        }

        func count() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return calls.count
        }

        func peakConcurrency() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return peak
        }
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.HourlyCache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func fixedDate() -> Date {
        Date(timeIntervalSince1970: 1_700_050_000)
    }

    private func localHourKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:00"
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    private func clientFilter(in argv: [String]) -> String? {
        guard let idx = argv.firstIndex(of: "-c"), idx + 1 < argv.count else { return nil }
        return argv[idx + 1]
    }

    private func makeHourlyPayload(
        hour: String,
        clients: [String],
        models: [String],
        input: Int
    ) -> Data {
        let clientsJSON = clients.map { "\"\($0)\"" }.joined(separator: ",")
        let modelsJSON = models.map { "\"\($0)\"" }.joined(separator: ",")
        let raw = """
        {"entries":[{"hour":"\(hour)","clients":[\(clientsJSON)],"models":[\(modelsJSON)],
        "input":\(input),"output":200,"cacheRead":50,"cacheWrite":25,"messageCount":4}]}
        """
        return Data(raw.utf8)
    }

    private func makeHourlyService(
        clock: MockClock,
        tracker: CallTracker,
        handler: @escaping ([String], String) -> Data
    ) throws -> TokscaleService {
        let defaults = try makeIsolatedDefaults()
        return TokscaleService(
            userDefaults: defaults,
            now: { clock.now() },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                tracker.record(argv)
                tracker.enterActive()
                defer { tracker.leaveActive() }
                return handler(argv, self.localHourKey(for: clock.now()))
            }
        )
    }

    private func fetchCurrentHourSync(_ service: TokscaleService) -> [HourlyJSON.Entry] {
        let exp = expectation(description: "fetchCurrentHour")
        var captured: [HourlyJSON.Entry] = []
        service.fetchCurrentHour(includePerClientBreakdown: true) { entries in
            captured = entries
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        return captured
    }

    func testFetchCurrentHourCachesUnchangedBreakdownAndInvalidatesOnChange() throws {
        let clock = MockClock(fixedDate())
        let tracker = CallTracker()
        let lock = NSLock()
        var combinedInput = 1000
        var claudeInput = 600

        let service = try makeHourlyService(clock: clock, tracker: tracker) { argv, hourKey in
            lock.lock()
            let totalIn = combinedInput
            let claudeIn = claudeInput
            lock.unlock()
            if let client = self.clientFilter(in: argv) {
                let inputVal = client == "claude" ? claudeIn : 400
                return self.makeHourlyPayload(
                    hour: hourKey,
                    clients: [client],
                    models: ["model-\(client)"],
                    input: inputVal
                )
            }
            return self.makeHourlyPayload(
                hour: hourKey,
                clients: ["claude", "codex"],
                models: ["model-claude", "model-codex"],
                input: totalIn
            )
        }

        let first = fetchCurrentHourSync(service)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(first.map(\.models), [["model-claude"], ["model-codex"]])
        XCTAssertEqual(tracker.count(), 3)

        let second = fetchCurrentHourSync(service)
        XCTAssertEqual(second, first)
        XCTAssertEqual(tracker.count(), 4, "Second unchanged refresh must spawn only 1 subprocess")

        lock.lock()
        combinedInput = 1400
        claudeInput = 1000
        lock.unlock()

        let third = fetchCurrentHourSync(service)
        XCTAssertEqual(third.first?.input, 1000)
        XCTAssertEqual(tracker.count(), 7, "Changed totals must invalidate cache and re-query clients")
    }

    func testFetchCurrentHourBreakdownHitsCacheAndCoalescesConcurrentRequests() throws {
        let clock = MockClock(fixedDate())
        let tracker = CallTracker()
        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "first client query started")
        started.assertForOverFulfill = false

        let service = try makeHourlyService(clock: clock, tracker: tracker) { argv, hourKey in
            let client = self.clientFilter(in: argv) ?? "unknown"
            if client == "claude" {
                started.fulfill()
                _ = gate.wait(timeout: .now() + 3)
            }
            return self.makeHourlyPayload(hour: hourKey, clients: [client], models: ["m-\(client)"], input: 300)
        }

        let clients = ["claude", "codex", "cursor", "opencode"]
        let exp1 = expectation(description: "breakdown 1")
        let exp2 = expectation(description: "breakdown 2")
        var result1: [HourlyJSON.Entry] = []
        var result2: [HourlyJSON.Entry] = []

        service.fetchCurrentHourBreakdown(for: clients) { entries in
            result1 = entries
            exp1.fulfill()
        }
        wait(for: [started], timeout: 3)

        service.fetchCurrentHourBreakdown(for: clients) { entries in
            result2 = entries
            exp2.fulfill()
        }
        gate.signal()
        wait(for: [exp1, exp2], timeout: 5)

        XCTAssertEqual(result1, result2)
        XCTAssertEqual(result1.flatMap(\.clients), clients)
        XCTAssertEqual(tracker.count(), clients.count, "Concurrent breakdown requests must coalesce")
        XCTAssertLessThanOrEqual(tracker.peakConcurrency(), TokscaleService.maxHourlyConcurrency)

        let exp3 = expectation(description: "breakdown 3 cached")
        var result3: [HourlyJSON.Entry] = []
        service.fetchCurrentHourBreakdown(for: clients) { entries in
            result3 = entries
            exp3.fulfill()
        }
        wait(for: [exp3], timeout: 5)

        XCTAssertEqual(result3, result1)
        XCTAssertEqual(tracker.count(), clients.count, "Cached breakdown must not spawn subprocesses")
    }
}
