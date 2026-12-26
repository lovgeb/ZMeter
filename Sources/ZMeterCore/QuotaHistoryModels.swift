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

/// Classifies the result of recording quota observations into structural changes
/// (new cycle, reset transition, or appended sample) versus timestamp-only duplicate refreshes.
public struct QuotaHistoryRecordOutcome: Equatable, Sendable {
    public let hasStructuralChange: Bool
    public let capturedAtBySeriesKey: [String: Date]

    public var didUpdateCaptureTime: Bool { !capturedAtBySeriesKey.isEmpty }
    public var didMutate: Bool { hasStructuralChange || didUpdateCaptureTime }

    public init(hasStructuralChange: Bool, capturedAtBySeriesKey: [String: Date] = [:]) {
        self.hasStructuralChange = hasStructuralChange
        self.capturedAtBySeriesKey = capturedAtBySeriesKey
    }
}
