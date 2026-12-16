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
    private static let defaultsKey = "tokscalePath"
    private static let ompDefaultsKey = "ompPath"
    private static let agyDefaultsKey = "agyPath"
    private static let tokscaleNegativeCacheKey = "tokscale"
    private static let ompNegativeCacheKey = "omp"
    private static let agyNegativeCacheKey = "agy"
    private static let npxNegativeCacheKey = "npx"

    private let graphQueue = DispatchQueue(label: "zmeter.tokscale.graph", qos: .utility)
    private let quotaQueue = DispatchQueue(label: "zmeter.tokscale.quota", qos: .utility)
    private let hourlyQueue = DispatchQueue(label: "zmeter.tokscale.hourly", qos: .utility)
    private let userDefaults: UserDefaults
    private let negativeCacheTTL: TimeInterval
    private let now: () -> Date
    private let shellWhichHandler: (String) -> String?
    private let isExecutableFile: (String) -> Bool
    private let fileExists: (String) -> Bool
    private let pathLock = NSLock()
    private var cachedBinary: String?
    private var cachedNpx: (node: String, cli: String)?
    private var cachedOmpBinary: String?
    private var cachedAgyBinary: String?
    private var negativeLookupTimestamps: [String: Date] = [:]

    init(
        userDefaults: UserDefaults = .standard,
        negativeCacheTTL: TimeInterval = 900,
        now: @escaping () -> Date = Date.init,
        shellWhich: ((String) -> String?)? = nil,
        isExecutableFile: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.userDefaults = userDefaults
        self.negativeCacheTTL = negativeCacheTTL
        self.now = now
        self.shellWhichHandler = shellWhich ?? Self.defaultShellWhich
        self.isExecutableFile = isExecutableFile
        self.fileExists = fileExists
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
                guard let ompBinary = resolveOmp() else { return }
                ompResult = fetchOmpQuota(binary: ompBinary)
            }

            group.enter()
            concurrent.async { [self] in
                defer { group.leave() }
                guard let agyBinary = resolveAgy() else { return }
                agyQuota = fetchAgyQuota(binary: agyBinary)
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

    private func fetchOmpQuota(binary: String) -> OmpUsageParser.ParsedResult? {
        do {
            let output = try runCommand(
                argv: [binary, "usage", "--json"],
                extraEnvironment: [:],
                timeout: 12,
                toolLabel: "omp"
            )
            let trimmed = trimmingLeadingNoise(output)
            return try? OmpUsageParser.parse(data: trimmed)
        } catch {
            if let retryBinary = refreshOmpBinaryAfterFailure() {
                guard let output = try? runCommand(
                    argv: [retryBinary, "usage", "--json"],
                    extraEnvironment: [:],
                    timeout: 12,
                    toolLabel: "omp"
                ) else { return nil }
                let trimmed = trimmingLeadingNoise(output)
                return try? OmpUsageParser.parse(data: trimmed)
            }
            return nil
        }
    }

    private func fetchAgyQuota(binary: String) -> ProviderQuota? {
        do {
            let output = try runCommand(
                argv: [binary, "usage", "--json"],
                extraEnvironment: [:],
                timeout: 12,
                toolLabel: "agy"
            )
            let trimmed = trimmingLeadingNoise(output)
            return try? AgyUsageParser.parse(data: trimmed)
        } catch {
            if let retryBinary = refreshAgyBinaryAfterFailure() {
                guard let output = try? runCommand(
                    argv: [retryBinary, "usage", "--json"],
                    extraEnvironment: [:],
                    timeout: 12,
                    toolLabel: "agy"
                ) else { return nil }
                let trimmed = trimmingLeadingNoise(output)
                return try? AgyUsageParser.parse(data: trimmed)
            }
            return nil
        }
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
        let env = ProcessInfo.processInfo.environment
        for key in ["GLM_API_KEY", "ZAI_API_KEY"] {
            if let value = env[key], !value.isEmpty {
                return value
            }
        }
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".zcode/cli/config.json")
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

    private func configureProcess(
        _ process: Process,
        argv: [String],
        extraEnvironment: [String: String]
    ) {
        process.executableURL = URL(fileURLWithPath: argv[0])
        process.arguments = Array(argv.dropFirst())
        // A login-item launch gets PATH=/usr/bin:/bin:/usr/sbin:/sbin; tokscale
        // is a `#!/usr/bin/env node` script, so the shebang can't resolve unless
        // its own bin dir (where node lives) is prepended to PATH.
        var environment = ProcessInfo.processInfo.environment
        let binDir = URL(fileURLWithPath: argv[0]).deletingLastPathComponent().path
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
            // Cached path can go stale (e.g. node version bump); invalidate both caches and retry once.
            userDefaults.removeObject(forKey: Self.defaultsKey)
            pathLock.lock()
            cachedBinary = nil
            cachedNpx = nil
            negativeLookupTimestamps.removeValue(forKey: Self.tokscaleNegativeCacheKey)
            negativeLookupTimestamps.removeValue(forKey: Self.npxNegativeCacheKey)
            pathLock.unlock()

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
            errData = stderr.fileHandleForReading.readDataToEndOfFile()
            errGroup.leave()
        }

        let out = stdout.fileHandleForReading.readDataToEndOfFile()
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
        guard process.terminationStatus == 0 else {
            throw TokscaleError.executionFailed(
                exitCode: process.terminationStatus,
                message: String(decoding: errData, as: UTF8.self)
            )
        }
        return out
    }

    func launchArguments(for arguments: [String]) throws -> [String] {
        if let binary = resolveTokscale() { return [binary] + arguments }
        if let npx = resolveNpxFallback() { return [npx.node, npx.cli, "-y", "tokscale@latest"] + arguments }
        throw TokscaleError.binaryNotFound
    }

    func resolveTokscale() -> String? {
        pathLock.lock()
        let cached = cachedBinary
        pathLock.unlock()
        if let cached, isExecutableFile(cached) {
            return cached
        }
        if let saved = userDefaults.string(forKey: Self.defaultsKey),
           isExecutableFile(saved) {
            pathLock.lock()
            cachedBinary = saved
            negativeLookupTimestamps.removeValue(forKey: Self.tokscaleNegativeCacheKey)
            pathLock.unlock()
            return saved
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let standardCandidates = [
            "/opt/homebrew/bin/tokscale",
            "/usr/local/bin/tokscale",
            home + "/.npm-global/bin/tokscale",
            home + "/.volta/bin/tokscale",
        ]
        let found: String?
        if let candidate = standardCandidates.first(where: { isExecutableFile($0) }) {
            found = candidate
        } else if isNegativelyCached(Self.tokscaleNegativeCacheKey) {
            return nil
        } else {
            found = shellWhich("tokscale")
        }
        guard let found else {
            recordNegativeLookup(Self.tokscaleNegativeCacheKey)
            return nil
        }

        pathLock.lock()
        cachedBinary = found
        negativeLookupTimestamps.removeValue(forKey: Self.tokscaleNegativeCacheKey)
        pathLock.unlock()
        userDefaults.set(found, forKey: Self.defaultsKey)
        return found
    }

    func resolveOmp() -> String? {
        pathLock.lock()
        let cached = cachedOmpBinary
        pathLock.unlock()
        if let cached, isExecutableFile(cached) {
            return cached
        }
        if let saved = userDefaults.string(forKey: Self.ompDefaultsKey),
           isExecutableFile(saved) {
            pathLock.lock()
            cachedOmpBinary = saved
            negativeLookupTimestamps.removeValue(forKey: Self.ompNegativeCacheKey)
            pathLock.unlock()
            return saved
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/omp",
            "/usr/local/bin/omp",
            home + "/bin/omp",
            home + "/.local/bin/omp",
            home + "/.bun/bin/omp",
        ]
        let found: String?
        if let candidate = candidates.first(where: { isExecutableFile($0) }) {
            found = candidate
        } else if isNegativelyCached(Self.ompNegativeCacheKey) {
            return nil
        } else {
            found = shellWhich("omp")
        }
        guard let found else {
            recordNegativeLookup(Self.ompNegativeCacheKey)
            return nil
        }

        pathLock.lock()
        cachedOmpBinary = found
        negativeLookupTimestamps.removeValue(forKey: Self.ompNegativeCacheKey)
        pathLock.unlock()
        userDefaults.set(found, forKey: Self.ompDefaultsKey)
        return found
    }

    private func refreshOmpBinaryAfterFailure() -> String? {
        userDefaults.removeObject(forKey: Self.ompDefaultsKey)
        pathLock.lock()
        cachedOmpBinary = nil
        negativeLookupTimestamps.removeValue(forKey: Self.ompNegativeCacheKey)
        pathLock.unlock()
        return resolveOmp()
    }

    func resolveAgy() -> String? {
        pathLock.lock()
        let cached = cachedAgyBinary
        pathLock.unlock()
        if let cached, isExecutableFile(cached) {
            return cached
        }
        if let saved = userDefaults.string(forKey: Self.agyDefaultsKey),
           isExecutableFile(saved) {
            pathLock.lock()
            cachedAgyBinary = saved
            negativeLookupTimestamps.removeValue(forKey: Self.agyNegativeCacheKey)
            pathLock.unlock()
            return saved
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home + "/.local/bin/agy",
            home + "/bin/agy",
        ]
        let found: String?
        if let candidate = candidates.first(where: { isExecutableFile($0) }) {
            found = candidate
        } else if isNegativelyCached(Self.agyNegativeCacheKey) {
            return nil
        } else {
            found = shellWhich("agy")
        }
        guard let found else {
            recordNegativeLookup(Self.agyNegativeCacheKey)
            return nil
        }

        pathLock.lock()
        cachedAgyBinary = found
        negativeLookupTimestamps.removeValue(forKey: Self.agyNegativeCacheKey)
        pathLock.unlock()
        userDefaults.set(found, forKey: Self.agyDefaultsKey)
        return found
    }

    private func refreshAgyBinaryAfterFailure() -> String? {
        userDefaults.removeObject(forKey: Self.agyDefaultsKey)
        pathLock.lock()
        cachedAgyBinary = nil
        negativeLookupTimestamps.removeValue(forKey: Self.agyNegativeCacheKey)
        pathLock.unlock()
        return resolveAgy()
    }

    /// Last-resort path when the global binary is missing: run via node + npx.
    func resolveNpxFallback() -> (node: String, cli: String)? {
        pathLock.lock()
        let cached = cachedNpx
        pathLock.unlock()
        if let cached, isExecutableFile(cached.node), fileExists(cached.cli) {
            return cached
        }

        if isNegativelyCached(Self.npxNegativeCacheKey) {
            return nil
        }

        guard let node = shellWhich("node"), let npx = shellWhich("npx") else {
            recordNegativeLookup(Self.npxNegativeCacheKey)
            return nil
        }
        let cli = URL(fileURLWithPath: npx)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("lib/node_modules/npm/bin/npx-cli.js")
            .path
        guard fileExists(cli) else {
            recordNegativeLookup(Self.npxNegativeCacheKey)
            return nil
        }

        pathLock.lock()
        cachedNpx = (node, cli)
        negativeLookupTimestamps.removeValue(forKey: Self.npxNegativeCacheKey)
        pathLock.unlock()
        return (node, cli)
    }

    private func isNegativelyCached(_ tool: String) -> Bool {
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

    private func recordNegativeLookup(_ tool: String) {
        guard negativeCacheTTL > 0 else { return }
        let timestamp = now()
        pathLock.lock()
        negativeLookupTimestamps[tool] = timestamp
        pathLock.unlock()
    }

    private func shellWhich(_ command: String) -> String? {
        shellWhichHandler(command)
    }

    private static func defaultShellWhich(_ command: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-c", "command -v \(command)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        let pid = process.processIdentifier
        let killItem = DispatchWorkItem {
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
        let timeoutItem = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: killItem)
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8, execute: timeoutItem)

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeoutItem.cancel()
        killItem.cancel()

        guard process.terminationStatus == 0 else { return nil }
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
