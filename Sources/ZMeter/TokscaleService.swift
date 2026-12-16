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

enum QuotaSource: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case tokscale
    case omp
    case agy

    var displayName: String {
        rawValue
    }
}

enum QuotaErrorCategory: String, Codable, Equatable, Sendable {
    case binaryNotFound = "binary_not_found"
    case authExpired = "auth_expired"
    case timeout = "timeout"
    case executionFailed = "execution_failed"
    case invalidOutput = "invalid_output"
    case unknown = "unknown"

    func shortLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .binaryNotFound:
            return L("CLI not found", chinese: chinese)
        case .authExpired:
            return L("expired credentials", chinese: chinese)
        case .timeout:
            return L("timed out", chinese: chinese)
        case .executionFailed:
            return L("command failed", chinese: chinese)
        case .invalidOutput:
            return L("invalid output", chinese: chinese)
        case .unknown:
            return L("fetch error", chinese: chinese)
        }
    }

    static func categorize(_ error: Error) -> (category: QuotaErrorCategory, exitCode: Int32?, message: String) {
        if let tokError = error as? TokscaleError {
            switch tokError {
            case .binaryNotFound:
                return (.binaryNotFound, nil, tokError.localizedDescription)
            case .invalidOutput:
                return (.invalidOutput, nil, tokError.localizedDescription)
            case .executionFailed(let code, let rawMessage):
                let cleaned = ZMeterLogger.redact(rawMessage.trimmingCharacters(in: .whitespacesAndNewlines))
                let lower = cleaned.lowercased()
                if code == -1 || lower.contains("timed out") || lower.contains("timeout") {
                    return (.timeout, code, cleaned)
                }
                let isAuth = code == 401
                    || code == 403
                    || lower.contains("401")
                    || lower.contains("403")
                    || lower.contains("unauthorized")
                    || lower.contains("forbidden")
                    || lower.contains("expired")
                    || lower.contains("invalid api key")
                    || lower.contains("invalid_api_key")
                    || lower.contains("credentials")
                    || lower.contains("not logged in")
                if isAuth {
                    return (.authExpired, code, cleaned)
                }
                return (.executionFailed, code, cleaned)
            }
        }
        return (.unknown, nil, ZMeterLogger.redact(error.localizedDescription))
    }
}

struct SourceHealth: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Equatable, Sendable {
        case healthy
        case failed
        case notInstalled = "not_installed"
    }

    var id: String { source.rawValue }
    let source: QuotaSource
    let status: Status
    let timestamp: Date
    let errorCategory: QuotaErrorCategory?
    let exitCode: Int32?
    let message: String?

    static func healthy(source: QuotaSource, at date: Date = Date()) -> SourceHealth {
        SourceHealth(
            source: source,
            status: .healthy,
            timestamp: date,
            errorCategory: nil,
            exitCode: nil,
            message: nil
        )
    }

    static func notInstalled(source: QuotaSource, at date: Date = Date()) -> SourceHealth {
        SourceHealth(
            source: source,
            status: .notInstalled,
            timestamp: date,
            errorCategory: nil,
            exitCode: nil,
            message: nil
        )
    }

    static func failed(source: QuotaSource, error: Error, at date: Date = Date()) -> SourceHealth {
        let info = QuotaErrorCategory.categorize(error)
        let trimmed = info.message.isEmpty ? nil : String(info.message.prefix(200))
        return SourceHealth(
            source: source,
            status: .failed,
            timestamp: date,
            errorCategory: info.category,
            exitCode: info.exitCode,
            message: trimmed
        )
    }

    func summaryText(chinese: Bool = prefersChinese) -> String {
        guard status == .failed else {
            return "\(source.displayName): \(status.rawValue)"
        }
        let category = errorCategory ?? .unknown
        let reason = category.shortLabel(chinese: chinese)
        var detailParts: [String] = []
        if let exitCode, exitCode > 0 {
            detailParts.append(chinese ? "退出码 \(exitCode)" : "exit \(exitCode)")
        }
        detailParts.append(reason)
        let detail = detailParts.joined(separator: " · ")
        return chinese
            ? "\(source.displayName) 获取失败（\(detail)）"
            : "\(source.displayName) failed (\(detail))"
    }
}

struct QuotaHealthState: Equatable, Sendable {
    var sources: [SourceHealth] = []
    var isStale: Bool = false
    var isDismissed: Bool = false

    var failedSources: [SourceHealth] {
        sources.filter { $0.status == .failed }
    }

    var hasFailure: Bool {
        !failedSources.isEmpty
    }

    var isDegraded: Bool {
        isStale || hasFailure
    }

    var primaryFailure: SourceHealth? {
        failedSources.first
    }

    func failureSummary(chinese: Bool = prefersChinese) -> String {
        let parts = failedSources.map { $0.summaryText(chinese: chinese) }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        return L("Quota data may be outdated", chinese: chinese)
    }

    static func staleAgeLabel(since date: Date?, now: Date = Date(), chinese: Bool = prefersChinese) -> String? {
        guard let date else { return nil }
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        let minutes = elapsed / 60
        if minutes < 1 {
            return chinese ? "刚刚" : "just now"
        }
        if minutes < 60 {
            return chinese ? "\(minutes)m前" : "\(minutes)m ago"
        }
        let hours = minutes / 60
        if hours < 24 {
            return chinese ? "\(hours)h前" : "\(hours)h ago"
        }
        let days = hours / 24
        return chinese ? "\(days)d前" : "\(days)d ago"
    }
}

struct QuotaFetchFailure: Error, LocalizedError {
    let underlying: Error
    let sourceHealth: [SourceHealth]

    var errorDescription: String? {
        underlying.localizedDescription
    }
}

struct QuotaFetchResult: Equatable {
    let quotas: [ProviderQuota]
    /// Display names for OAuth accounts detected by `omp` with no live quota data (no PII).
    let unavailableProviders: [String]
    /// Per-source health entries (`tokscale`, `omp`, `agy`) recorded on this refresh cycle.
    let sourceHealth: [SourceHealth]

    init(
        quotas: [ProviderQuota],
        unavailableProviders: [String],
        sourceHealth: [SourceHealth] = []
    ) {
        self.quotas = quotas
        self.unavailableProviders = unavailableProviders
        self.sourceHealth = sourceHealth
    }
}

/// Runs the tokscale CLI (and optionally `omp usage` / `agy usage`) and converts JSON into app models.
/// GUI apps get a minimal PATH, so binaries are resolved via common install
/// locations first and otherwise through a login shell, then cached in UserDefaults.
final class TokscaleService {
    private static let defaultsKey = "tokscalePath"
    private static let ompDefaultsKey = "ompPath"
    private static let agyDefaultsKey = "agyPath"

    private let graphQueue = DispatchQueue(label: "zmeter.tokscale.graph", qos: .utility)
    private let quotaQueue = DispatchQueue(label: "zmeter.tokscale.quota", qos: .utility)
    private let hourlyQueue = DispatchQueue(label: "zmeter.tokscale.hourly", qos: .utility)
    private let pathLock = NSLock()
    private var cachedBinary: String?
    private var cachedNpx: (node: String, cli: String)?
    private var cachedOmpBinary: String?
    private var cachedAgyBinary: String?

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
            var ompResult: Result<OmpUsageParser.ParsedResult, TokscaleError>?
            var agyResult: Result<ProviderQuota?, TokscaleError>?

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

            if let ompBinary = resolveOmp() {
                group.enter()
                concurrent.async { [self] in
                    defer { group.leave() }
                    ompResult = fetchOmpQuota(binary: ompBinary)
                }
            }

            if let agyBinary = resolveAgy() {
                group.enter()
                concurrent.async { [self] in
                    defer { group.leave() }
                    agyResult = fetchAgyQuota(binary: agyBinary)
                }
            }

            group.wait()

            let assembled = Self.assembleQuotaResult(
                tokscaleResult: tokscaleResult,
                ompResult: ompResult,
                agyResult: agyResult
            )
            completion(assembled)
        }
    }

    static func assembleQuotaResult(
        tokscaleResult: Result<[ProviderQuota], Error>,
        ompResult: Result<OmpUsageParser.ParsedResult, TokscaleError>?,
        agyResult: Result<ProviderQuota?, TokscaleError>?,
        at now: Date = Date(),
        logger: ZMeterLogger = .shared
    ) -> Result<QuotaFetchResult, Error> {
        var sourceHealth: [SourceHealth] = []

        let tokQuotas: [ProviderQuota]
        let tokError: Error?
        switch tokscaleResult {
        case .success(let quotas):
            tokQuotas = quotas
            tokError = nil
            sourceHealth.append(.healthy(source: .tokscale, at: now))
        case .failure(let error):
            tokQuotas = []
            tokError = error
            let health = SourceHealth.failed(source: .tokscale, error: error, at: now)
            sourceHealth.append(health)
            logger.error(
                health.summaryText(chinese: false),
                category: "quota",
                stage: "tokscale",
                code: health.exitCode,
                metadata: [
                    "source": QuotaSource.tokscale.rawValue,
                    "category": health.errorCategory?.rawValue ?? QuotaErrorCategory.unknown.rawValue,
                    "detail": health.message ?? "",
                ]
            )
        }

        let ompQuotas: [ProviderQuota]
        let ompUnavailable: [String]
        switch ompResult {
        case .some(.success(let parsed)):
            ompQuotas = parsed.quotas
            ompUnavailable = parsed.unavailableProviders
            sourceHealth.append(.healthy(source: .omp, at: now))
        case .some(.failure(let error)):
            ompQuotas = []
            ompUnavailable = []
            let health = SourceHealth.failed(source: .omp, error: error, at: now)
            sourceHealth.append(health)
            logger.error(
                health.summaryText(chinese: false),
                category: "quota",
                stage: "omp",
                code: health.exitCode,
                metadata: [
                    "source": QuotaSource.omp.rawValue,
                    "category": health.errorCategory?.rawValue ?? QuotaErrorCategory.unknown.rawValue,
                    "detail": health.message ?? "",
                ]
            )
        case .none:
            ompQuotas = []
            ompUnavailable = []
            sourceHealth.append(.notInstalled(source: .omp, at: now))
        }

        let agyQuotas: [ProviderQuota]
        switch agyResult {
        case .some(.success(let quota)):
            agyQuotas = quota.map { [$0] } ?? []
            sourceHealth.append(.healthy(source: .agy, at: now))
        case .some(.failure(let error)):
            agyQuotas = []
            let health = SourceHealth.failed(source: .agy, error: error, at: now)
            sourceHealth.append(health)
            logger.error(
                health.summaryText(chinese: false),
                category: "quota",
                stage: "agy",
                code: health.exitCode,
                metadata: [
                    "source": QuotaSource.agy.rawValue,
                    "category": health.errorCategory?.rawValue ?? QuotaErrorCategory.unknown.rawValue,
                    "detail": health.message ?? "",
                ]
            )
        case .none:
            agyQuotas = []
            sourceHealth.append(.notInstalled(source: .agy, at: now))
        }

        if let tokError {
            if !ompQuotas.isEmpty || !agyQuotas.isEmpty || !ompUnavailable.isEmpty {
                let merged = QuotaParser.merge(tokscale: [], omp: ompQuotas, agy: agyQuotas)
                let liveKeys = Set(merged.map(\.canonicalKey))
                let unavailable = ompUnavailable.filter { !liveKeys.contains(QuotaParser.canonicalKey(for: $0)) }
                return .success(QuotaFetchResult(
                    quotas: merged,
                    unavailableProviders: unavailable,
                    sourceHealth: sourceHealth
                ))
            }
            return .failure(QuotaFetchFailure(underlying: tokError, sourceHealth: sourceHealth))
        }

        let merged = QuotaParser.merge(tokscale: tokQuotas, omp: ompQuotas, agy: agyQuotas)
        let liveKeys = Set(merged.map(\.canonicalKey))
        let unavailable = ompUnavailable.filter { !liveKeys.contains(QuotaParser.canonicalKey(for: $0)) }
        return .success(QuotaFetchResult(
            quotas: merged,
            unavailableProviders: unavailable,
            sourceHealth: sourceHealth
        ))
    }

    private func fetchOmpQuota(binary: String) -> Result<OmpUsageParser.ParsedResult, TokscaleError> {
        do {
            let output = try runCommand(
                argv: [binary, "usage", "--json"],
                extraEnvironment: [:],
                timeout: 12,
                toolLabel: "omp"
            )
            let trimmed = trimmingLeadingNoise(output)
            guard let parsed = try? OmpUsageParser.parse(data: trimmed) else {
                return .failure(.invalidOutput)
            }
            return .success(parsed)
        } catch let initialError {
            if let retryBinary = refreshOmpBinaryAfterFailure() {
                do {
                    let output = try runCommand(
                        argv: [retryBinary, "usage", "--json"],
                        extraEnvironment: [:],
                        timeout: 12,
                        toolLabel: "omp"
                    )
                    let trimmed = trimmingLeadingNoise(output)
                    guard let parsed = try? OmpUsageParser.parse(data: trimmed) else {
                        return .failure(.invalidOutput)
                    }
                    return .success(parsed)
                } catch let retryError {
                    return .failure(Self.asTokscaleError(retryError))
                }
            }
            return .failure(Self.asTokscaleError(initialError))
        }
    }

    private func fetchAgyQuota(binary: String) -> Result<ProviderQuota?, TokscaleError> {
        do {
            let output = try runCommand(
                argv: [binary, "usage", "--json"],
                extraEnvironment: [:],
                timeout: 12,
                toolLabel: "agy"
            )
            let trimmed = trimmingLeadingNoise(output)
            do {
                let parsed = try AgyUsageParser.parse(data: trimmed)
                return .success(parsed)
            } catch {
                return .failure(.invalidOutput)
            }
        } catch let initialError {
            if let retryBinary = refreshAgyBinaryAfterFailure() {
                do {
                    let output = try runCommand(
                        argv: [retryBinary, "usage", "--json"],
                        extraEnvironment: [:],
                        timeout: 12,
                        toolLabel: "agy"
                    )
                    let trimmed = trimmingLeadingNoise(output)
                    do {
                        let parsed = try AgyUsageParser.parse(data: trimmed)
                        return .success(parsed)
                    } catch {
                        return .failure(.invalidOutput)
                    }
                } catch let retryError {
                    return .failure(Self.asTokscaleError(retryError))
                }
            }
            return .failure(Self.asTokscaleError(initialError))
        }
    }

    private static func asTokscaleError(_ error: Error) -> TokscaleError {
        if let tokError = error as? TokscaleError {
            return tokError
        }
        return .executionFailed(exitCode: -1, message: error.localizedDescription)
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
        let output: Data
        do {
            output = try run(arguments)
        } catch {
            let info = QuotaErrorCategory.categorize(error)
            ZMeterLogger.shared.warning(
                "Hourly query failed: \(info.message)",
                category: "hourly",
                stage: "exec",
                code: info.exitCode,
                metadata: clientFilter.map { ["client": $0] }
            )
            return nil
        }
        let trimmed = trimmingLeadingNoise(output)
        do {
            let json = try JSONDecoder().decode(HourlyJSON.self, from: trimmed)
            return json.entries.first { $0.hour == hourKey && $0.tokens > 0 }
        } catch {
            ZMeterLogger.shared.warning(
                "Hourly JSON decode failed: \(error.localizedDescription)",
                category: "hourly",
                stage: "decode",
                metadata: clientFilter.map { ["client": $0] }
            )
            return nil
        }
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
            pathLock.lock()
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
            cachedBinary = nil
            cachedNpx = nil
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

    private func launchArguments(for arguments: [String]) throws -> [String] {
        if let binary = resolveTokscale() { return [binary] + arguments }
        if let npx = resolveNpxFallback() { return [npx.node, npx.cli, "-y", "tokscale@latest"] + arguments }
        throw TokscaleError.binaryNotFound
    }

    private func resolveTokscale() -> String? {
        pathLock.lock()
        if let cached = cachedBinary, FileManager.default.isExecutableFile(atPath: cached) {
            pathLock.unlock()
            return cached
        }
        if let saved = UserDefaults.standard.string(forKey: Self.defaultsKey),
           FileManager.default.isExecutableFile(atPath: saved) {
            cachedBinary = saved
            pathLock.unlock()
            return saved
        }
        pathLock.unlock()

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let standardCandidates = [
            "/opt/homebrew/bin/tokscale",
            "/usr/local/bin/tokscale",
            home + "/.npm-global/bin/tokscale",
            home + "/.volta/bin/tokscale",
        ]
        let found = standardCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            ?? shellWhich("tokscale")
        guard let found else { return nil }

        pathLock.lock()
        cachedBinary = found
        UserDefaults.standard.set(found, forKey: Self.defaultsKey)
        pathLock.unlock()
        return found
    }

    private func resolveOmp() -> String? {
        pathLock.lock()
        if let cached = cachedOmpBinary, FileManager.default.isExecutableFile(atPath: cached) {
            pathLock.unlock()
            return cached
        }
        if let saved = UserDefaults.standard.string(forKey: Self.ompDefaultsKey),
           FileManager.default.isExecutableFile(atPath: saved) {
            cachedOmpBinary = saved
            pathLock.unlock()
            return saved
        }
        pathLock.unlock()

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/omp",
            "/usr/local/bin/omp",
            home + "/bin/omp",
            home + "/.local/bin/omp",
            home + "/.bun/bin/omp",
        ]
        let found = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            ?? shellWhich("omp")
        guard let found else { return nil }

        pathLock.lock()
        cachedOmpBinary = found
        UserDefaults.standard.set(found, forKey: Self.ompDefaultsKey)
        pathLock.unlock()
        return found
    }

    private func refreshOmpBinaryAfterFailure() -> String? {
        pathLock.lock()
        UserDefaults.standard.removeObject(forKey: Self.ompDefaultsKey)
        cachedOmpBinary = nil
        pathLock.unlock()
        return resolveOmp()
    }

    private func resolveAgy() -> String? {
        pathLock.lock()
        if let cached = cachedAgyBinary, FileManager.default.isExecutableFile(atPath: cached) {
            pathLock.unlock()
            return cached
        }
        if let saved = UserDefaults.standard.string(forKey: Self.agyDefaultsKey),
           FileManager.default.isExecutableFile(atPath: saved) {
            cachedAgyBinary = saved
            pathLock.unlock()
            return saved
        }
        pathLock.unlock()

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home + "/.local/bin/agy",
            home + "/bin/agy",
        ]
        let found = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            ?? shellWhich("agy")
        guard let found else { return nil }

        pathLock.lock()
        cachedAgyBinary = found
        UserDefaults.standard.set(found, forKey: Self.agyDefaultsKey)
        pathLock.unlock()
        return found
    }

    private func refreshAgyBinaryAfterFailure() -> String? {
        pathLock.lock()
        UserDefaults.standard.removeObject(forKey: Self.agyDefaultsKey)
        cachedAgyBinary = nil
        pathLock.unlock()
        return resolveAgy()
    }

    /// Last-resort path when the global binary is missing: run via node + npx.
    private func resolveNpxFallback() -> (node: String, cli: String)? {
        pathLock.lock()
        if let cached = cachedNpx, FileManager.default.isExecutableFile(atPath: cached.node) {
            pathLock.unlock()
            return cached
        }
        pathLock.unlock()

        guard let node = shellWhich("node"), let npx = shellWhich("npx") else { return nil }
        let cli = URL(fileURLWithPath: npx)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("lib/node_modules/npm/bin/npx-cli.js")
            .path
        guard FileManager.default.fileExists(atPath: cli) else { return nil }

        pathLock.lock()
        cachedNpx = (node, cli)
        pathLock.unlock()
        return (node, cli)
    }

    private func shellWhich(_ command: String) -> String? {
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
