import Foundation

public extension ProviderCredentialRegistry {
    static let defaultGHCLICandidatePaths: [String] = [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
        "/usr/bin/gh"
    ]
    static let defaultGHCLITokenPositiveCacheTTL: TimeInterval = 300
    static let defaultGHCLITokenNegativeCacheTTL: TimeInterval = 120

    /// Clears cached `gh auth token` probe results and bumps the cache generation so any
    /// already running probe cannot repopulate the cache with stale credentials.
    static func invalidateGitHubCLITokenCache() {
        ghCLITokenCache.invalidateAll()
    }

    /// Resolves a local editor web-session credential (e.g. Cursor's `state.vscdb`) when available.
    static func resolveLocalWebSessionCredential(
        for rawProviderKey: String,
        cursorStateDBURL: URL? = nil
    ) -> WebSessionCredential? {
        let descriptor = resolvedDescriptor(for: rawProviderKey)
        guard descriptor.supportsLocalCursorState,
              let dbURL = cursorStateDBURL,
              let localToken = CursorLocalTokenReader.readAccessToken(at: dbURL) else { return nil }
        return .localToken(localToken)
    }

    /// Runs `gh auth token` with a bounded timeout, output cap, TTL cache, and in-flight
    /// deduplication to resolve a local GitHub token.
    static func readGitHubCLIToken(
        timeout: TimeInterval = 3,
        maxOutputBytes: Int = 4096,
        candidatePaths: [String] = defaultGHCLICandidatePaths
    ) -> String? {
        readGitHubCLITokenCached(
            candidatePaths: candidatePaths,
            config: GHCLITokenCacheConfig(
                positiveTTL: defaultGHCLITokenPositiveCacheTTL,
                negativeTTL: defaultGHCLITokenNegativeCacheTTL,
                now: Date.init
            )
        ) { paths in
            probeGitHubCLIToken(
                timeout: timeout,
                maxOutputBytes: maxOutputBytes,
                candidatePaths: paths
            )
        }
    }
}

extension ProviderCredentialRegistry {
    struct GHCLITokenCacheConfig {
        let positiveTTL: TimeInterval
        let negativeTTL: TimeInterval
        let now: () -> Date
    }

    static func readGitHubCLITokenCached(
        candidatePaths: [String] = defaultGHCLICandidatePaths,
        config: GHCLITokenCacheConfig = GHCLITokenCacheConfig(
            positiveTTL: defaultGHCLITokenPositiveCacheTTL,
            negativeTTL: defaultGHCLITokenNegativeCacheTTL,
            now: Date.init
        ),
        probe: ([String]) -> String?
    ) -> String? {
        let resolved = ghCLITokenCache.resolve(
            key: candidatePaths,
            config: config
        ) {
            probe(candidatePaths)
        }
        if let token = resolved {
            ZMeterLogger.registerSensitiveValue(token, forKey: KeychainStore.providerAccount(for: "copilot"))
        }
        return resolved
    }
}

private extension ProviderCredentialRegistry {
    static let ghCLITokenCache = GitHubCLITokenCache()

    static func probeGitHubCLIToken(
        timeout: TimeInterval,
        maxOutputBytes: Int,
        candidatePaths: [String]
    ) -> String? {
        guard let executablePath = candidatePaths.first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }), let outputData = runBoundedGHAuthToken(
            executablePath: executablePath,
            timeout: timeout,
            maxOutputBytes: maxOutputBytes
        ), let raw = String(bytes: outputData, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains("\n"), !token.contains("\r") else { return nil }
        return token
    }

    static func runBoundedGHAuthToken(
        executablePath: String,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(filePath: executablePath)
        process.arguments = ["auth", "token"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        let terminator = SubprocessTerminator(process: process, killGracePeriod: 0.5)
        let timeoutItem = DispatchWorkItem { terminator.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + max(0.5, timeout),
            execute: timeoutItem
        )

        let readResult = try? BoundedPipeReader.readUpToLimit(
            from: pipe.fileHandleForReading,
            maxBytes: max(1, maxOutputBytes),
            drainOnLimit: false
        )
        if readResult == nil || readResult?.truncated == true {
            timeoutItem.cancel()
            terminator.terminate()
            try? pipe.fileHandleForReading.close()
        }

        process.waitUntilExit()
        timeoutItem.cancel()
        terminator.cancelPendingKill()
        try? pipe.fileHandleForReading.close()

        let exitedCleanly = process.terminationReason == .exit && process.terminationStatus == 0
        guard let readResult, !readResult.truncated, exitedCleanly else { return nil }
        return readResult.data
    }
}

private final class GitHubCLITokenCache: @unchecked Sendable {
    private final class InFlightLookup: @unchecked Sendable {
        let group = DispatchGroup()
        let generation: UInt64
        var result: String?

        init(generation: UInt64) {
            self.generation = generation
        }
    }

    private struct CacheEntry {
        let token: String?
        let cachedAt: Date
    }

    private enum LookupPlan {
        case hit(String?)
        case join(InFlightLookup)
        case own(InFlightLookup)
    }

    private let lock = NSLock()
    private var entries: [[String]: CacheEntry] = [:]
    private var inFlightLookups: [[String]: InFlightLookup] = [:]
    private var generation: UInt64 = 0

    func resolve(
        key: [String],
        config: ProviderCredentialRegistry.GHCLITokenCacheConfig,
        probe: () -> String?
    ) -> String? {
        let currentTime = config.now()
        switch acquireLookupPlan(for: key, now: currentTime, config: config) {
        case let .hit(cached):
            return cached
        case let .join(existing):
            existing.group.wait()
            return existing.result
        case let .own(lookup):
            let found = probe()
            completeLookup(lookup, for: key, token: found, completedAt: config.now(), config: config)
            return found
        }
    }

    func invalidateAll() {
        lock.lock()
        generation &+= 1
        entries.removeAll()
        inFlightLookups.removeAll()
        lock.unlock()
    }

    private func acquireLookupPlan(
        for key: [String],
        now currentTime: Date,
        config: ProviderCredentialRegistry.GHCLITokenCacheConfig
    ) -> LookupPlan {
        lock.lock()
        defer { lock.unlock() }

        if let entry = entries[key] {
            let ttl = entry.token != nil ? config.positiveTTL : config.negativeTTL
            let elapsed = currentTime.timeIntervalSince(entry.cachedAt)
            if ttl > 0, elapsed >= 0, elapsed < ttl {
                return .hit(entry.token)
            }
            entries.removeValue(forKey: key)
        }

        if let existing = inFlightLookups[key] {
            return .join(existing)
        }

        let lookup = InFlightLookup(generation: generation)
        lookup.group.enter()
        inFlightLookups[key] = lookup
        return .own(lookup)
    }

    private func completeLookup(
        _ lookup: InFlightLookup,
        for key: [String],
        token: String?,
        completedAt: Date,
        config: ProviderCredentialRegistry.GHCLITokenCacheConfig
    ) {
        lock.lock()
        lookup.result = token
        if inFlightLookups[key] === lookup {
            inFlightLookups.removeValue(forKey: key)
        }
        if generation == lookup.generation {
            let ttl = token != nil ? config.positiveTTL : config.negativeTTL
            if ttl > 0 {
                entries[key] = CacheEntry(token: token, cachedAt: completedAt)
            }
        }
        lock.unlock()
        lookup.group.leave()
    }
}
