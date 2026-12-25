import Foundation

/// ANSI terminal color mode for `zmeter statusline`.
public enum StatuslineANSIMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case off
    case basic
    case pace

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .off: L("Off", chinese: chinese)
        case .basic: L("Basic", chinese: chinese)
        case .pace: L("Pace", chinese: chinese)
        }
    }
}

/// Toggleable segments for the configurable `zmeter statusline` output.
public enum StatuslineSegment: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case session5h
    case weekly7d
    case progressBar
    case resetTime
    case cost
    case pace
    case tokens

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .session5h: L("5h Quota", chinese: chinese)
        case .weekly7d: L("7d Quota", chinese: chinese)
        case .progressBar: L("Progress Bar", chinese: chinese)
        case .resetTime: L("Reset Time", chinese: chinese)
        case .cost: L("Cost", chinese: chinese)
        case .pace: L("Pace", chinese: chinese)
        case .tokens: L("Tokens", chinese: chinese)
        }
    }
}

/// Shared statusline configuration read by both the macOS Settings builder and `zmeter statusline`.
public struct StatuslineConfig: Codable, Equatable, Sendable {
    public var show5h: Bool = true
    public var show7d: Bool = true
    public var showProgressBar: Bool = false
    public var showPace: Bool = false
    public var showResetCountdown: Bool = false
    public var showTokens: Bool = true
    public var showCost: Bool = false
    public var ansiMode: StatuslineANSIMode = .off
    public var providerFilter: String?

    public static let `default` = StatuslineConfig()

    public init(
        show5h: Bool = true,
        show7d: Bool = true,
        showProgressBar: Bool = false,
        showPace: Bool = false,
        showResetCountdown: Bool = false,
        showTokens: Bool = true,
        showCost: Bool = false,
        ansiMode: StatuslineANSIMode = .off,
        providerFilter: String? = nil
    ) {
        self.show5h = show5h
        self.show7d = show7d
        self.showProgressBar = showProgressBar
        self.showPace = showPace
        self.showResetCountdown = showResetCountdown
        self.showTokens = showTokens
        self.showCost = showCost
        self.ansiMode = ansiMode
        self.providerFilter = Self.sanitizeProviderFilter(providerFilter)
    }

    private enum CodingKeys: String, CodingKey {
        case show5h
        case show7d
        case showProgressBar
        case showPace
        case showResetCountdown
        case showTokens
        case showCost
        case ansiMode
        case providerFilter
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        show5h = try container.decodeIfPresent(Bool.self, forKey: .show5h) ?? true
        show7d = try container.decodeIfPresent(Bool.self, forKey: .show7d) ?? true
        showProgressBar = try container.decodeIfPresent(Bool.self, forKey: .showProgressBar) ?? false
        showPace = try container.decodeIfPresent(Bool.self, forKey: .showPace) ?? false
        showResetCountdown = try container.decodeIfPresent(Bool.self, forKey: .showResetCountdown) ?? false
        showTokens = try container.decodeIfPresent(Bool.self, forKey: .showTokens) ?? true
        showCost = try container.decodeIfPresent(Bool.self, forKey: .showCost) ?? false
        ansiMode = try container.decodeIfPresent(StatuslineANSIMode.self, forKey: .ansiMode) ?? .off
        let rawFilter = try container.decodeIfPresent(String.self, forKey: .providerFilter)
        providerFilter = Self.sanitizeProviderFilter(rawFilter)
    }

    public func isEnabled(_ segment: StatuslineSegment) -> Bool {
        switch segment {
        case .session5h: show5h
        case .weekly7d: show7d
        case .progressBar: showProgressBar
        case .resetTime: showResetCountdown
        case .cost: showCost
        case .pace: showPace
        case .tokens: showTokens
        }
    }

    public mutating func toggle(_ segment: StatuslineSegment) {
        switch segment {
        case .session5h: show5h.toggle()
        case .weekly7d: show7d.toggle()
        case .progressBar: showProgressBar.toggle()
        case .resetTime: showResetCountdown.toggle()
        case .cost: showCost.toggle()
        case .pace: showPace.toggle()
        case .tokens: showTokens.toggle()
        }
    }

    public var sanitized: StatuslineConfig {
        StatuslineConfig(
            show5h: show5h,
            show7d: show7d,
            showProgressBar: showProgressBar,
            showPace: showPace,
            showResetCountdown: showResetCountdown,
            showTokens: showTokens,
            showCost: showCost,
            ansiMode: ansiMode,
            providerFilter: providerFilter
        )
    }

    private static func sanitizeProviderFilter(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = SubscriptionAttribution.canonicalKey(for: raw)
        return key.isEmpty ? nil : key
    }
}

public enum StatuslineConfigPersistence {
    public static let defaultsKey = "statuslineConfig.v1"

    public static func load(from defaults: UserDefaults = ZMeterDefaults.shared) -> StatuslineConfig {
        guard let data = defaults.data(forKey: defaultsKey), let decoded = try? JSONDecoder().decode(
            StatuslineConfig.self,
            from: data
        ) else {
            return .default
        }
        return decoded.sanitized
    }

    public static func save(_ config: StatuslineConfig, to defaults: UserDefaults = ZMeterDefaults.shared) {
        guard let data = try? JSONEncoder().encode(config.sanitized) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
