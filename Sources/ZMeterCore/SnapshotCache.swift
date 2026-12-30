import Foundation

/// Shared `UserDefaults` domain for `ZMeter.app` (`com.zmeter.menubar`).
public enum ZMeterDefaults {
    public static let appSuiteName = "com.zmeter.menubar"

    public static var shared: UserDefaults {
        if Bundle.main.bundleIdentifier == appSuiteName {
            return .standard
        }
        return UserDefaults(suiteName: appSuiteName) ?? .standard
    }
}

/// Zero-PII atomic snapshot persisted to `~/Library/Caches/ZMeter/snapshot.json`
/// by `ZMeter.app`.
public struct CachedSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let generatedAt: Date
    public let quotaUpdatedAt: Date?
    public let isQuotaStale: Bool
    public let activeDays: Int
    public let today: Bucket
    public let week: Bucket
    public let month: Bucket
    public let all: Bucket
    public let agents: [AgentUsage]
    public let liveAgents: [LiveAgent]
    public let quotas: [ProviderQuota]
    public let statusBarProviderKeys: [String]
    public let periodProjects: [String: [ProjectPeriodUsage]]
    public let localRuntimes: [LocalRuntimeSnapshot]

    public init(
        schemaVersion: Int = CachedSnapshot.currentSchemaVersion,
        generatedAt: Date,
        quotaUpdatedAt: Date? = nil,
        isQuotaStale: Bool = false,
        activeDays: Int = 0,
        today: Bucket = Bucket(),
        week: Bucket = Bucket(),
        month: Bucket = Bucket(),
        all: Bucket = Bucket(),
        agents: [AgentUsage] = [],
        liveAgents: [LiveAgent] = [],
        quotas: [ProviderQuota] = [],
        statusBarProviderKeys: [String] = [],
        periodProjects: [String: [ProjectPeriodUsage]] = [:],
        localRuntimes: [LocalRuntimeSnapshot] = []
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.quotaUpdatedAt = quotaUpdatedAt
        self.isQuotaStale = isQuotaStale
        self.activeDays = activeDays
        self.today = today
        self.week = week
        self.month = month
        self.all = all
        self.agents = agents
        self.liveAgents = liveAgents
        self.quotas = quotas
        self.statusBarProviderKeys = statusBarProviderKeys
        self.periodProjects = periodProjects
        self.localRuntimes = localRuntimes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        quotaUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .quotaUpdatedAt)
        isQuotaStale = try container.decode(Bool.self, forKey: .isQuotaStale)
        activeDays = try container.decode(Int.self, forKey: .activeDays)
        today = try container.decode(Bucket.self, forKey: .today)
        week = try container.decode(Bucket.self, forKey: .week)
        month = try container.decode(Bucket.self, forKey: .month)
        all = try container.decode(Bucket.self, forKey: .all)
        agents = try container.decode([AgentUsage].self, forKey: .agents)
        liveAgents = try container.decode([LiveAgent].self, forKey: .liveAgents)
        quotas = try container.decode([ProviderQuota].self, forKey: .quotas)
        statusBarProviderKeys = try container.decode([String].self, forKey: .statusBarProviderKeys)
        periodProjects = try container.decodeIfPresent(
            [String: [ProjectPeriodUsage]].self,
            forKey: .periodProjects
        ) ?? [:]
        localRuntimes = try container.decodeIfPresent(
            [LocalRuntimeSnapshot].self,
            forKey: .localRuntimes
        ) ?? []
    }

    public static func from(
        snapshot: UsageSnapshot?,
        quotas: [ProviderQuota],
        quotaUpdatedAt: Date?,
        isQuotaStale: Bool,
        liveAgents: [LiveAgent],
        statusBarProviderKeys: [String],
        localRuntimes: [LocalRuntimeSnapshot] = [],
        generatedAt: Date = Date()
    ) -> CachedSnapshot {
        var periodProjects: [String: [ProjectPeriodUsage]] = [:]
        if let periods = snapshot?.periods {
            for (period, periodSnapshot) in periods where !periodSnapshot.projectTotals.isEmpty {
                periodProjects[period.rawValue] = periodSnapshot.projectTotals
            }
        }
        return CachedSnapshot(
            schemaVersion: currentSchemaVersion,
            generatedAt: generatedAt,
            quotaUpdatedAt: quotaUpdatedAt,
            isQuotaStale: isQuotaStale,
            activeDays: snapshot?.activeDays ?? 0,
            today: snapshot?.today ?? Bucket(),
            week: snapshot?.week ?? Bucket(),
            month: snapshot?.month ?? Bucket(),
            all: snapshot?.all ?? Bucket(),
            agents: snapshot?.agents ?? [],
            liveAgents: liveAgents,
            quotas: quotas,
            statusBarProviderKeys: statusBarProviderKeys,
            periodProjects: periodProjects,
            localRuntimes: localRuntimes
        )
    }

    public func ageSeconds(relativeTo now: Date = Date()) -> TimeInterval {
        max(0, now.timeIntervalSince(generatedAt))
    }

    public func isStale(maxAge: TimeInterval, now: Date = Date()) -> Bool {
        ageSeconds(relativeTo: now) > maxAge
    }

    /// Compares all semantic payload fields while ignoring `generatedAt`.
    public func hasSameSemanticContent(as other: CachedSnapshot) -> Bool {
        schemaVersion == other.schemaVersion
            && quotaUpdatedAt == other.quotaUpdatedAt
            && isQuotaStale == other.isQuotaStale
            && activeDays == other.activeDays
            && today == other.today
            && week == other.week
            && month == other.month
            && all == other.all
            && agents == other.agents
            && liveAgents == other.liveAgents
            && quotas == other.quotas
            && statusBarProviderKeys == other.statusBarProviderKeys
            && periodProjects == other.periodProjects
            && localRuntimes == other.localRuntimes
    }
}

/// Atomic JSON cache writer and reader for `~/Library/Caches/ZMeter/snapshot.json`.
/// Uses `Data.write(to:options:.atomic)` so concurrent terminal statuslines
/// never observe a partially written file.
public final class SnapshotCache: @unchecked Sendable {
    public static let shared = SnapshotCache()
    public static let maxCacheBytes = BoundedFileReader.maxSnapshotCacheBytes

    public static var defaultCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches/ZMeter", directoryHint: .isDirectory)
            .appending(component: "snapshot.json", directoryHint: .notDirectory)
    }

    public let cacheURL: URL
    private let writeQueue = DispatchQueue(label: "zmeter.snapshot.cache", qos: .utility)

    public init(cacheURL: URL = SnapshotCache.defaultCacheURL) {
        self.cacheURL = cacheURL
    }

    public static func makeEncoder() -> JSONEncoder {
        JSONFilePersistence.makeISO8601Encoder()
    }

    public static func makeDecoder() -> JSONDecoder {
        JSONFilePersistence.makeISO8601Decoder()
    }

    public func read(maxBytes: Int = SnapshotCache.maxCacheBytes) -> CachedSnapshot? {
        guard let data = BoundedFileReader.readData(at: cacheURL, maxBytes: maxBytes) else {
            return nil
        }
        return try? Self.makeDecoder().decode(CachedSnapshot.self, from: data)
    }

    public func write(_ snapshot: CachedSnapshot) throws {
        try JSONFilePersistence.writeAtomically(
            snapshot,
            to: cacheURL,
            encoder: Self.makeEncoder()
        )
    }

    public func writeAsync(_ snapshot: CachedSnapshot) {
        JSONFilePersistence.writeAsync(
            snapshot,
            to: cacheURL,
            on: writeQueue,
            failureMessagePrefix: "Failed to persist snapshot cache",
            logCategory: "cache"
        )
    }
}
