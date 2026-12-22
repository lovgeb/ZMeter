import Foundation

/// Quota window tracked by local burndown snapshot history.
public enum QuotaHistoryWindow: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case session
    case weekly

    public var defaultDuration: TimeInterval {
        switch self {
        case .session:
            QuotaWindowDuration.session
        case .weekly:
            QuotaWindowDuration.weekly
        }
    }

    private static let sessionLabels = ["Session", "5h", "5-hour", "5 hour"]
    private static let weeklyLabels = ["Weekly", "7d", "7-day", "Week"]

    public static func from(metricLabel: String) -> QuotaHistoryWindow? {
        let trimmed = metricLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if sessionLabels.contains(where: { trimmed.caseInsensitiveCompare($0) == .orderedSame }) {
            return .session
        }
        if weeklyLabels.contains(where: { trimmed.caseInsensitiveCompare($0) == .orderedSame }) {
            return .weekly
        }
        return nil
    }
}

/// Single timestamped remaining-quota observation for a provider window.
public struct QuotaHistorySample: Codable, Equatable, Sendable {
    public let capturedAt: Date
    public let remainingPercent: Double
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case capturedAt, remainingPercent, resetsAt, windowDuration
    }

    public init(
        capturedAt: Date,
        remainingPercent: Double,
        resetsAt: Date?,
        windowDuration: TimeInterval?
    ) {
        self.capturedAt = capturedAt
        self.remainingPercent = SafeNumerics.clampedPercent(remainingPercent) ?? 0
        self.resetsAt = resetsAt
        self.windowDuration = QuotaWindowDuration.sanitized(windowDuration)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
        let rawPercent = try container.decode(Double.self, forKey: .remainingPercent)
        remainingPercent = SafeNumerics.clampedPercent(rawPercent) ?? 0
        resetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        windowDuration = try QuotaWindowDuration.sanitized(
            container.decodeIfPresent(TimeInterval.self, forKey: .windowDuration)
        )
    }
}

/// Samples belonging to a single uninterrupted reset cycle for one provider window.
public struct QuotaHistoryCycle: Codable, Equatable, Sendable {
    public var startedAt: Date
    public var resetsAt: Date?
    public var windowDuration: TimeInterval?
    public var samples: [QuotaHistorySample]
    public var lastCapturedAt: Date

    public init(
        startedAt: Date,
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        samples: [QuotaHistorySample],
        lastCapturedAt: Date
    ) {
        self.startedAt = startedAt
        self.resetsAt = resetsAt
        self.windowDuration = QuotaWindowDuration.sanitized(windowDuration)
        self.samples = samples
        self.lastCapturedAt = lastCapturedAt
    }

    public mutating func prune(maxSamples: Int) {
        let cap = max(1, maxSamples)
        if samples.count > cap {
            samples.removeFirst(samples.count - cap)
        }
    }
}

/// Active and previous cycle series retained for a single provider window.
public struct QuotaWindowSeries: Codable, Equatable, Sendable {
    public var activeCycle: QuotaHistoryCycle?
    public var previousCycle: QuotaHistoryCycle?

    public init(activeCycle: QuotaHistoryCycle? = nil, previousCycle: QuotaHistoryCycle? = nil) {
        self.activeCycle = activeCycle
        self.previousCycle = previousCycle
    }

    public var lastCapturedAt: Date? { activeCycle?.lastCapturedAt }
    public var activeSamples: [QuotaHistorySample] { activeCycle?.samples ?? [] }
}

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

    /// Appends timestamped samples for each active `session` and `weekly` window.
    /// Returns `true` when any cycle or capture timestamp changed.
    @discardableResult
    public mutating func record(
        quotas: [ProviderQuota],
        at now: Date = Date(),
        maxSamplesPerCycle: Int = QuotaHistoryStore.defaultMaxSamplesPerCycle,
        deduplicationInterval: TimeInterval = QuotaHistoryStore.defaultDeduplicationInterval
    ) -> Bool {
        var didMutate = false
        for quota in quotas {
            let key = quota.canonicalKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            for observation in Self.observations(for: quota, key: key, at: now) {
                let changed = recordObservation(
                    observation,
                    maxSamplesPerCycle: maxSamplesPerCycle,
                    deduplicationInterval: deduplicationInterval
                )
                didMutate = didMutate || changed
            }
        }
        if didMutate {
            updatedAt = now
        }
        return didMutate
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
    ) -> Bool {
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
            return true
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
            return true
        }
        guard obs.capturedAt >= lastSample.capturedAt else { return false }

        if Self.isDuplicate(obs, of: lastSample, within: deduplicationInterval) {
            guard obs.capturedAt > active.lastCapturedAt else { return false }
            active.lastCapturedAt = obs.capturedAt
            windowSeries.activeCycle = active
            series[storageKey] = windowSeries
            return true
        }

        active.samples.append(newSample)
        active.resetsAt = obs.resetsAt ?? active.resetsAt
        active.windowDuration = obs.windowDuration
        active.lastCapturedAt = max(active.lastCapturedAt, obs.capturedAt)
        active.prune(maxSamples: maxSamplesPerCycle)
        windowSeries.activeCycle = active
        series[storageKey] = windowSeries
        return true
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

    public init(historyURL: URL = QuotaHistoryStore.defaultHistoryURL) {
        self.historyURL = historyURL
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Loads persisted quota history from disk. Missing files return an empty
    /// snapshot silently; malformed or oversized files log a warning and start fresh.
    public func load(maxBytes: Int = QuotaHistoryStore.maxHistoryBytes) -> QuotaHistorySnapshot {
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

    public func write(_ snapshot: QuotaHistorySnapshot) throws {
        let directory = historyURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Self.makeEncoder().encode(snapshot).write(to: historyURL, options: .atomic)
    }

    public func writeAsync(_ snapshot: QuotaHistorySnapshot) {
        writeQueue.async { [self] in
            do { try write(snapshot) } catch {
                ZMeterLogger.shared.warning(
                    "Failed to persist quota history: \(error.localizedDescription)",
                    category: "quota-history",
                    stage: "write"
                )
            }
        }
    }

    /// Waits for any queued background writes to finish (used by unit tests).
    public func flush() { writeQueue.sync {} }
}
