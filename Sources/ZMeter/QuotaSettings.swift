import Foundation

/// Visual presentation style for the 5h/weekly quota gauges in the macOS menu bar.
enum StatusBarQuotaStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    case rings
    case bars

    var id: String { rawValue }
}

/// Visual style for the inner (weekly) ring in the dual-ring status bar gauge.
enum StatusBarRingStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    case rainbowSegments
    case progressiveRainbow
    case monochrome

    var id: String { rawValue }
}

/// User-configured quota display preferences for both the macOS menu bar and
/// the Today card's supplementary quota section.
struct QuotaDisplaySettings: Codable, Equatable {
    static let maxStatusBarProviders = 3
    static let minStatusBarProviders = 1
    static let preferredDefaultKeys = ["z.ai", "google-one"]

    var statusBarStyle: StatusBarQuotaStyle = .rings
    var ringStyle: StatusBarRingStyle = .rainbowSegments
    var statusBarProviderKeys: [String] = []
    var todayCardProviderKeys: [String] = []
    var hasCustomized: Bool = false

    static let `default` = QuotaDisplaySettings()

    init(
        statusBarStyle: StatusBarQuotaStyle = .rings,
        ringStyle: StatusBarRingStyle = .rainbowSegments,
        statusBarProviderKeys: [String] = [],
        todayCardProviderKeys: [String] = [],
        hasCustomized: Bool = false
    ) {
        self.statusBarStyle = statusBarStyle
        self.ringStyle = ringStyle
        self.statusBarProviderKeys = Self.sanitizeKeys(
            statusBarProviderKeys,
            limit: Self.maxStatusBarProviders
        )
        self.todayCardProviderKeys = Self.sanitizeKeys(todayCardProviderKeys, limit: nil)
        self.hasCustomized = hasCustomized
    }

    private enum CodingKeys: String, CodingKey {
        case statusBarStyle
        case ringStyle
        case statusBarProviderKeys
        case todayCardProviderKeys
        case hasCustomized
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusBarStyle = try container.decodeIfPresent(StatusBarQuotaStyle.self, forKey: .statusBarStyle) ?? .rings
        ringStyle = try container.decodeIfPresent(StatusBarRingStyle.self, forKey: .ringStyle) ?? .rainbowSegments
        let rawBar = try container.decodeIfPresent([String].self, forKey: .statusBarProviderKeys) ?? []
        let rawToday = try container.decodeIfPresent([String].self, forKey: .todayCardProviderKeys) ?? []
        statusBarProviderKeys = Self.sanitizeKeys(rawBar, limit: Self.maxStatusBarProviders)
        todayCardProviderKeys = Self.sanitizeKeys(rawToday, limit: nil)
        hasCustomized = try container.decodeIfPresent(Bool.self, forKey: .hasCustomized) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusBarStyle, forKey: .statusBarStyle)
        try container.encode(ringStyle, forKey: .ringStyle)
        try container.encode(
            Self.sanitizeKeys(statusBarProviderKeys, limit: Self.maxStatusBarProviders),
            forKey: .statusBarProviderKeys
        )
        try container.encode(Self.sanitizeKeys(todayCardProviderKeys, limit: nil), forKey: .todayCardProviderKeys)
        try container.encode(hasCustomized, forKey: .hasCustomized)
    }

    /// Resolves the ordered list (up to 3) of window-quota providers shown in the menu bar.
    func resolvedStatusBarQuotas(from detected: [ProviderQuota]) -> [ProviderQuota] {
        let windowDetected = detected.filter(\.hasWindowQuota)
        let byKey = Dictionary(windowDetected.map { ($0.canonicalKey, $0) }, uniquingKeysWith: { first, _ in first })

        if !hasCustomized {
            let preferred = Self.preferredDefaultKeys.compactMap { byKey[$0] }
            if !preferred.isEmpty {
                return Array(preferred.prefix(Self.maxStatusBarProviders))
            }
            return Array(windowDetected.prefix(1))
        }

        return Array(
            statusBarProviderKeys
                .compactMap { byKey[$0] }
                .prefix(Self.maxStatusBarProviders)
        )
    }

    /// Resolves supplementary quotas for the Today card: opt-in only, and strictly
    /// excludes any provider currently shown in the menu bar.
    func resolvedTodayCardQuotas(from detected: [ProviderQuota]) -> [ProviderQuota] {
        guard hasCustomized else { return [] }
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected).map(\.canonicalKey))
        let byKey = Dictionary(
            detected.filter { !$0.metrics.isEmpty }.map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return todayCardProviderKeys.compactMap { key in
            guard !statusBarKeys.contains(key) else { return nil }
            return byKey[key]
        }
    }

    /// Combined active tracked quotas (menu bar + Today card) for tooltips.
    func activeTrackedQuotas(from detected: [ProviderQuota]) -> [ProviderQuota] {
        resolvedStatusBarQuotas(from: detected) + resolvedTodayCardQuotas(from: detected)
    }

    mutating func materializeDefaultsIfNeeded(from detected: [ProviderQuota]) {
        guard !hasCustomized else { return }
        statusBarProviderKeys = resolvedStatusBarQuotas(from: detected).map(\.canonicalKey)
        todayCardProviderKeys = []
        hasCustomized = true
    }

    mutating func setStyle(_ style: StatusBarQuotaStyle, detected _: [ProviderQuota]) {
        statusBarStyle = style
    }

    mutating func setRingStyle(_ style: StatusBarRingStyle) {
        ringStyle = style
    }

    mutating func toggleStatusBarProvider(_ rawKey: String, detected: [ProviderQuota]) {
        materializeDefaultsIfNeeded(from: detected)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }

        let activeWindowKeys = Set(detected.filter(\.hasWindowQuota).map(\.canonicalKey))

        if let index = statusBarProviderKeys.firstIndex(of: key) {
            var remaining = statusBarProviderKeys
            remaining.remove(at: index)
            // Keep at least 1 active provider when any window provider is available
            let activeBefore = statusBarProviderKeys.filter { activeWindowKeys.contains($0) }.count
            let activeAfter = remaining.filter { activeWindowKeys.contains($0) }.count
            if statusBarProviderKeys.count <= Self.minStatusBarProviders {
                return
            }
            if activeBefore > 0, activeAfter == 0 {
                return
            }
            statusBarProviderKeys = remaining
        } else {
            guard statusBarProviderKeys.count < Self.maxStatusBarProviders else { return }
            statusBarProviderKeys.append(key)
        }
    }

    mutating func moveStatusBarProvider(_ rawKey: String, offset: Int, detected: [ProviderQuota]) {
        materializeDefaultsIfNeeded(from: detected)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard let index = statusBarProviderKeys.firstIndex(of: key) else { return }
        let target = index + offset
        guard statusBarProviderKeys.indices.contains(target), target != index else { return }
        statusBarProviderKeys.swapAt(index, target)
    }

    mutating func toggleTodayCardProvider(_ rawKey: String, detected: [ProviderQuota]) {
        materializeDefaultsIfNeeded(from: detected)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected).map(\.canonicalKey))
        guard !statusBarKeys.contains(key) else { return }

        if let index = todayCardProviderKeys.firstIndex(of: key) {
            todayCardProviderKeys.remove(at: index)
        } else {
            todayCardProviderKeys.append(key)
        }
    }

    var sanitized: QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarStyle: statusBarStyle,
            ringStyle: ringStyle,
            statusBarProviderKeys: statusBarProviderKeys,
            todayCardProviderKeys: todayCardProviderKeys,
            hasCustomized: hasCustomized
        )
    }

    private static func sanitizeKeys(_ raw: [String], limit: Int?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = QuotaParser.canonicalKey(for: item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
            if let limit, result.count >= limit { break }
        }
        return result
    }
}

enum QuotaDisplayPersistence {
    static let defaultsKey = "quotaDisplaySettings.v1"

    static func load(from defaults: UserDefaults = .standard) -> QuotaDisplaySettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(QuotaDisplaySettings.self, from: data) else
        {
            return .default
        }
        return decoded.sanitized
    }

    static func save(_ settings: QuotaDisplaySettings, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings.sanitized) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
