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

/// Where the active Z.ai / Zhipu GLM API key was resolved from.
enum APIKeySource: String, Equatable {
    case keychain
    case environment
    case localConfig
    case none

    func displayLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .keychain:
            return L("Keychain", chinese: chinese)
        case .environment:
            return L("Environment", chinese: chinese)
        case .localConfig:
            return L("Local Config", chinese: chinese)
        case .none:
            return L("Not configured", chinese: chinese)
        }
    }
}

/// Snapshot of local CLI and credential prerequisites needed by ZMeter.
struct PrerequisiteStatus: Equatable {
    let tokscalePath: String?
    let hasNpx: Bool
    let ompPath: String?
    let apiKeySource: APIKeySource

    var hasTokscale: Bool { tokscalePath != nil }
    var hasTokscaleOrNpx: Bool { hasTokscale || hasNpx }
    var hasOmp: Bool { ompPath != nil }
    var hasAPIKey: Bool { apiKeySource != .none }
    var needsTokscaleSetup: Bool { !hasTokscaleOrNpx }
}

/// Runs the tokscale CLI (and optionally `omp usage` / `agy usage`) and converts JSON into app models.
/// GUI apps get a minimal PATH, so binaries are resolved via common install
/// locations first and otherwise through a login shell, then cached in UserDefaults.
final class TokscaleService {
    static let defaultsKey = "tokscalePath"
    private static let ompDefaultsKey = "ompPath"
    private static let agyDefaultsKey = "agyPath"

    private let graphQueue = DispatchQueue(label: "zmeter.tokscale.graph", qos: .utility)
    private let quotaQueue = DispatchQueue(label: "zmeter.tokscale.quota", qos: .utility)
    private let hourlyQueue = DispatchQueue(label: "zmeter.tokscale.hourly", qos: .utility)
    private let prerequisiteQueue = DispatchQueue(label: "zmeter.tokscale.prereq", qos: .utility)
    private let pathLock = NSLock()
    private var cachedBinary: String?
    private var cachedNpx: (node: String, cli: String)?
    private var cachedOmpBinary: String?
    private var cachedAgyBinary: String?

    private let keychain: APIKeyStoring
    private let environmentProvider: () -> [String: String]
    private let localConfigURL: URL
    private let defaults: UserDefaults
    private let fileManager: FileManager
    private let standardTokscaleCandidates: [String]?
    private let standardOmpCandidates: [String]?
    private let shellWhichOverride: ((String) -> String?)?

    init(
        keychain: APIKeyStoring = KeychainStore.shared,
        environmentProvider: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment },
        localConfigURL: URL? = nil,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        standardTokscaleCandidates: [String]? = nil,
        standardOmpCandidates: [String]? = nil,
        shellWhichOverride: ((String) -> String?)? = nil
    ) {
        self.keychain = keychain
        self.environmentProvider = environmentProvider
        self.localConfigURL = localConfigURL ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".zcode/cli/config.json")
        self.defaults = defaults
        self.fileManager = fileManager
        self.standardTokscaleCandidates = standardTokscaleCandidates
        self.standardOmpCandidates = standardOmpCandidates
        self.shellWhichOverride = shellWhichOverride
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
                extraEnv["ZAI_API_KEY"] = apiKey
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
                    agyQuota = fetchAgyQuota(binary: agyBinary)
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

    /// Resolves the Z.ai / Zhipu GLM API key in priority order:
    /// 1. macOS Keychain (`KeychainStore.glmAccount`)
    /// 2. `GLM_API_KEY` / `ZAI_API_KEY` process environment variables
    /// 3. `~/.zcode/cli/config.json` (`model.main.apiKey`)
    func resolveAPIKeyWithSource() -> (key: String?, source: APIKeySource) {
        if let keychainKey = keychain.readKey(account: KeychainStore.glmAccount),
           !keychainKey.isEmpty {
            return (keychainKey, .keychain)
        }
        let env = environmentProvider()
        for key in ["GLM_API_KEY", "ZAI_API_KEY"] {
            if let raw = env[key] {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    return (value, .environment)
                }
            }
        }
        if let data = try? Data(contentsOf: localConfigURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let model = json["model"] as? [String: Any],
           let main = model["main"] as? [String: Any],
           let rawKey = main["apiKey"] as? String {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                return (key, .localConfig)
            }
        }
        return (nil, .none)
    }

    func currentAPIKeySource() -> APIKeySource {
        resolveAPIKeyWithSource().source
    }

    func hasKeychainAPIKey() -> Bool {
        keychain.readKey(account: KeychainStore.glmAccount) != nil
    }

    @discardableResult
    func saveAPIKeyToKeychain(_ value: String) -> Bool {
        keychain.saveKey(value, account: KeychainStore.glmAccount)
    }

    @discardableResult
    func deleteAPIKeyFromKeychain() -> Bool {
        keychain.deleteKey(account: KeychainStore.glmAccount)
    }

    private func resolveAPIKey() -> String? {
        resolveAPIKeyWithSource().key
    }

    /// Checks whether `tokscale`, `npx`, `omp`, and an API key source are available.
    func checkPrerequisites(forceRefresh: Bool = false) -> PrerequisiteStatus {
        if forceRefresh {
            invalidateBinaryCaches()
        }
        let tokscale = resolveTokscale()
        let hasNpx: Bool
        if tokscale == nil || shellWhichOverride != nil {
            hasNpx = resolveNpxFallback() != nil
        } else {
            pathLock.lock()
            hasNpx = cachedNpx != nil
            pathLock.unlock()
        }
        let omp = resolveOmp()
        let apiKeySource = currentAPIKeySource()
        return PrerequisiteStatus(
            tokscalePath: tokscale,
            hasNpx: hasNpx,
            ompPath: omp,
            apiKeySource: apiKeySource
        )
    }

    func checkPrerequisites(
        forceRefresh: Bool = false,
        completion: @escaping (PrerequisiteStatus) -> Void
    ) {
        prerequisiteQueue.async { [self] in
            let status = checkPrerequisites(forceRefresh: forceRefresh)
            completion(status)
        }
    }

    /// Persists a user-selected `tokscale` executable path after validating it.
    @discardableResult
    func setCustomTokscalePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, fileManager.isExecutableFile(atPath: trimmed) else {
            return false
        }
        pathLock.lock()
        cachedBinary = trimmed
        cachedNpx = nil
        defaults.set(trimmed, forKey: Self.defaultsKey)
        pathLock.unlock()
        return true
    }

    func invalidateBinaryCaches() {
        pathLock.lock()
        if let cached = cachedBinary, !fileManager.isExecutableFile(atPath: cached) {
            cachedBinary = nil
            defaults.removeObject(forKey: Self.defaultsKey)
        }
        cachedNpx = nil
        if let cachedOmp = cachedOmpBinary, !fileManager.isExecutableFile(atPath: cachedOmp) {
            cachedOmpBinary = nil
            defaults.removeObject(forKey: Self.ompDefaultsKey)
        }
        pathLock.unlock()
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
            defaults.removeObject(forKey: Self.defaultsKey)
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
        if let cached = cachedBinary, fileManager.isExecutableFile(atPath: cached) {
            pathLock.unlock()
            return cached
        }
        if let saved = defaults.string(forKey: Self.defaultsKey),
           fileManager.isExecutableFile(atPath: saved) {
            cachedBinary = saved
            pathLock.unlock()
            return saved
        }
        pathLock.unlock()

        let home = fileManager.homeDirectoryForCurrentUser.path
        let candidates = standardTokscaleCandidates ?? [
            "/opt/homebrew/bin/tokscale",
            "/usr/local/bin/tokscale",
            home + "/.npm-global/bin/tokscale",
            home + "/.volta/bin/tokscale",
        ]
        let found = candidates.first { fileManager.isExecutableFile(atPath: $0) }
            ?? lookupShellBinary("tokscale")
        guard let found else { return nil }

        pathLock.lock()
        cachedBinary = found
        defaults.set(found, forKey: Self.defaultsKey)
        pathLock.unlock()
        return found
    }

    private func resolveOmp() -> String? {
        pathLock.lock()
        if let cached = cachedOmpBinary, fileManager.isExecutableFile(atPath: cached) {
            pathLock.unlock()
            return cached
        }
        if let saved = defaults.string(forKey: Self.ompDefaultsKey),
           fileManager.isExecutableFile(atPath: saved) {
            cachedOmpBinary = saved
            pathLock.unlock()
            return saved
        }
        pathLock.unlock()

        let home = fileManager.homeDirectoryForCurrentUser.path
        let candidates = standardOmpCandidates ?? [
            "/opt/homebrew/bin/omp",
            "/usr/local/bin/omp",
            home + "/bin/omp",
            home + "/.local/bin/omp",
            home + "/.bun/bin/omp",
        ]
        let found = candidates.first { fileManager.isExecutableFile(atPath: $0) }
            ?? lookupShellBinary("omp")
        guard let found else { return nil }

        pathLock.lock()
        cachedOmpBinary = found
        defaults.set(found, forKey: Self.ompDefaultsKey)
        pathLock.unlock()
        return found
    }

    private func refreshOmpBinaryAfterFailure() -> String? {
        pathLock.lock()
        defaults.removeObject(forKey: Self.ompDefaultsKey)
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
        if let cached = cachedNpx, fileManager.isExecutableFile(atPath: cached.node) {
            pathLock.unlock()
            return cached
        }
        pathLock.unlock()

        guard let node = lookupShellBinary("node"), let npx = lookupShellBinary("npx") else { return nil }
        let cli = URL(fileURLWithPath: npx)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("lib/node_modules/npm/bin/npx-cli.js")
            .path
        guard fileManager.fileExists(atPath: cli) else { return nil }

        pathLock.lock()
        cachedNpx = (node, cli)
        pathLock.unlock()
        return (node, cli)
    }

    private func lookupShellBinary(_ command: String) -> String? {
        if let shellWhichOverride {
            return shellWhichOverride(command)
        }
        return shellWhich(command)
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
