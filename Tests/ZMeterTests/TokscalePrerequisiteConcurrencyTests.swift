import Foundation
import XCTest
@testable import ZMeterCore

private final class ShellWhichCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func increment(_ command: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let next = counts[command, default: 0] + 1
        counts[command] = next
        return next
    }

    func count(for command: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[command, default: 0]
    }
}

private final class LockedResults<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [Value] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

final class TokscalePrerequisiteConcurrencyTests: XCTestCase {
    private func makeIsolatedUserDefaults() throws -> UserDefaults {
        let suiteName = "TokscalePrerequisiteConcurrencyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeService(
        defaults: UserDefaults,
        validPaths: Set<String> = [],
        shellWhichProvider: @escaping (String) -> String?
    ) -> TokscaleService {
        TokscaleService(
            userDefaults: defaults,
            negativeCacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: shellWhichProvider,
            isExecutableFile: { validPaths.contains($0) }
        )
    }

    func testCheckPrerequisitesForceRefreshProbesTokscaleAndOmpInParallel() throws {
        let defaults = try makeIsolatedUserDefaults()
        let tokscaleEntered = DispatchSemaphore(value: 0)
        let ompEntered = DispatchSemaphore(value: 0)
        let counter = ShellWhichCounter()
        let tokscalePath = "/opt/parallel/bin/tokscale"
        let ompPath = "/opt/parallel/bin/omp"

        let service = makeService(defaults: defaults, validPaths: [tokscalePath, ompPath]) { command in
            _ = counter.increment(command)
            switch command {
            case "tokscale":
                tokscaleEntered.signal()
                let overlapped = ompEntered.wait(timeout: .now() + 5) == .success
                return overlapped ? tokscalePath : nil
            case "omp":
                ompEntered.signal()
                let overlapped = tokscaleEntered.wait(timeout: .now() + 5) == .success
                return overlapped ? ompPath : nil
            default:
                return nil
            }
        }

        let status = service.checkPrerequisites(forceRefresh: true)
        XCTAssertEqual(status.tokscalePath, tokscalePath)
        XCTAssertEqual(status.ompPath, ompPath)
        XCTAssertEqual(counter.count(for: "tokscale"), 1)
        XCTAssertEqual(counter.count(for: "omp"), 1)
    }

    func testResolveBinaryCoalescesConcurrentSameToolLookups() throws {
        let defaults = try makeIsolatedUserDefaults()
        let counter = ShellWhichCounter()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let tokscalePath = "/opt/coalesced/bin/tokscale"

        let service = makeService(defaults: defaults, validPaths: [tokscalePath]) { command in
            let call = counter.increment(command)
            if command == "tokscale", call == 1 {
                started.signal()
                _ = release.wait(timeout: .now() + 5)
                return tokscalePath
            }
            return nil
        }

        let queue = DispatchQueue(label: "test.coalesce.same", attributes: .concurrent)
        let group = DispatchGroup()
        let results = LockedResults<String?>()

        group.enter()
        queue.async {
            defer { group.leave() }
            results.append(service.resolveBinary(for: .tokscale))
        }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)

        for _ in 0 ..< 3 {
            group.enter()
            queue.async {
                defer { group.leave() }
                results.append(service.resolveBinary(for: .tokscale))
            }
        }
        release.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(results.snapshot(), [tokscalePath, tokscalePath, tokscalePath, tokscalePath])
        XCTAssertEqual(counter.count(for: "tokscale"), 1)
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.tokscale.defaultsKey), tokscalePath)
    }

    func testResolveBinaryCoalescesConcurrentNegativeLookups() throws {
        let defaults = try makeIsolatedUserDefaults()
        let counter = ShellWhichCounter()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)

        let service = makeService(defaults: defaults) { command in
            let call = counter.increment(command)
            if command == "omp", call == 1 {
                started.signal()
                _ = release.wait(timeout: .now() + 5)
            }
            return nil
        }

        let queue = DispatchQueue(label: "test.coalesce.negative", attributes: .concurrent)
        let group = DispatchGroup()
        let results = LockedResults<String?>()

        group.enter()
        queue.async {
            defer { group.leave() }
            results.append(service.resolveBinary(for: .omp))
        }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)

        for _ in 0 ..< 2 {
            group.enter()
            queue.async {
                defer { group.leave() }
                results.append(service.resolveBinary(for: .omp))
            }
        }
        release.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(results.snapshot(), [nil, nil, nil])
        XCTAssertEqual(counter.count(for: "omp"), 1)
        XCTAssertTrue(service.isNegativelyCached(.omp))
    }

    func testResolveBinaryAllowsDistinctToolsInParallel() throws {
        let defaults = try makeIsolatedUserDefaults()
        let ompEntered = DispatchSemaphore(value: 0)
        let agyEntered = DispatchSemaphore(value: 0)
        let ompPath = "/opt/distinct/bin/omp"
        let agyPath = "/opt/distinct/bin/agy"

        let service = makeService(defaults: defaults, validPaths: [ompPath, agyPath]) { command in
            switch command {
            case "omp":
                ompEntered.signal()
                let overlapped = agyEntered.wait(timeout: .now() + 5) == .success
                return overlapped ? ompPath : nil
            case "agy":
                agyEntered.signal()
                let overlapped = ompEntered.wait(timeout: .now() + 5) == .success
                return overlapped ? agyPath : nil
            default:
                return nil
            }
        }

        let queue = DispatchQueue(label: "test.distinct.tools", attributes: .concurrent)
        let group = DispatchGroup()
        var resolvedOmp: String?
        var resolvedAgy: String?

        group.enter()
        queue.async {
            defer { group.leave() }
            resolvedOmp = service.resolveBinary(for: .omp)
        }
        group.enter()
        queue.async {
            defer { group.leave() }
            resolvedAgy = service.resolveBinary(for: .agy)
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(resolvedOmp, ompPath)
        XCTAssertEqual(resolvedAgy, agyPath)
    }

    func testSetCustomTokscalePathDuringInFlightLookupDoesNotOverwriteOrDeadlock() throws {
        let defaults = try makeIsolatedUserDefaults()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let customPath = "/opt/custom/bin/tokscale"
        let stalePath = "/opt/stale/bin/tokscale"

        let service = makeService(defaults: defaults, validPaths: [customPath, stalePath]) { command in
            guard command == "tokscale" else { return nil }
            started.signal()
            _ = release.wait(timeout: .now() + 5)
            return stalePath
        }

        let queue = DispatchQueue(label: "test.custom.path.race", attributes: .concurrent)
        let group = DispatchGroup()
        let staleWaiterResults = LockedResults<String?>()

        group.enter()
        queue.async {
            defer { group.leave() }
            staleWaiterResults.append(service.resolveBinary(for: .tokscale))
        }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)

        group.enter()
        queue.async {
            defer { group.leave() }
            staleWaiterResults.append(service.resolveBinary(for: .tokscale))
        }

        XCTAssertTrue(service.setCustomTokscalePath(customPath))
        XCTAssertEqual(service.resolveBinary(for: .tokscale), customPath)

        release.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(staleWaiterResults.snapshot().count, 2)
        XCTAssertEqual(service.resolveBinary(for: .tokscale), customPath)
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.tokscale.defaultsKey), customPath)
    }

    func testInvalidateBinaryCachesDuringInFlightLookupPreventsStaleOverwrite() throws {
        let defaults = try makeIsolatedUserDefaults()
        let counter = ShellWhichCounter()
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let freshPath = "/opt/fresh/bin/tokscale"

        let service = makeService(defaults: defaults, validPaths: [freshPath]) { command in
            guard command == "tokscale" else { return nil }
            let call = counter.increment(command)
            if call == 1 {
                firstStarted.signal()
                _ = releaseFirst.wait(timeout: .now() + 5)
                return nil
            }
            return freshPath
        }

        let queue = DispatchQueue(label: "test.invalidate.race", attributes: .concurrent)
        let staleGroup = DispatchGroup()

        staleGroup.enter()
        queue.async {
            defer { staleGroup.leave() }
            _ = service.resolveBinary(for: .tokscale)
        }
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 5), .success)

        service.invalidateBinaryCaches()
        XCTAssertEqual(service.resolveBinary(for: .tokscale), freshPath)

        releaseFirst.signal()
        XCTAssertEqual(staleGroup.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(counter.count(for: "tokscale"), 2)
        XCTAssertFalse(service.isNegativelyCached(.tokscale))
        XCTAssertEqual(service.resolveBinary(for: .tokscale), freshPath)
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.tokscale.defaultsKey), freshPath)
    }
}
