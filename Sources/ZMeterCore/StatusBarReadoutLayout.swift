import Foundation

/// Separator glyph inserted between menu bar readout metric tokens.
public enum StatusBarSeparator: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case dot
    case pipe
    case slash
    case space

    public var id: String { rawValue }

    /// Rendered separator string placed between adjacent formatted metric tokens.
    public var renderedText: String {
        switch self {
        case .dot: " · "
        case .pipe: " | "
        case .slash: " / "
        case .space: " "
        }
    }

    /// Compact glyph shown on palette buttons and active separator chips.
    public func chipLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .dot: "·"
        case .pipe: "|"
        case .slash: "/"
        case .space: L("Space", chinese: chinese)
        }
    }
}

/// Composable token unit for menu bar readout layouts.
public enum StatusBarToken: Equatable, Hashable, Sendable {
    case gauge
    case tokens
    case sessionPercent
    case weeklyPercent
    case limitingPercent
    case paceETA
    case resetClock
    case spend
    case separator(StatusBarSeparator)

    public static let allMetricTokens: [StatusBarToken] = [
        .gauge,
        .tokens,
        .sessionPercent,
        .weeklyPercent,
        .limitingPercent,
        .paceETA,
        .resetClock,
        .spend
    ]

    public var isSeparator: Bool {
        if case .separator = self { return true }
        return false
    }

    public var isGlobalMetric: Bool {
        self == .tokens || self == .spend
    }

    public var isPerProviderMetric: Bool {
        switch self {
        case .sessionPercent, .weeklyPercent, .limitingPercent, .paceETA, .resetClock:
            true
        case .gauge, .tokens, .spend, .separator:
            false
        }
    }

    public var tracksStatusBarTime: Bool {
        self == .resetClock || self == .paceETA
    }

    public var stableIdentifier: String {
        switch self {
        case .gauge: "gauge"
        case .tokens: "tokens"
        case .sessionPercent: "sessionPercent"
        case .weeklyPercent: "weeklyPercent"
        case .limitingPercent: "limitingPercent"
        case .paceETA: "paceETA"
        case .resetClock: "resetClock"
        case .spend: "spend"
        case let .separator(sep): "separator:\(sep.rawValue)"
        }
    }

    private static let nonSeparatorIdentifierMap: [String: StatusBarToken] = [
        "gauge": .gauge,
        "tokens": .tokens,
        "sessionPercent": .sessionPercent,
        "weeklyPercent": .weeklyPercent,
        "limitingPercent": .limitingPercent,
        "paceETA": .paceETA,
        "resetClock": .resetClock,
        "spend": .spend
    ]

    public init?(stableIdentifier: String) {
        if let token = Self.nonSeparatorIdentifierMap[stableIdentifier] {
            self = token
            return
        }
        let prefix = "separator:"
        guard stableIdentifier.hasPrefix(prefix) else { return nil }
        let raw = String(stableIdentifier.dropFirst(prefix.count))
        guard let sep = StatusBarSeparator(rawValue: raw) else { return nil }
        self = .separator(sep)
    }
}

extension StatusBarToken: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let token = StatusBarToken(stableIdentifier: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown StatusBarToken: \(raw)"
            )
        }
        self = token
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(stableIdentifier)
    }
}

/// Sanitized ordered list of menu bar readout tokens.
public struct StatusBarReadoutLayout: Codable, Equatable, Hashable, Sendable {
    public static let maxTokenCount = 16
    public static let fallback = StatusBarReadoutLayout(tokens: [.gauge])

    public let tokens: [StatusBarToken]

    public init(tokens: [StatusBarToken]) {
        self.tokens = Self.sanitize(tokens)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTokens = try container.decodeIfPresent([StatusBarToken].self, forKey: .tokens) ?? []
        tokens = Self.sanitize(rawTokens)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.sanitize(tokens), forKey: .tokens)
    }

    private enum CodingKeys: String, CodingKey {
        case tokens
    }

    public var sanitized: StatusBarReadoutLayout {
        StatusBarReadoutLayout(tokens: tokens)
    }

    public static func preset(for mode: StatusBarReadoutMode) -> StatusBarReadoutLayout {
        switch mode {
        case .tokens:
            StatusBarReadoutLayout(tokens: [.gauge, .tokens])
        case .percent:
            StatusBarReadoutLayout(tokens: [.gauge, .limitingPercent])
        case .resetCountdown:
            StatusBarReadoutLayout(tokens: [.gauge, .resetClock])
        case .percentAndReset:
            StatusBarReadoutLayout(tokens: [.gauge, .limitingPercent, .separator(.dot), .resetClock])
        case .spend:
            StatusBarReadoutLayout(tokens: [.gauge, .spend])
        case .iconOnly:
            StatusBarReadoutLayout(tokens: [.gauge])
        }
    }

    /// Returns the matching legacy `StatusBarReadoutMode` preset, or `nil` for custom layouts.
    public var matchingReadoutMode: StatusBarReadoutMode? {
        for mode in StatusBarReadoutMode.allCases where self == Self.preset(for: mode) {
            return mode
        }
        return nil
    }

    public var includesGauge: Bool {
        tokens.contains(.gauge)
    }

    public var hasTextMetrics: Bool {
        tokens.contains { !$0.isSeparator && $0 != .gauge }
    }

    public var hasPerProviderMetrics: Bool {
        tokens.contains(where: \.isPerProviderMetric)
    }

    public var hasGlobalMetrics: Bool {
        tokens.contains(where: \.isGlobalMetric)
    }

    public var includesSpend: Bool {
        tokens.contains(.spend)
    }

    public var includesResetClock: Bool {
        tokens.contains(.resetClock)
    }

    public var includesPaceETA: Bool {
        tokens.contains(.paceETA)
    }

    public var tracksStatusBarTime: Bool {
        tokens.contains(where: \.tracksStatusBarTime)
    }

    /// Whether this layout can render per-provider rows in `.mergedStacked` mode.
    public var isPerProviderStackedCompatible: Bool {
        hasPerProviderMetrics && !hasGlobalMetrics
    }

    /// Returns a copy with global tokens (`.tokens`, `.spend`) removed and separators collapsed.
    public func omittingGlobalTokens() -> StatusBarReadoutLayout {
        StatusBarReadoutLayout(tokens: tokens.filter { !$0.isGlobalMetric })
    }

    /// Sanitizes an arbitrary token list:
    /// - caps length at `maxTokenCount`
    /// - strips leading, trailing, and duplicate adjacent separators
    /// - falls back to `[.gauge]` if no visible non-separator token remains
    public static func sanitize(_ raw: [StatusBarToken]) -> [StatusBarToken] {
        var cleaned: [StatusBarToken] = []
        cleaned.reserveCapacity(min(raw.count, maxTokenCount))
        for token in raw {
            if cleaned.count >= maxTokenCount { break }
            if token.isSeparator {
                guard let last = cleaned.last, !last.isSeparator else { continue }
                cleaned.append(token)
            } else {
                cleaned.append(token)
            }
        }
        while cleaned.last?.isSeparator == true {
            cleaned.removeLast()
        }
        let hasVisible = cleaned.contains { !$0.isSeparator }
        return hasVisible ? cleaned : [.gauge]
    }
}

public extension QuotaDisplaySettings {
    /// Effective global menu bar token layout, falling back to the legacy `readoutMode` preset.
    var effectiveReadoutLayout: StatusBarReadoutLayout {
        readoutLayout?.sanitized ?? StatusBarReadoutLayout.preset(for: readoutMode)
    }

    /// Optional per-provider readout layout override for the given provider/account key.
    func customReadoutLayout(forProvider rawKey: String) -> StatusBarReadoutLayout? {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return nil }
        return providerReadoutLayouts[key]?.sanitized
    }

    /// Resolved readout layout for a specific provider (or global layout when `rawKey` is `nil`).
    func resolvedReadoutLayout(forProvider rawKey: String?) -> StatusBarReadoutLayout {
        guard let rawKey, let custom = customReadoutLayout(forProvider: rawKey) else {
            return effectiveReadoutLayout
        }
        return custom
    }

    /// All active readout layouts (global plus any per-provider overrides).
    var allEffectiveReadoutLayouts: [StatusBarReadoutLayout] {
        [effectiveReadoutLayout] + providerReadoutLayouts.values.map(\.sanitized)
    }

    /// Whether any active layout contains a time-sensitive token (`.resetClock` or `.paceETA`).
    var tracksStatusBarTimeInStatusBar: Bool {
        allEffectiveReadoutLayouts.contains(where: \.tracksStatusBarTime)
    }

    /// Whether any active layout renders spend in the menu bar.
    var includesSpendInStatusBar: Bool {
        allEffectiveReadoutLayouts.contains(where: \.includesSpend)
    }

    mutating func setReadoutLayout(_ layout: StatusBarReadoutLayout) {
        let clean = layout.sanitized
        if let matched = clean.matchingReadoutMode {
            readoutMode = matched
            readoutLayout = nil
        } else {
            readoutLayout = clean
        }
    }

    mutating func setProviderReadoutLayout(_ layout: StatusBarReadoutLayout?, forProvider rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        if let layout {
            providerReadoutLayouts[key] = layout.sanitized
        } else {
            providerReadoutLayouts.removeValue(forKey: key)
        }
    }
}

extension QuotaDisplaySettings {
    static func sanitizeProviderReadoutLayouts(
        _ raw: [String: StatusBarReadoutLayout]
    ) -> [String: StatusBarReadoutLayout] {
        var result: [String: StatusBarReadoutLayout] = [:]
        let orderedKeys = raw.keys.sorted { lhs, rhs in
            let lhsCanonical = QuotaParser.accountKey(for: lhs) == lhs
            let rhsCanonical = QuotaParser.accountKey(for: rhs) == rhs
            if lhsCanonical != rhsCanonical {
                return lhsCanonical
            }
            return lhs < rhs
        }
        for rawKey in orderedKeys {
            let key = QuotaParser.accountKey(for: rawKey)
            guard !key.isEmpty, result[key] == nil, let layout = raw[rawKey] else { continue }
            result[key] = layout.sanitized
        }
        return result
    }
}
