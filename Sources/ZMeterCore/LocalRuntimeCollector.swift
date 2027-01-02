import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Configuration for polling a single local LLM runtime during a refresh pass.
public struct LocalRuntimeTarget: Equatable, Sendable {
    public let kind: LocalRuntimeKind
    public let port: Int
    public let isMonitored: Bool

    public init(kind: LocalRuntimeKind, port: Int? = nil, isMonitored: Bool) {
        self.kind = kind
        self.port = kind.sanitizePort(port)
        self.isMonitored = isMonitored
    }
}

/// Injectable loopback HTTP probe closure returning `(body, statusCode)` on response or `nil` on failure.
public typealias LocalRuntimeHTTPTransport = @Sendable (URL, TimeInterval) async -> (Data, Int)?

/// Native loopback HTTP and bounded log collector for Ollama, LM Studio, and oMLX.
/// Enforces loopback-only URLs, short probe timeouts (<= 2s), install/enablement gating,
/// and exponential backoff when a local server is stopped.
public final class LocalRuntimeCollector: @unchecked Sendable {
    public static let defaultProbeTimeout: TimeInterval = 2.0
    public static let baseBackoffInterval: TimeInterval = 30
    public static let maxBackoffInterval: TimeInterval = 300

    private struct RuntimePollState {
        var consecutiveFailures: Int = 0
        var nextAllowedPollAt: Date?
        var hasLoggedOffline: Bool = false
        var lastSnapshot: LocalRuntimeSnapshot?
    }

    private static let logQueueKey = DispatchSpecificKey<UInt8>()
    private static let logQueueMarker: UInt8 = 1

    private let lock = NSLock()
    private var states: [LocalRuntimeKind: RuntimePollState] = [:]
    private let logQueue = DispatchQueue(label: "zmeter.local-runtime.logs", qos: .utility)
    private let logReader = LocalRuntimeIncrementalLogReader()
    private let transport: LocalRuntimeDetailedTransport
    private let timeout: TimeInterval
    private let lmStudioLogsDirectory: URL
    private let omlxLogFile: URL
    private let clock: @Sendable () -> Date
    private let calendar: Calendar

    public init(
        transport: LocalRuntimeHTTPTransport? = nil,
        timeout: TimeInterval = defaultProbeTimeout,
        lmStudioLogsDirectory: URL = LocalRuntimeLogParser.defaultLMStudioLogsDirectory,
        omlxLogFile: URL = LocalRuntimeLogParser.defaultOMLXLogFile,
        now: (@Sendable () -> Date)? = nil,
        calendar: Calendar = .current,
        detailedTransport: LocalRuntimeDetailedTransport? = nil
    ) {
        if let detailedTransport {
            self.transport = detailedTransport
        } else if let transport {
            self.transport = { url, timeout in
                if let (data, statusCode) = await transport(url, timeout) {
                    return .response(data, statusCode)
                }
                return .connectionFailed
            }
        } else {
            self.transport = Self.defaultDetailedHTTPTransport
        }
        self.timeout = min(max(0.1, timeout), Self.defaultProbeTimeout)
        self.lmStudioLogsDirectory = lmStudioLogsDirectory
        self.omlxLogFile = omlxLogFile
        clock = now ?? { Date() }
        self.calendar = calendar
        logQueue.setSpecific(key: Self.logQueueKey, value: Self.logQueueMarker)
    }

    /// Returns `true` only for plain HTTP URLs targeting loopback (`127.0.0.1`, `localhost`, or `::1`)
    /// without embedded userinfo (`user` or `password`).
    public static func isLoopbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    public static func makeLoopbackURL(port: Int, path: String) -> URL? {
        guard (QuotaDisplaySettings.minLocalAPIPort ... QuotaDisplaySettings.maxLocalAPIPort).contains(port) else {
            return nil
        }
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "http://127.0.0.1:\(port)\(normalizedPath)"),
              isLoopbackURL(url) else { return nil }
        return url
    }

    /// Resets exponential backoff state for one runtime or all runtimes.
    public func resetBackoff(for kind: LocalRuntimeKind? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let kind {
            states[kind]?.consecutiveFailures = 0
            states[kind]?.nextAllowedPollAt = nil
            states[kind]?.hasLoggedOffline = false
        } else {
            for key in states.keys {
                states[key]?.consecutiveFailures = 0
                states[key]?.nextAllowedPollAt = nil
                states[key]?.hasLoggedOffline = false
            }
        }
    }

    /// Polls all monitored targets concurrently, skipping unmonitored targets completely
    /// and respecting exponential backoff for stopped servers unless `force` is true.
    public func poll(targets: [LocalRuntimeTarget], force: Bool = false) async -> [LocalRuntimeSnapshot] {
        let monitoredKinds = Set(targets.filter(\.isMonitored).map(\.kind))
        clearUnmonitoredStates(keeping: monitoredKinds)

        let activeTargets = targets.filter(\.isMonitored)
        guard !activeTargets.isEmpty else { return [] }

        let polledAt = clock()
        var results: [LocalRuntimeKind: LocalRuntimeSnapshot] = [:]

        await withTaskGroup(of: (LocalRuntimeKind, LocalRuntimeSnapshot).self) { group in
            for target in activeTargets {
                group.addTask {
                    let snapshot = await self.pollSingle(target: target, now: polledAt, force: force)
                    return (target.kind, snapshot)
                }
            }
            for await (kind, snapshot) in group {
                results[kind] = snapshot
            }
        }

        return LocalRuntimeKind.allCases.compactMap { results[$0] }
    }

    private func pollSingle(
        target: LocalRuntimeTarget,
        now: Date,
        force: Bool
    ) async -> LocalRuntimeSnapshot {
        if !force, let backoffSnapshot = backedOffSnapshot(for: target, now: now) {
            return backoffSnapshot
        }

        switch target.kind {
        case .ollama:
            switch await probeOllama(port: target.port, now: now) {
            case let .success(snapshot):
                recordSuccess(snapshot)
                return snapshot
            case let .failure(reason):
                return recordFailure(for: target, reason: reason, dailyTokens: 0, now: now)
            }
        case .lmstudio, .omlx:
            return await pollLogBackedRuntime(target: target, now: now)
        }
    }

    private func pollLogBackedRuntime(
        target: LocalRuntimeTarget,
        now: Date
    ) async -> LocalRuntimeSnapshot {
        async let dailyTokensTask = readDailyTokens(for: target.kind, now: now)
        async let probeResultTask = target.kind == .lmstudio
            ? probeLMStudio(port: target.port, now: now, dailyTokens: 0)
            : probeOMLX(port: target.port, now: now, dailyTokens: 0)

        let probeResult = await probeResultTask
        let dailyTokens = await dailyTokensTask
        switch probeResult {
        case let .success(snapshot):
            let resolved = LocalRuntimeSnapshot(
                kind: snapshot.kind,
                port: snapshot.port,
                isRunning: snapshot.isRunning,
                statusReason: snapshot.statusReason,
                loadedModels: snapshot.loadedModels,
                availableModelCount: snapshot.availableModelCount,
                dailyTokens: dailyTokens,
                lastPolledAt: snapshot.lastPolledAt
            )
            recordSuccess(resolved)
            return resolved
        case let .failure(reason):
            return recordFailure(for: target, reason: reason, dailyTokens: dailyTokens, now: now)
        }
    }

    private func clearUnmonitoredStates(keeping monitored: Set<LocalRuntimeKind>) {
        lock.lock()
        for kind in LocalRuntimeKind.allCases where !monitored.contains(kind) {
            states.removeValue(forKey: kind)
        }
        lock.unlock()
        logQueue.async { [logReader] in
            logReader.pruneUnmonitored(keeping: monitored)
        }
    }

    private func backedOffSnapshot(for target: LocalRuntimeTarget, now: Date) -> LocalRuntimeSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let state = states[target.kind],
              let nextAllowed = state.nextAllowedPollAt,
              now < nextAllowed else { return nil }
        let existingTokens = state.lastSnapshot?.dailyTokens ?? 0
        let existingReason = state.lastSnapshot?.statusReason ?? .stopped
        return LocalRuntimeSnapshot(
            kind: target.kind,
            port: target.port,
            isRunning: false,
            statusReason: existingReason,
            loadedModels: [],
            availableModelCount: 0,
            dailyTokens: existingTokens,
            lastPolledAt: state.lastSnapshot?.lastPolledAt ?? now
        )
    }

    private func recordSuccess(_ snapshot: LocalRuntimeSnapshot) {
        lock.lock()
        var state = states[snapshot.kind] ?? RuntimePollState()
        state.consecutiveFailures = 0
        state.nextAllowedPollAt = nil
        state.hasLoggedOffline = false
        state.lastSnapshot = snapshot
        states[snapshot.kind] = state
        lock.unlock()
    }

    private func recordFailure(
        for target: LocalRuntimeTarget,
        reason: LocalRuntimeStatusReason,
        dailyTokens: Int,
        now: Date
    ) -> LocalRuntimeSnapshot {
        let cleared = LocalRuntimeSnapshot(
            kind: target.kind,
            port: target.port,
            isRunning: false,
            statusReason: reason,
            loadedModels: [],
            availableModelCount: 0,
            dailyTokens: dailyTokens,
            lastPolledAt: now
        )

        let shouldLogTransition: Bool = lock.withLock {
            var state = states[target.kind] ?? RuntimePollState()
            let wasRunning = state.lastSnapshot?.isRunning == true
            state.consecutiveFailures += 1
            let exponent = min(state.consecutiveFailures - 1, 4)
            let delay = min(Self.maxBackoffInterval, Self.baseBackoffInterval * pow(2.0, Double(exponent)))
            state.nextAllowedPollAt = now.addingTimeInterval(delay)
            let logNow = wasRunning && !state.hasLoggedOffline
            if logNow {
                state.hasLoggedOffline = true
            }
            state.lastSnapshot = cleared
            states[target.kind] = state
            return logNow
        }

        if shouldLogTransition {
            ZMeterLogger.shared.info(
                "Local runtime stopped; cleared loaded models and backing off",
                category: "local-runtime",
                stage: target.kind.rawValue,
                metadata: ["port": "\(target.port)"]
            )
        }
        return cleared
    }

    func fetchLoopbackDetailed(port: Int, path: String) async -> LocalRuntimeTransportOutcome {
        guard let url = Self.makeLoopbackURL(port: port, path: path), Self.isLoopbackURL(url) else {
            return .invalidResponse
        }
        return await transport(url, timeout)
    }

    private static let defaultDetailedHTTPTransport: LocalRuntimeDetailedTransport = { url, timeout in
        await fetchLoopbackHTTPDetailed(url: url, timeout: timeout, session: sharedLoopbackSession)
    }
}

extension LocalRuntimeCollector {
    func readDailyTokens(for kind: LocalRuntimeKind, now: Date) async -> Int {
        if kind == .ollama {
            return 0
        }
        return await withCheckedContinuation { continuation in
            logQueue.async { [logReader, lmStudioLogsDirectory, omlxLogFile, calendar] in
                let isOnLogQueue = DispatchQueue.getSpecific(key: Self.logQueueKey) == Self.logQueueMarker
                logReader.recordQueueExecution(isOnLogQueue: isOnLogQueue)
                let tokens: Int = switch kind {
                case .ollama:
                    0
                case .lmstudio:
                    logReader.readLMStudioDailyTokens(
                        logsDirectory: lmStudioLogsDirectory,
                        now: now,
                        calendar: calendar
                    )
                case .omlx:
                    logReader.readOMLXDailyTokens(
                        logFileURL: omlxLogFile,
                        now: now,
                        calendar: calendar
                    )
                }
                continuation.resume(returning: tokens)
            }
        }
    }

    func snapshotLogReadMetrics() async -> LocalRuntimeLogReadMetrics {
        await withCheckedContinuation { continuation in
            logQueue.async { [logReader] in
                continuation.resume(returning: logReader.snapshotMetrics())
            }
        }
    }
}
