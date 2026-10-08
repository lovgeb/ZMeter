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

/// Runs the tokscale CLI and converts its JSON into a UsageSnapshot.
/// GUI apps get a minimal PATH, so the binary is resolved through a login
/// shell and cached in UserDefaults for subsequent launches.
final class TokscaleService {
    private static let defaultsKey = "tokscalePath"

    private let queue = DispatchQueue(label: "zmeter.tokscale", qos: .utility)
    private var cachedBinary: String?
    private var cachedNpx: (node: String, cli: String)?

    func fetchGraph(completion: @escaping (Result<GraphJSON, Error>) -> Void) {
        queue.async { [self] in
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

    func fetchQuota(completion: @escaping (Result<ProviderQuota?, Error>) -> Void) {
        queue.async { [self] in
            guard let apiKey = resolveAPIKey() else {
                completion(.success(nil))
                return
            }
            do {
                let output = try run(["usage", "--json"], extraEnvironment: ["GLM_API_KEY": apiKey])
                let trimmed = trimmingLeadingNoise(output)
                guard let entries = try? JSONDecoder().decode([UsageEntry].self, from: trimmed) else {
                    throw TokscaleError.invalidOutput
                }
                completion(.success(QuotaParser.build(from: entries)))
            } catch {
                completion(.failure(error))
            }
        }
    }

    /// Antigravity IDE usage is captured only while the IDE's language
    /// server is running, via this sync into tokscale's cache. Cheap when
    /// the IDE is closed (no connections found). Queue-ordered before any
    /// graph call so the next refresh sees fresh data.
    func syncAntigravity() {
        queue.async { [self] in
            _ = try? run(["antigravity", "sync"])
        }
    }

    /// Current-hour activity entries ("working now" signal for
    /// tokscale-scanned agents). An hour shared by several clients is
    /// re-queried per client (`hourly -c <id>`) so the working-now card
    /// can show each agent's own numbers; empty when the hour has no
    /// tokens yet.
    func fetchCurrentHour(completion: @escaping ([HourlyJSON.Entry]) -> Void) {
        queue.async { [self] in
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:00"
            formatter.timeZone = .current
            let hourKey = formatter.string(from: Date())

            guard let combined = currentHourEntry(hourKey, clientFilter: nil) else {
                completion([])
                return
            }
            guard combined.clients.count > 1 else {
                completion(combined.clients.isEmpty ? [] : [combined])
                return
            }
            var split: [HourlyJSON.Entry] = []
            for client in combined.clients {
                if let entry = currentHourEntry(hourKey, clientFilter: client) {
                    split.append(entry)
                }
            }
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

    /// GLM_API_KEY from the environment, else the key zcode itself uses
    /// (~/.zcode/cli/config.json), so no manual setup is required.
    private func resolveAPIKey() -> String? {
        if let fromEnv = ProcessInfo.processInfo.environment["GLM_API_KEY"], !fromEnv.isEmpty {
            return fromEnv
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

    private func run(_ arguments: [String], extraEnvironment: [String: String] = [:]) throws -> Data {
        let argv = try launchArguments(for: arguments)
        let process = Process()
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
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            // Cached path can go stale (e.g. node version bump); retry resolution once.
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
            cachedBinary = nil
            let retry = try launchArguments(for: arguments)
            process.executableURL = URL(fileURLWithPath: retry[0])
            process.arguments = Array(retry.dropFirst())
            try process.run()
        }
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TokscaleError.executionFailed(
                exitCode: process.terminationStatus,
                message: String(decoding: err, as: UTF8.self)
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
        if let cached = cachedBinary, FileManager.default.isExecutableFile(atPath: cached) {
            return cached
        }
        if let saved = UserDefaults.standard.string(forKey: Self.defaultsKey),
           FileManager.default.isExecutableFile(atPath: saved) {
            cachedBinary = saved
            return saved
        }
        guard let found = shellWhich("tokscale") else { return nil }
        cachedBinary = found
        UserDefaults.standard.set(found, forKey: Self.defaultsKey)
        return found
    }

    /// Last-resort path when the global binary is missing: run via node + npx.
    private func resolveNpxFallback() -> (node: String, cli: String)? {
        if let cached = cachedNpx, FileManager.default.isExecutableFile(atPath: cached.node) {
            return cached
        }
        guard let node = shellWhich("node"), let npx = shellWhich("npx") else { return nil }
        let cli = URL(fileURLWithPath: npx)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("lib/node_modules/npm/bin/npx-cli.js")
            .path
        guard FileManager.default.fileExists(atPath: cli) else { return nil }
        cachedNpx = (node, cli)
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
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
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
