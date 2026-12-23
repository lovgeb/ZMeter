import Foundation

/// Shared `UserDefaults` domain so the headless `zmeter` CLI reads the exact
/// same preferences (`QuotaDisplaySettings`, subscriptions, CLI binary paths)
/// as `ZMeter.app` (`com.zmeter.menubar`).
public enum ZMeterDefaultsError: LocalizedError, Equatable {
    case invalidDomain(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidDomain(domain):
            "Invalid defaults domain: \(domain)"
        }
    }
}

public enum ZMeterDefaults {
    public static let appSuiteName = "com.zmeter.menubar"

    public static var shared: UserDefaults {
        if Bundle.main.bundleIdentifier == appSuiteName {
            return .standard
        }
        return UserDefaults(suiteName: appSuiteName) ?? .standard
    }

    public static func canonicalDomainName(for domain: String?) -> String {
        guard let raw = domain?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return appSuiteName
        }
        return raw
    }

    public static func userDefaults(forDomain domain: String?) -> UserDefaults {
        guard let raw = domain?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return shared
        }
        if raw == Bundle.main.bundleIdentifier {
            return .standard
        }
        return UserDefaults(suiteName: raw) ?? .standard
    }

    public static func resolveUserDefaults(forDomain domain: String?) throws -> UserDefaults {
        guard let raw = domain?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return shared
        }
        if raw == Bundle.main.bundleIdentifier {
            return .standard
        }
        guard let suite = UserDefaults(suiteName: raw) else {
            throw ZMeterDefaultsError.invalidDomain(raw)
        }
        return suite
    }
}

/// Zero-PII atomic snapshot persisted to `~/Library/Caches/ZMeter/snapshot.json`
/// by `ZMeter.app` and `zmeter --fresh`, and read in milliseconds by `zmeter statusline`.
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
        statusBarProviderKeys: [String] = []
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
    }

    public static func from(
        snapshot: UsageSnapshot?,
        quotas: [ProviderQuota],
        quotaUpdatedAt: Date?,
        isQuotaStale: Bool,
        liveAgents: [LiveAgent],
        statusBarProviderKeys: [String],
        generatedAt: Date = Date()
    ) -> CachedSnapshot {
        CachedSnapshot(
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
            statusBarProviderKeys: statusBarProviderKeys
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

    public func read(maxBytes: Int = SnapshotCache.maxCacheBytes) -> CachedSnapshot? {
        guard let data = BoundedFileReader.readData(at: cacheURL, maxBytes: maxBytes) else {
            return nil
        }
        return try? Self.makeDecoder().decode(CachedSnapshot.self, from: data)
    }

    public func write(_ snapshot: CachedSnapshot) throws {
        let fileManager = FileManager.default
        let directory = cacheURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path(percentEncoded: false)) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let data = try Self.makeEncoder().encode(snapshot)
        try data.write(to: cacheURL, options: .atomic)
    }

    public func writeAsync(_ snapshot: CachedSnapshot) {
        writeQueue.async { [self] in
            do {
                try write(snapshot)
            } catch {
                ZMeterLogger.shared.warning(
                    "Failed to persist snapshot cache: \(error.localizedDescription)",
                    category: "cache",
                    stage: "write"
                )
            }
        }
    }
}
