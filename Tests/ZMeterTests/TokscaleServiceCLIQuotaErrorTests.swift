import Foundation
import XCTest
@testable import ZMeterCore

final class TokscaleServiceCLIQuotaErrorTests: XCTestCase {
    private final class CallRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var shellWhichCounts: [String: Int] = [:]
        private var commandCounts: [String: Int] = [:]

        func recordShellWhich(_ command: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            let next = shellWhichCounts[command, default: 0] + 1
            shellWhichCounts[command] = next
            return next
        }

        func recordCommand(_ toolLabel: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            let next = commandCounts[toolLabel, default: 0] + 1
            commandCounts[toolLabel] = next
            return next
        }

        func shellWhichCount(for command: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return shellWhichCounts[command, default: 0]
        }

        func commandCount(for toolLabel: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return commandCounts[toolLabel, default: 0]
        }
    }

    private func makeIsolatedUserDefaults() throws -> UserDefaults {
        let suiteName = "TokscaleServiceCLIQuotaErrorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func runFetchQuota(_ service: TokscaleService, label: String) throws -> QuotaFetchResult {
        let exp = expectation(description: label)
        var captured: Result<QuotaFetchResult, Error>?
        service.fetchQuota { result in
            captured = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        return try XCTUnwrap(captured).get()
    }

    private func makeQuotaService(
        defaults: UserDefaults,
        recorder: CallRecorder,
        paths: [String: String],
        commandHandler: @escaping (String, Int) throws -> Data
    ) -> TokscaleService {
        let validPaths = Set(paths.values)
        return TokscaleService(
            userDefaults: defaults,
            negativeCacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { command in
                _ = recorder.recordShellWhich(command)
                return paths[command]
            },
            isExecutableFile: { validPaths.contains($0) },
            commandRunner: { _, _, _, toolLabel in
                let attempt = recorder.recordCommand(toolLabel)
                return try commandHandler(toolLabel, attempt)
            }
        )
    }

    func testFetchCLIQuotaExecutionFailedDoesNotEvictCacheOrRetry() throws {
        let defaults = try makeIsolatedUserDefaults()
        let recorder = CallRecorder()
        let paths = [
            "tokscale": "/opt/nvm/bin/tokscale",
            "omp": "/opt/nvm/bin/omp",
            "agy": "/opt/nvm/bin/agy"
        ]
        let service = makeQuotaService(defaults: defaults, recorder: recorder, paths: paths) { toolLabel, _ in
            switch toolLabel {
            case "tokscale":
                Data("[]".utf8)
            case "omp":
                throw TokscaleError.executionFailed(exitCode: 1, message: "401 unauthorized")
            case "agy":
                throw TokscaleError.executionFailed(exitCode: 2, message: "upstream unavailable")
            default:
                throw TokscaleError.binaryNotFound
            }
        }

        let first = try runFetchQuota(service, label: "first fetchQuota on executionFailed")
        XCTAssertEqual(recorder.commandCount(for: "omp"), 1)
        XCTAssertEqual(recorder.commandCount(for: "agy"), 1)
        XCTAssertEqual(recorder.shellWhichCount(for: "omp"), 1)
        XCTAssertEqual(recorder.shellWhichCount(for: "agy"), 1)
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.omp.defaultsKey), paths["omp"])
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.agy.defaultsKey), paths["agy"])

        let ompHealth = try XCTUnwrap(first.sourceHealth.first { $0.source == .omp })
        XCTAssertEqual(ompHealth.status, .failed)
        XCTAssertEqual(ompHealth.errorCategory, .authExpired)
        XCTAssertEqual(ompHealth.exitCode, 1)

        let agyHealth = try XCTUnwrap(first.sourceHealth.first { $0.source == .agy })
        XCTAssertEqual(agyHealth.status, .failed)
        XCTAssertEqual(agyHealth.errorCategory, .executionFailed)
        XCTAssertEqual(agyHealth.exitCode, 2)

        _ = try runFetchQuota(service, label: "second fetchQuota reuses cached binaries")
        XCTAssertEqual(recorder.commandCount(for: "omp"), 2)
        XCTAssertEqual(recorder.commandCount(for: "agy"), 2)
        XCTAssertEqual(recorder.shellWhichCount(for: "omp"), 1)
        XCTAssertEqual(recorder.shellWhichCount(for: "agy"), 1)
    }

    func testFetchCLIQuotaTimedOutDoesNotEvictCacheOrRetry() throws {
        let defaults = try makeIsolatedUserDefaults()
        let recorder = CallRecorder()
        let paths = [
            "tokscale": "/opt/nvm/bin/tokscale",
            "omp": "/opt/nvm/bin/omp",
            "agy": "/opt/nvm/bin/agy"
        ]
        let service = makeQuotaService(defaults: defaults, recorder: recorder, paths: paths) { toolLabel, _ in
            switch toolLabel {
            case "tokscale":
                Data("[]".utf8)
            case "omp", "agy":
                throw TokscaleError.timedOut(tool: toolLabel, seconds: 12, stderr: "request timed out")
            default:
                throw TokscaleError.binaryNotFound
            }
        }

        let first = try runFetchQuota(service, label: "first fetchQuota on timedOut")
        XCTAssertEqual(recorder.commandCount(for: "omp"), 1)
        XCTAssertEqual(recorder.commandCount(for: "agy"), 1)
        XCTAssertEqual(recorder.shellWhichCount(for: "omp"), 1)
        XCTAssertEqual(recorder.shellWhichCount(for: "agy"), 1)
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.omp.defaultsKey), paths["omp"])
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.agy.defaultsKey), paths["agy"])

        let ompHealth = try XCTUnwrap(first.sourceHealth.first { $0.source == .omp })
        XCTAssertEqual(ompHealth.status, .failed)
        XCTAssertEqual(ompHealth.errorCategory, .timeout)

        let agyHealth = try XCTUnwrap(first.sourceHealth.first { $0.source == .agy })
        XCTAssertEqual(agyHealth.status, .failed)
        XCTAssertEqual(agyHealth.errorCategory, .timeout)

        _ = try runFetchQuota(service, label: "second fetchQuota reuses cached binaries after timeout")
        XCTAssertEqual(recorder.commandCount(for: "omp"), 2)
        XCTAssertEqual(recorder.commandCount(for: "agy"), 2)
        XCTAssertEqual(recorder.shellWhichCount(for: "omp"), 1)
        XCTAssertEqual(recorder.shellWhichCount(for: "agy"), 1)
    }

    func testFetchCLIQuotaLaunchErrorInvalidatesCacheAndRetriesOnce() throws {
        let defaults = try makeIsolatedUserDefaults()
        let recorder = CallRecorder()
        let staleOmp = "/opt/nvm/v1/bin/omp"
        let freshOmp = "/opt/nvm/v2/bin/omp"
        let validPaths: Set<String> = ["/opt/nvm/bin/tokscale", staleOmp, freshOmp]

        let service = TokscaleService(
            userDefaults: defaults,
            negativeCacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { command in
                let call = recorder.recordShellWhich(command)
                switch command {
                case "tokscale":
                    return "/opt/nvm/bin/tokscale"
                case "omp":
                    return call == 1 ? staleOmp : freshOmp
                default:
                    return nil
                }
            },
            isExecutableFile: { validPaths.contains($0) },
            commandRunner: { argv, _, _, toolLabel in
                _ = recorder.recordCommand(toolLabel)
                if toolLabel == "tokscale" {
                    return Data("[]".utf8)
                }
                if argv.first == staleOmp {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
                }
                return Data(#"{"reports":[]}"#.utf8)
            }
        )

        let result = try runFetchQuota(service, label: "fetchQuota retries launch error with refreshed binary")
        XCTAssertEqual(recorder.shellWhichCount(for: "omp"), 2)
        XCTAssertEqual(recorder.commandCount(for: "omp"), 2)
        XCTAssertEqual(defaults.string(forKey: TokscaleService.CLITool.omp.defaultsKey), freshOmp)
        let ompHealth = try XCTUnwrap(result.sourceHealth.first { $0.source == .omp })
        XCTAssertEqual(ompHealth.status, .healthy)
    }
}
