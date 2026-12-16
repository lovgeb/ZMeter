import Foundation

enum TokscaleError: Error, Equatable {
    case binaryNotFound
    case executionFailed(exitCode: Int32, message: String)
    case invalidOutput
}

extension TokscaleError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "tokscale CLI not found — install with: npm install -g tokscale"
        case .executionFailed(let code, let message):
            return "tokscale exited with \(code): \(message.prefix(200))"
        case .invalidOutput:
            return "tokscale returned unexpected output"
        }
    }
}

struct QuotaFetchResult {
    let quotas: [ProviderQuota]
    /// Display names for OAuth accounts detected by `omp` with no live quota data (no PII).
    let unavailableProviders: [String]
}

/// Runs the tokscale CLI (and optionally `omp usage` / `agy usage`) and converts JSON into app models.
/// GUI apps get a minimal PATH, so binaries are resolved via common install
/// locations first and otherwise through a login shell, then cached in UserDefaults.
final class TokscaleService {
    enum CLITool: Hashable {
        case tokscale
        case omp
        case agy

        var command: String {
            switch self {
            case .tokscale: return "tokscale"
            case .omp: return "omp"
            case .agy: return "agy"
            }
        }

        var defaultsKey: String {
            switch self {
            case .tokscale: return "tokscalePath"
            case .omp: return "ompPath"
            case .agy: return "agyPath"
            }
        }
    }

    private let graphQueue = DispatchQueue(label: "zmeter.tokscale.graph", qos: .utility)
    private let quotaQueue = DispatchQueue(label: "zmeter.tokscale.quota", qos: .utility)
    private let hourlyQueue = DispatchQueue(label: "zmeter.tokscale.hourly", qos: .utility)
    private let pathLock = NSLock()
    private let userDefaults: UserDefaults
    private let negativeCacheTTL: TimeInterval
    private let now: () -> Date
    private let tokscaleCandidatePaths: [String]
    private let ompCandidatePaths: [String]
    private let agyCandidatePaths: [String]
    private let environmentProvider: () -> [String: String]
    private let shellWhichProvider: (String) -> String?
    private let isExecutableFile: (String) -> Bool
    private let commandRunner: (([String], [String: String], TimeInterval, String) throws -> Data)?
    private var cachedBinaries: [CLITool: String] = [:]
    private var negativeLookupTimestamps: [CLITool: Date] = [:]

    init(
        userDefaults: UserDefaults = .standard,
        negativeCacheTTL: TimeInterval = 900,
        now: @escaping () -> Date = Date.init,
        tokscaleCandidatePaths: [String]? = nil,
        ompCandidatePaths: [String]? = nil,
        agyCandidatePaths: [String]? = nil,
        environmentProvider: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment },
        shellWhichProvider: ((String) -> String?)? = nil,
        isExecutableFile: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        commandRunner: (([String], [String: String], TimeInterval, String) throws -> Data)? = nil
    ) {
        let rawHome = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let home = rawHome.count > 1 && rawHome.hasSuffix("/") ? String(rawHome.dropLast()) : rawHome
        self.userDefaults = userDefaults
        self.negativeCacheTTL = negativeCacheTTL
        self.now = now
        self.tokscaleCandidatePaths = tokscaleCandidatePaths ?? [
            "/opt/homebrew/bin/tokscale",
            "/usr/local/bin/tokscale",
            home + "/.npm-global/bin/tokscale",
            home + "/.volta/bin/tokscale",
        ]
        self.ompCandidatePaths = ompCandidatePaths ?? [
            "/opt/homebrew/bin/omp",
            "/usr/local/bin/omp",
            home + "/bin/omp",
            home + "/.local/bin/omp",
            home + "/.bun/bin/omp",
        ]
        self.agyCandidatePaths = agyCandidatePaths ?? [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home + "/.local/bin/agy",
            home + "/bin/agy",
        ]
        self.environmentProvider = environmentProvider
        self.shellWhichProvider = shellWhichProvider ?? Self.shellWhich
        self.isExecutableFile = isExecutableFile
        self.commandRunner = commandRunner
    }

    private let hourKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:00"
        return formatter
    }()

    func fetchGraph(completion: @escaping (Result<GraphJSON, Error>) -> Void) {
        graphQueue.async { [self] in
            do {
                let output = try run(["graph", "--no-spinner"])
                let trimmed = trimmingLeadingNoise(output)
                guard let json = try? JSONDecoder().decode(GraphJSON.self, from: trimmed) else {
                    throw TokscaleError.invalidOutput
                }
                completion(.success(json))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func fetchQuota(completion: @escaping (Result<QuotaFetchResult, Error>) -> Void) {
        quotaQueue.async { [self] in
            var extraEnv: [String: String] = [:]
            if let apiKey = resolveAPIKey() {
                extraEnv["GLM_API_KEY"] = apiKey
            }

            let group = DispatchGroup()
            let concurrent = DispatchQueue.global(qos: .utility)

            var tokscaleResult: Result<[ProviderQuota], Error> = .failure(TokscaleError.binaryNotFound)
            var ompResult: OmpUsageParser.ParsedResult?
            var agyQuota: ProviderQuota?

            group.enter()
            concurrent.async { [self] in
                defer { group.leave() }
                do {
                    let output = try run(["usage", "--json"], extraEnvironment: extraEnv, timeout: 15)
                    let trimmed = trimmingLeadingNoise(output)
                    guard let entries = try? JSONDecoder().decode([UsageEntry].self, from: trimmed) else {
                        throw TokscaleError.invalidOutput
                    }
                    tokscaleResult = .success(QuotaParser.buildAll(from: entries))
                } catch {
                    tokscaleResult = .failure(error)
                }
            }

            group.enter()
            concurrent.async { [self] in
                defer { group.leave() }
                guard let ompBinary = resolveBinary(for: .omp) else { return }
                ompResult = fetchCLIQuota(tool: .omp, binary: ompBinary) {
                    try OmpUsageParser.parse(data: $0)
                }
            }

            group.enter()
            concurrent.async { [self] in
                defer { group.leave() }
                guard let agyBinary = resolveBinary(for: .agy) else { return }
                agyQuota = fetchCLIQuota(tool: .agy, binary: agyBinary) {
                    try AgyUsageParser.parse(data: $0)
                }
            }

            group.wait()

            let ompQuotas = ompResult?.quotas ?? []
            let ompUnavailable = ompResult?.unavailableProviders ?? []
            let agyQuotas = agyQuota.map { [$0] } ?? []

            switch tokscaleResult {
            case .success(let tokQuotas):
                let merged = QuotaParser.merge(tokscale: tokQuotas, omp: ompQuotas, agy: agyQuotas)
                let liveKeys = Set(merged.map(\.canonicalKey))
                let unavailable = ompUnavailable.filter { !liveKeys.contains(QuotaParser.canonicalKey(for: $0)) }
                completion(.success(QuotaFetchResult(quotas: merged, unavailableProviders: unavailable)))
            case .failure(let error):
                if !ompQuotas.isEmpty || !agyQuotas.isEmpty || !ompUnavailable.isEmpty {
                    let merged = QuotaParser.merge(tokscale: [], omp: ompQuotas, agy: agyQuotas)
                    let liveKeys = Set(merged.map(\.canonicalKey))
                    let unavailable = ompUnavailable.filter { !liveKeys.contains(QuotaParser.canonicalKey(for: $0)) }
                    completion(.success(QuotaFetchResult(quotas: merged, unavailableProviders: unavailable)))
                } else {
                    completion(.failure(error))
                }
            }
        }
    }

    private func fetchCLIQuota<T>(
        tool: CLITool,
        binary: String,
        parse: (Data) throws -> T?
    ) -> T? {
        let output: Data
        do {
            output = try runCommand(
                argv: [binary, "usage", "--json"],
                extraEnvironment: [:],
                timeout: 12,
                toolLabel: tool.command
            )
        } catch {
            guard let retryBinary = refreshBinaryAfterFailure(for: tool),
                  let retryOutput = try? runCommand(
                      argv: [retryBinary, "usage", "--json"],
                      extraEnvironment: [:],
                      timeout: 12,
                      toolLabel: tool.command
                  ) else {
                return nil
            }
            output = retryOutput
        }
        return try? parse(trimmingLeadingNoise(output))
    }

    /// Current-hour activity entries ("working now" signal for
    /// tokscale-scanned agents). An hour shared by several clients is
    /// re-queried with bounded concurrency per client (`hourly -c <id>`) so the
    /// working-now card can show each agent's own numbers; empty when the
    /// hour has no tokens yet.
    func fetchCurrentHour(completion: @escaping ([HourlyJSON.Entry]) -> Void) {
        hourlyQueue.async { [self] in
            hourKeyFormatter.timeZone = .current
            let hourKey = hourKeyFormatter.string(from: Date())

            guard let combined = currentHourEntry(hourKey, clientFilter: nil) else {
                completion([])
                return
            }
            guard combined.clients.count > 1 else {
                completion(combined.clients.isEmpty ? [] : [combined])
                return
            }

            let clients = combined.clients
            var slots = Array<HourlyJSON.Entry?>(repeating: nil, count: clients.count)
            let slotLock = NSLock()
            let semaphore = DispatchSemaphore(value: 3)
            let group = DispatchGroup()
            let concurrent = DispatchQueue.global(qos: .utility)

            for (index, client) in clients.enumerated() {
                group.enter()
                concurrent.async { [self] in
                    semaphore.wait()
                    defer {
                        semaphore.signal()
                        group.leave()
                    }
                    let entry = currentHourEntry(hourKey, clientFilter: client)
                    slotLock.lock()
                    slots[index] = entry
                    slotLock.unlock()
                }
            }
            group.wait()

            let split = slots.compactMap { $0 }
            completion(split.isEmpty ? [combined] : split)
        }
    }

    private func currentHourEntry(_ hourKey: String, clientFilter: String?) -> HourlyJSON.Entry? {
        var arguments = ["hourly", "--today", "--json", "--hide-zero", "--no-spinner"]
        if let clientFilter {
            arguments += ["-c", clientFilter]
        }
        guard let output = try? run(arguments) else { return nil }
        let trimmed = trimmingLeadingNoise(output)
        guard let json = try? JSONDecoder().decode(HourlyJSON.self, from: trimmed) else { return nil }
        return json.entries.first { $0.hour == hourKey && $0.tokens > 0 }
    }

    /// GLM_API_KEY / ZAI_API_KEY from the environment, else the key zcode itself
    /// uses (~/.zcode/cli/config.json), so no manual setup is required.
    private func resolveAPIKey() -> String? {
        let env = environmentProvider()
        for key in ["GLM_API_KEY", "ZAI_API_KEY"] {
            if let value = env[key], !value.isEmpty {
                return value
            }
        }
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".zcode/cli/config.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = json["model"] as? [String: Any],
              let main = model["main"] as? [String: Any],
              let key = main["apiKey"] as? String, !key.isEmpty else {
            return nil
        }
        return key
    }

    // MARK: - Process plumbing

    func configureProcess(
        _ process: Process,
        argv: [String],
        extraEnvironment: [String: String]
    ) {
        process.executableURL = URL(filePath: argv[0])
        process.arguments = Array(argv.dropFirst())
        // A login-item launch gets PATH=/usr/bin:/bin:/usr/sbin:/sbin; tokscale
        // is a `#!/usr/bin/env node` script, so the shebang can't resolve unless
        // its own bin dir (where node lives) is prepended to PATH.
        var environment = ProcessInfo.processInfo.environment
        let rawBinDir = URL(filePath: argv[0]).deletingLastPathComponent().path(percentEncoded: false)
        let binDir = rawBinDir.count > 1 && rawBinDir.hasSuffix("/") ? String(rawBinDir.dropLast()) : rawBinDir
        let inheritedPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !inheritedPath.split(separator: ":").contains(Substring(binDir)) {
            environment["PATH"] = binDir + ":" + inheritedPath
        }
        for (key, value) in extraEnvironment {
            environment[key] = value
        }
        process.environment = environment
    }

    private func run(
        _ arguments: [String],
        extraEnvironment: [String: String] = [:],
        timeout: TimeInterval = 30
    ) throws -> Data {
        let argv = try launchArguments(for: arguments)
        do {
            return try runCommand(
                argv: argv,
                extraEnvironment: extraEnvironment,
                timeout: timeout,
                toolLabel: "tokscale"
            )
        } catch let error as TokscaleError {
            throw error
        } catch {
            // Cached path can go stale (e.g. node version bump); invalidate cache and retry once.
            invalidateBinary(for: .tokscale)

            let retry = try launchArguments(for: arguments)
            return try runCommand(
                argv: retry,
                extraEnvironment: extraEnvironment,
                timeout: timeout,
                toolLabel: "tokscale"
            )
        }
    }

    private func runCommand(
        argv: [String],
        extraEnvironment: [String: String],
        timeout: TimeInterval,
        toolLabel: String
    ) throws -> Data {
        if let commandRunner {
            return try commandRunner(argv, extraEnvironment, timeout, toolLabel)
        }
        let process = Process()
        configureProcess(process, argv: argv, extraEnvironment: extraEnvironment)

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()

        let timeoutLock = NSLock()
        var timedOut = false
        let pid = process.processIdentifier
        let killItem = DispatchWorkItem {
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
            timeoutLock.lock()
            timedOut = true
            timeoutLock.unlock()
            if process.isRunning {
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: killItem)
            }
        }
        timer.resume()

        var errData = Data()
        let errGroup = DispatchGroup()
        errGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = (try? stderr.fileHandleForReading.readToEnd()) ?? Data()
            errGroup.leave()
        }

        var out = Data()
        var stdoutError: Error?
        do {
            out = try stdout.fileHandleForReading.readToEnd() ?? Data()
        } catch {
            stdoutError = error
        }
        errGroup.wait()
        process.waitUntilExit()
        timer.cancel()
        killItem.cancel()

        timeoutLock.lock()
        let didTimeOut = timedOut
        timeoutLock.unlock()

        if didTimeOut {
            throw TokscaleError.executionFailed(exitCode: -1, message: "\(toolLabel) timed out after \(Int(timeout))s")
        }
        if let stdoutError {
            throw stdoutError
        }
        guard process.terminationStatus == 0 else {
            throw TokscaleError.executionFailed(
                exitCode: process.terminationStatus,
                message: String(decoding: errData, as: UTF8.self)
            )
        }
        return out
    }

    func launchArguments(for arguments: [String]) throws -> [String] {
        if let binary = resolveBinary(for: .tokscale) { return [binary] + arguments }
        throw TokscaleError.binaryNotFound
    }

    private func candidatePaths(for tool: CLITool) -> [String] {
        switch tool {
        case .tokscale: return tokscaleCandidatePaths
        case .omp: return ompCandidatePaths
        case .agy: return agyCandidatePaths
        }
    }

    func resolveBinary(for tool: CLITool) -> String? {
        pathLock.lock()
        let cached = cachedBinaries[tool]
        pathLock.unlock()
        if let cached, isExecutableFile(cached) {
            return cached
        }
        if let saved = userDefaults.string(forKey: tool.defaultsKey),
           isExecutableFile(saved) {
            pathLock.lock()
            cachedBinaries[tool] = saved
            negativeLookupTimestamps.removeValue(forKey: tool)
            pathLock.unlock()
            return saved
        }

        let found: String?
        if let candidate = candidatePaths(for: tool).first(where: { isExecutableFile($0) }) {
            found = candidate
        } else if isNegativelyCached(tool) {
            return nil
        } else {
            found = shellWhichProvider(tool.command)
        }
        guard let found else {
            recordNegativeLookup(tool)
            return nil
        }

        pathLock.lock()
        cachedBinaries[tool] = found
        negativeLookupTimestamps.removeValue(forKey: tool)
        pathLock.unlock()
        userDefaults.set(found, forKey: tool.defaultsKey)
        return found
    }

    private func isNegativelyCached(_ tool: CLITool) -> Bool {
        guard negativeCacheTTL > 0 else { return false }
        let currentTime = now()
        pathLock.lock()
        defer { pathLock.unlock() }
        guard let failedAt = negativeLookupTimestamps[tool] else { return false }
        let elapsed = currentTime.timeIntervalSince(failedAt)
        if elapsed >= 0 && elapsed < negativeCacheTTL {
            return true
        }
        negativeLookupTimestamps.removeValue(forKey: tool)
        return false
    }

    private func recordNegativeLookup(_ tool: CLITool) {
        guard negativeCacheTTL > 0 else { return }
        let timestamp = now()
        pathLock.lock()
        negativeLookupTimestamps[tool] = timestamp
        pathLock.unlock()
    }

    private func invalidateBinary(for tool: CLITool) {
        userDefaults.removeObject(forKey: tool.defaultsKey)
        pathLock.lock()
        cachedBinaries[tool] = nil
        negativeLookupTimestamps.removeValue(forKey: tool)
        pathLock.unlock()
    }

    private func refreshBinaryAfterFailure(for tool: CLITool) -> String? {
        invalidateBinary(for: tool)
        return resolveBinary(for: tool)
    }

    private static func shellWhich(_ command: String) -> String? {
        guard let data = LoginShellRunner.run("command -v \(command)", timeout: 8) else {
            return nil
        }
        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") }
        return lines.last(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func trimmingLeadingNoise(_ data: Data) -> Data {
        let candidates = [
            data.firstIndex(of: UInt8(ascii: "{")),
            data.firstIndex(of: UInt8(ascii: "[")),
        ].compactMap { $0 }
        guard let start = candidates.min() else { return data }
        return Data(data[start...])
    }
}
