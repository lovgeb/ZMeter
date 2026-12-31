import Foundation

/// Versioned zero-PII JSON snapshot storing bounded quota history per provider window.
public struct QuotaHistorySnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var updatedAt: Date
    public var series: [String: QuotaWindowSeries]

    private struct WindowObservation {
        let providerKey: String
        let window: QuotaHistoryWindow
        let remainingPercent: Double
        let resetsAt: Date?
        let windowDuration: TimeInterval
        let capturedAt: Date
    }

    public init(
        schemaVersion: Int = QuotaHistorySnapshot.currentSchemaVersion,
        updatedAt: Date = Date(),
        series: [String: QuotaWindowSeries] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.series = series
    }

    public static func seriesKey(providerKey: String, window: QuotaHistoryWindow) -> String {
        "\(providerKey):\(window.rawValue)"
    }

    public func series(for providerKey: String, window: QuotaHistoryWindow) -> QuotaWindowSeries? {
        series[Self.seriesKey(providerKey: providerKey, window: window)]
    }

    /// Detects whether a new observation crosses a reset boundary using the same
    /// heuristics as `QuotaAlertEvaluator` (`resetsAt` advance, clock past prior
    /// reset with recovery, or large upward recovery jump).
    public static func isResetTransition(
        previousSample: QuotaHistorySample,
        remainingPercent: Double,
        resetsAt: Date?,
        capturedAt: Date
    ) -> Bool {
        if let prevReset = previousSample.resetsAt, let nextReset = resetsAt {
            if nextReset.timeIntervalSince(prevReset) > QuotaHistoryStore.resetTimeAdvanceTolerance {
                return true
            }
        }
        if let prevReset = previousSample.resetsAt, capturedAt >= prevReset {
            if remainingPercent > previousSample.remainingPercent {
                return true
            }
        }
        return remainingPercent - previousSample.remainingPercent >= QuotaHistoryStore.resetJumpThreshold
    }

    private enum ObservationChange {
        case unchanged
        case duplicateTimestampOnly
        case structural
    }

    /// Appends timestamped samples for each active `session` and `weekly` window.
    /// Returns `true` when any cycle or capture timestamp changed.
    @discardableResult
    public mutating func record(
        quotas: [ProviderQuota],
        at now: Date = Date(),
        maxSamplesPerCycle: Int = QuotaHistoryStore.defaultMaxSamplesPerCycle,
        deduplicationInterval: TimeInterval = QuotaHistoryStore.defaultDeduplicationInterval
    ) -> Bool {
        recordDetailed(
            quotas: quotas,
            at: now,
            maxSamplesPerCycle: maxSamplesPerCycle,
            deduplicationInterval: deduplicationInterval
        ).didMutate
    }

    /// Appends timestamped samples for each active `session` and `weekly` window and
    /// classifies whether any structural change (new sample, new cycle, or reset transition)
    /// occurred versus timestamp-only duplicate refreshes.
    public mutating func recordDetailed(
        quotas: [ProviderQuota],
        at now: Date = Date(),
        maxSamplesPerCycle: Int = QuotaHistoryStore.defaultMaxSamplesPerCycle,
        deduplicationInterval: TimeInterval = QuotaHistoryStore.defaultDeduplicationInterval
    ) -> QuotaHistoryRecordOutcome {
        var hasStructuralChange = false
        var capturedAtBySeriesKey: [String: Date] = [:]
        for quota in quotas {
            let rawAccountKey = quota.accountKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = rawAccountKey.isEmpty
                ? quota.canonicalKey.trimmingCharacters(in: .whitespacesAndNewlines)
                : rawAccountKey
            guard !key.isEmpty else { continue }
            for observation in Self.observations(for: quota, key: key, at: now) {
                let storageKey = Self.seriesKey(providerKey: observation.providerKey, window: observation.window)
                switch recordObservation(
                    observation,
                    maxSamplesPerCycle: maxSamplesPerCycle,
                    deduplicationInterval: deduplicationInterval
                ) {
                case .unchanged:
                    break
                case .duplicateTimestampOnly:
                    capturedAtBySeriesKey[storageKey] = observation.capturedAt
                case .structural:
                    hasStructuralChange = true
                    capturedAtBySeriesKey[storageKey] = observation.capturedAt
                }
            }
        }
        if hasStructuralChange || !capturedAtBySeriesKey.isEmpty {
            updatedAt = now
        }
        return QuotaHistoryRecordOutcome(
            hasStructuralChange: hasStructuralChange,
            capturedAtBySeriesKey: capturedAtBySeriesKey
        )
    }

    private static func observations(
        for quota: ProviderQuota,
        key: String,
        at now: Date
    ) -> [WindowObservation] {
        var result: [WindowObservation] = []
        if let sessionPct = quota.sessionRemainingPercent.flatMap(SafeNumerics.clampedPercent) {
            result.append(WindowObservation(
                providerKey: key,
                window: .session,
                remainingPercent: sessionPct,
                resetsAt: quota.sessionResetsAt,
                windowDuration: QuotaWindowDuration.sanitized(quota.sessionWindowDuration)
                    ?? QuotaWindowDuration.session,
                capturedAt: now
            ))
        }
        if let weeklyPct = quota.weeklyRemainingPercent.flatMap(SafeNumerics.clampedPercent) {
            result.append(WindowObservation(
                providerKey: key,
                window: .weekly,
                remainingPercent: weeklyPct,
                resetsAt: quota.weeklyResetsAt,
                windowDuration: QuotaWindowDuration.sanitized(quota.weeklyWindowDuration)
                    ?? QuotaWindowDuration.weekly,
                capturedAt: now
            ))
        }
        return result
    }

    private mutating func recordObservation(
        _ obs: WindowObservation,
        maxSamplesPerCycle: Int,
        deduplicationInterval: TimeInterval
    ) -> ObservationChange {
        let storageKey = Self.seriesKey(providerKey: obs.providerKey, window: obs.window)
        let newSample = QuotaHistorySample(
            capturedAt: obs.capturedAt,
            remainingPercent: obs.remainingPercent,
            resetsAt: obs.resetsAt,
            windowDuration: obs.windowDuration
        )
        var windowSeries = series[storageKey] ?? QuotaWindowSeries()
        guard var active = windowSeries.activeCycle, let lastSample = active.samples.last else {
            windowSeries.activeCycle = Self.makeCycle(from: obs, sample: newSample)
            series[storageKey] = windowSeries
            return .structural
        }
        if Self.isResetTransition(
            previousSample: lastSample,
            remainingPercent: obs.remainingPercent,
            resetsAt: obs.resetsAt,
            capturedAt: obs.capturedAt
        ) {
            active.prune(maxSamples: maxSamplesPerCycle)
            windowSeries.previousCycle = active
            windowSeries.activeCycle = Self.makeCycle(from: obs, sample: newSample)
            series[storageKey] = windowSeries
            return .structural
        }
        guard obs.capturedAt >= lastSample.capturedAt else { return .unchanged }

        if Self.isDuplicate(obs, of: lastSample, within: deduplicationInterval) {
            guard obs.capturedAt > active.lastCapturedAt else { return .unchanged }
            active.lastCapturedAt = obs.capturedAt
            windowSeries.activeCycle = active
            series[storageKey] = windowSeries
            return .duplicateTimestampOnly
        }

        active.samples.append(newSample)
        active.resetsAt = obs.resetsAt ?? active.resetsAt
        active.windowDuration = obs.windowDuration
        active.lastCapturedAt = max(active.lastCapturedAt, obs.capturedAt)
        active.prune(maxSamples: maxSamplesPerCycle)
        windowSeries.activeCycle = active
        series[storageKey] = windowSeries
        return .structural
    }

    private static func makeCycle(from obs: WindowObservation, sample: QuotaHistorySample) -> QuotaHistoryCycle {
        QuotaHistoryCycle(
            startedAt: obs.capturedAt,
            resetsAt: obs.resetsAt,
            windowDuration: obs.windowDuration,
            samples: [sample],
            lastCapturedAt: obs.capturedAt
        )
    }

    private static func isDuplicate(
        _ obs: WindowObservation,
        of lastSample: QuotaHistorySample,
        within interval: TimeInterval
    ) -> Bool {
        let elapsed = obs.capturedAt.timeIntervalSince(lastSample.capturedAt)
        let samePercent = abs(obs.remainingPercent - lastSample.remainingPercent)
            <= QuotaHistoryStore.duplicatePercentTolerance
        return samePercent && isSameResetTimestamp(lastSample.resetsAt, obs.resetsAt) && elapsed < interval
    }

    private static func isSameResetTimestamp(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            true
        case let (left?, right?):
            abs(right.timeIntervalSince(left)) <= QuotaHistoryStore.resetTimeAdvanceTolerance
        default:
            false
        }
    }
}

/// Atomic JSON history store under Application Support (`quota-history.json`).
/// Dispatches disk encoding and atomic replacement onto a serial background queue
/// so the main thread is never blocked during quota refreshes.
public final class QuotaHistoryStore: @unchecked Sendable {
    public static let shared = QuotaHistoryStore()
    public static let maxHistoryBytes = BoundedFileReader.maxQuotaHistoryBytes
    public static let defaultMaxSamplesPerCycle = 240
    public static let defaultDeduplicationInterval: TimeInterval = 180
    public static let resetTimeAdvanceTolerance: TimeInterval = 60
    public static let resetJumpThreshold: Double = 25.0
    public static let duplicatePercentTolerance: Double = 0.05

    public static var defaultHistoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return base
            .appending(component: "ZMeter", directoryHint: .isDirectory)
            .appending(component: "quota-history.json", directoryHint: .notDirectory)
    }

    public let historyURL: URL
    private let writeQueue = DispatchQueue(label: "zmeter.quota.history", qos: .utility)
    private let stateLock = NSLock()
    private var pendingSnapshot: QuotaHistorySnapshot?
    private var writeScheduled = false
    private let writeObserver: (@Sendable (QuotaHistorySnapshot) -> Void)?
    private let readObserver: (@Sendable () -> Void)?

    public init(historyURL: URL = QuotaHistoryStore.defaultHistoryURL) {
        self.historyURL = historyURL
        writeObserver = nil
        readObserver = nil
    }

    init(
        historyURL: URL = QuotaHistoryStore.defaultHistoryURL,
        writeObserver: (@Sendable (QuotaHistorySnapshot) -> Void)?
    ) {
        self.historyURL = historyURL
        self.writeObserver = writeObserver
        readObserver = nil
    }

    init(
        historyURL: URL = QuotaHistoryStore.defaultHistoryURL,
        writeObserver: (@Sendable (QuotaHistorySnapshot) -> Void)? = nil,
        readObserver: @escaping @Sendable () -> Void
    ) {
        self.historyURL = historyURL
        self.writeObserver = writeObserver
        self.readObserver = readObserver
    }

    public static func makeEncoder() -> JSONEncoder {
        JSONFilePersistence.makeISO8601Encoder()
    }

    public static func makeDecoder() -> JSONDecoder {
        JSONFilePersistence.makeISO8601Decoder()
    }

    /// Loads persisted quota history from disk. Missing files return an empty
    /// snapshot silently; malformed or oversized files log a warning and start fresh.
    public func load(maxBytes: Int = QuotaHistoryStore.maxHistoryBytes) -> QuotaHistorySnapshot {
        readObserver?()
        let path = historyURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return QuotaHistorySnapshot() }
        guard let data = BoundedFileReader.readData(at: historyURL, maxBytes: maxBytes) else {
            ZMeterLogger.shared.warning(
                "Quota history file could not be read; starting fresh",
                category: "quota-history",
                stage: "read",
                metadata: ["path": path]
            )
            return QuotaHistorySnapshot()
        }
        do {
            return try Self.makeDecoder().decode(QuotaHistorySnapshot.self, from: data)
        } catch {
            ZMeterLogger.shared.warning(
                "Malformed quota history file; starting fresh: \(error.localizedDescription)",
                category: "quota-history",
                stage: "decode",
                metadata: ["path": path]
            )
            return QuotaHistorySnapshot()
        }
    }

    /// Loads persisted quota history asynchronously on the serial history utility queue
    /// so startup hydration never blocks the main thread and runs ahead of queued writes.
    public func loadAsync(
        maxBytes: Int = QuotaHistoryStore.maxHistoryBytes,
        completion: @escaping @Sendable (QuotaHistorySnapshot) -> Void
    ) {
        writeQueue.async { [self] in
            completion(load(maxBytes: maxBytes))
        }
    }

    public func write(_ snapshot: QuotaHistorySnapshot) throws {
        writeObserver?(snapshot)
        try JSONFilePersistence.writeAtomically(
            snapshot,
            to: historyURL,
            encoder: Self.makeEncoder()
        )
    }

    public func writeAsync(_ snapshot: QuotaHistorySnapshot) {
        let shouldSchedule = stateLock.withLock { () -> Bool in
            pendingSnapshot = snapshot
            if writeScheduled {
                return false
            }
            writeScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        writeQueue.async { [self] in
            drainPendingWrites()
        }
    }

    private func drainPendingWrites() {
        while true {
            let nextSnapshot = stateLock.withLock { () -> QuotaHistorySnapshot? in
                guard let pending = pendingSnapshot else {
                    writeScheduled = false
                    return nil
                }
                pendingSnapshot = nil
                return pending
            }
            guard let snapshot = nextSnapshot else { return }
            do {
                try write(snapshot)
            } catch {
                ZMeterLogger.shared.warning(
                    "Failed to persist quota history: \(error.localizedDescription)",
                    category: "quota-history",
                    stage: "write"
                )
            }
        }
    }

    /// Waits for any queued background writes to finish (used by unit tests and shutdown paths).
    public func flush() {
        writeQueue.sync {
            drainPendingWrites()
        }
    }
}
