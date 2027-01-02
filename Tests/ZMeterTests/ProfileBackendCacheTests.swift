import Foundation
import XCTest
@testable import ZMeterCore

final class ProfileBackendCacheTests: XCTestCase {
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

        func advance(by seconds: TimeInterval) {
            lock.lock()
            current = current.addingTimeInterval(seconds)
            lock.unlock()
        }
    }

    private final class ToolRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var tools: [String] = []

        func record(_ toolLabel: String) {
            lock.lock()
            tools.append(toolLabel)
            lock.unlock()
        }

        func snapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return tools
        }
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.ProfileBackendCache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func fixedDate() -> Date {
        Date(timeIntervalSince1970: 1_700_050_000)
    }

    private func makeOmpClaudePayload(remainingFraction: Double) -> Data {
        let raw = """
        {"reports":[{"provider":"anthropic","plan":"Max","limits":[
        {"id":"claude:5h","label":"5-hour","window":{"id":"5h","durationMs":18000000},
        "amount":{"remainingFraction":\(remainingFraction),"unit":"percent"}}]}]}
        """
        return Data(raw.utf8)
    }

    private func makeTokscaleClaudePayload(remainingPercent: Double) -> Data {
        let raw = """
        [{"provider":"Claude","plan":"Max","metrics":[
        {"label":"5-hour","remaining_percent":\(remainingPercent)}]}]
        """
        return Data(raw.utf8)
    }

    private func makeService(
        clock: MockClock,
        recorder: ToolRecorder,
        includeOmp: Bool = true,
        handler: @escaping (String) throws -> Data
    ) throws -> TokscaleService {
        let defaults = try makeIsolatedDefaults()
        let ompPaths = includeOmp ? ["/mock/omp"] : []
        return TokscaleService(
            userDefaults: defaults,
            now: { clock.now() },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: ompPaths,
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" || (includeOmp && $0 == "/mock/omp") },
            commandRunner: { _, _, _, label in
                recorder.record(label)
                return try handler(label)
            }
        )
    }

    func testProfileBackendCacheReusesOmpAndFallsBackOnFailureOrExpiry() throws {
        let clock = MockClock(fixedDate())
        let recorder = ToolRecorder()
        let lock = NSLock()
        var ompShouldFail = false
        var tokReturnsWindow = false

        let service = try makeService(clock: clock, recorder: recorder) { label in
            lock.lock()
            let failOmp = ompShouldFail
            let tokWindow = tokReturnsWindow
            lock.unlock()
            if label == "omp" {
                if failOmp {
                    throw TokscaleError.executionFailed(exitCode: 1, message: "omp failed")
                }
                return self.makeOmpClaudePayload(remainingFraction: 0.72)
            }
            return tokWindow ? self.makeTokscaleClaudePayload(remainingPercent: 84) : Data("[]".utf8)
        }

        let profile = AccountProfile(
            id: "work",
            providerKey: "claude",
            label: "Work",
            credentialSource: .configDirectoryPath("/tmp/claude-work")
        )
        let extraEnv = ["CLAUDE_CONFIG_DIR": "/tmp/claude-work"]

        let first = service.pollSingleProfile(profile, extraEnv: extraEnv)
        XCTAssertEqual(first.omp.first?.sessionRemainingPercent, 72)
        XCTAssertEqual(recorder.snapshot(), ["tokscale", "omp"])

        let second = service.pollSingleProfile(profile, extraEnv: extraEnv)
        XCTAssertEqual(second.omp.first?.sessionRemainingPercent, 72)
        XCTAssertEqual(recorder.snapshot(), ["tokscale", "omp", "omp"])

        lock.lock()
        ompShouldFail = true
        tokReturnsWindow = true
        lock.unlock()

        let recovered = service.pollSingleProfile(profile, extraEnv: extraEnv)
        XCTAssertEqual(recovered.tokscale.first?.sessionRemainingPercent, 84)
        XCTAssertEqual(recorder.snapshot(), ["tokscale", "omp", "omp", "omp", "tokscale"])
    }

    func testProfileBackendCacheExpiresAfterThirtyMinutes() throws {
        let clock = MockClock(fixedDate())
        let recorder = ToolRecorder()
        let service = try makeService(clock: clock, recorder: recorder) { label in
            label == "omp" ? self.makeOmpClaudePayload(remainingFraction: 0.72) : Data("[]".utf8)
        }
        let profile = AccountProfile(
            id: "ttl-profile",
            providerKey: "claude",
            label: "TTL",
            credentialSource: .configDirectoryPath("/tmp/claude-ttl")
        )
        let extraEnv = ["CLAUDE_CONFIG_DIR": "/tmp/claude-ttl"]

        _ = service.pollSingleProfile(profile, extraEnv: extraEnv)
        XCTAssertEqual(recorder.snapshot(), ["tokscale", "omp"])

        clock.advance(by: 31 * 60)
        let afterExpiry = service.pollSingleProfile(profile, extraEnv: extraEnv)
        XCTAssertEqual(afterExpiry.omp.first?.sessionRemainingPercent, 72)
        XCTAssertEqual(recorder.snapshot(), ["tokscale", "omp", "tokscale", "omp"])
    }

    func testProfileBackendCacheInvalidatesOnTestProfileAndCredentialChange() throws {
        let clock = MockClock(fixedDate())
        let recorder = ToolRecorder()
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-profile-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let service = try makeService(clock: clock, recorder: recorder) { label in
            label == "omp" ? self.makeOmpClaudePayload(remainingFraction: 0.65) : Data("[]".utf8)
        }

        let pathA = dir.path(percentEncoded: false)
        let profile = AccountProfile(
            id: "alpha",
            providerKey: "claude",
            label: "Alpha",
            credentialSource: .configDirectoryPath(pathA)
        )
        _ = service.pollSingleProfile(profile, extraEnv: ["CLAUDE_CONFIG_DIR": pathA])
        XCTAssertEqual(recorder.snapshot(), ["tokscale", "omp"])

        let testExp = expectation(description: "testProfileQuota")
        service.testProfileQuota(profile) { _ in testExp.fulfill() }
        wait(for: [testExp], timeout: 5)
        let countAfterTest = recorder.snapshot().count

        _ = service.pollSingleProfile(profile, extraEnv: ["CLAUDE_CONFIG_DIR": pathA])
        XCTAssertEqual(Array(recorder.snapshot().dropFirst(countAfterTest)), ["tokscale", "omp"])

        let updated = AccountProfile(
            id: "alpha",
            providerKey: "claude",
            label: "Alpha",
            credentialSource: .configDirectoryPath(pathA + "-changed")
        )
        let countBeforeChange = recorder.snapshot().count
        _ = service.pollSingleProfile(updated, extraEnv: ["CLAUDE_CONFIG_DIR": pathA + "-changed"])
        XCTAssertEqual(Array(recorder.snapshot().dropFirst(countBeforeChange)), ["tokscale", "omp"])
    }

    func testPollActiveProfilesDeduplicatesIdenticalExtraEnvironment() throws {
        let clock = MockClock(fixedDate())
        let recorder = ToolRecorder()
        let service = try makeService(clock: clock, recorder: recorder, includeOmp: false) { _ in
            self.makeTokscaleClaudePayload(remainingPercent: 55)
        }

        let sharedDir = "/tmp/shared-claude-config"
        let profiles = [
            AccountProfile(
                id: "first",
                providerKey: "claude",
                label: "First",
                credentialSource: .configDirectoryPath(sharedDir)
            ),
            AccountProfile(
                id: "second",
                providerKey: "claude",
                label: "Second",
                credentialSource: .configDirectoryPath(sharedDir)
            )
        ]

        let done = expectation(description: "enqueueActiveProfiles completes")
        let lock = NSLock()
        var tokscaleQuotas: [ProviderQuota] = []
        service.enqueueActiveProfiles(profiles, into: DispatchGroup(), on: service.quotaWorkerQueue) { tok, _ in
            lock.lock()
            tokscaleQuotas = tok
            lock.unlock()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(recorder.snapshot().count, 1, "Identical extraEnvironment must only spawn once")
        XCTAssertEqual(tokscaleQuotas.map(\.accountKey), ["claude:first", "claude:second"])
        XCTAssertEqual(tokscaleQuotas.map(\.accountLabel), ["First", "Second"])
    }
}
