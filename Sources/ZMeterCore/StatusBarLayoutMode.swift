import Foundation

/// Explains why a requested `StatusBarLayoutMode` currently falls back to `.mergedHorizontal`.
public enum StatusBarLayoutFallbackReason: Equatable, Hashable, Sendable {
    case autoLimitingActive
    case frontmostAppActive
    case stackedRequiresTwoProviders(currentCount: Int)
    case stackedRequiresPerProviderReadout(StatusBarReadoutMode)
}

/// Resolved menu bar layout mode paired with any active fallback reason.
public struct StatusBarLayoutResolution: Equatable, Hashable, Sendable {
    public let requestedMode: StatusBarLayoutMode
    public let effectiveMode: StatusBarLayoutMode
    public let fallbackReason: StatusBarLayoutFallbackReason?

    public init(
        requestedMode: StatusBarLayoutMode,
        effectiveMode: StatusBarLayoutMode,
        fallbackReason: StatusBarLayoutFallbackReason? = nil
    ) {
        self.requestedMode = requestedMode
        self.effectiveMode = effectiveMode
        self.fallbackReason = fallbackReason
    }

    public var isFallingBack: Bool {
        fallbackReason != nil
    }
}

/// Layout mode for rendering multiple providers in the macOS menu bar.
public enum StatusBarLayoutMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case mergedHorizontal
    case mergedStacked
    case separateItems

    public var id: String { rawValue }

    /// Evaluates whether this layout mode can be rendered for the given provider count,
    /// source mode, and readout mode, or whether it falls back to `.mergedHorizontal`.
    public func resolve(
        shownCount: Int,
        sourceMode: StatusBarQuotaSourceMode,
        readoutMode: StatusBarReadoutMode
    ) -> StatusBarLayoutResolution {
        resolve(
            shownCount: shownCount,
            sourceMode: sourceMode,
            readoutLayout: StatusBarReadoutLayout.preset(for: readoutMode)
        )
    }

    /// Evaluates whether this layout mode can be rendered for the given provider count,
    /// source mode, and effective readout token layout, or whether it falls back to `.mergedHorizontal`.
    public func resolve(
        shownCount: Int,
        sourceMode: StatusBarQuotaSourceMode,
        readoutLayout: StatusBarReadoutLayout
    ) -> StatusBarLayoutResolution {
        switch self {
        case .mergedHorizontal:
            StatusBarLayoutResolution(
                requestedMode: .mergedHorizontal,
                effectiveMode: .mergedHorizontal
            )
        case .separateItems:
            Self.resolveSeparateItems(shownCount: shownCount, sourceMode: sourceMode)
        case .mergedStacked:
            Self.resolveMergedStacked(
                shownCount: shownCount,
                sourceMode: sourceMode,
                readoutLayout: readoutLayout
            )
        }
    }

    private static func resolveSeparateItems(
        shownCount: Int,
        sourceMode: StatusBarQuotaSourceMode
    ) -> StatusBarLayoutResolution {
        if sourceMode == .autoLimiting {
            return StatusBarLayoutResolution(
                requestedMode: .separateItems,
                effectiveMode: .mergedHorizontal,
                fallbackReason: .autoLimitingActive
            )
        }
        if sourceMode == .frontmostApp {
            return StatusBarLayoutResolution(
                requestedMode: .separateItems,
                effectiveMode: .mergedHorizontal,
                fallbackReason: .frontmostAppActive
            )
        }
        return StatusBarLayoutResolution(
            requestedMode: .separateItems,
            effectiveMode: shownCount > 0 ? .separateItems : .mergedHorizontal
        )
    }

    private static func resolveMergedStacked(
        shownCount: Int,
        sourceMode: StatusBarQuotaSourceMode,
        readoutLayout: StatusBarReadoutLayout
    ) -> StatusBarLayoutResolution {
        if sourceMode == .autoLimiting {
            return StatusBarLayoutResolution(
                requestedMode: .mergedStacked,
                effectiveMode: .mergedHorizontal,
                fallbackReason: .autoLimitingActive
            )
        }
        guard shownCount == 2 else {
            return StatusBarLayoutResolution(
                requestedMode: .mergedStacked,
                effectiveMode: .mergedHorizontal,
                fallbackReason: .stackedRequiresTwoProviders(currentCount: shownCount)
            )
        }
        guard readoutLayout.isPerProviderStackedCompatible else {
            let fallbackMode = readoutLayout.matchingReadoutMode ?? (readoutLayout.hasTextMetrics ? .tokens : .iconOnly)
            return StatusBarLayoutResolution(
                requestedMode: .mergedStacked,
                effectiveMode: .mergedHorizontal,
                fallbackReason: .stackedRequiresPerProviderReadout(fallbackMode)
            )
        }
        return StatusBarLayoutResolution(
            requestedMode: .mergedStacked,
            effectiveMode: .mergedStacked
        )
    }
}

public extension StatusBarReadoutMode {
    var isGlobalReadout: Bool {
        self == .tokens || self == .spend
    }

    var isPerProviderReadout: Bool {
        switch self {
        case .percent, .resetCountdown, .percentAndReset:
            true
        case .tokens, .spend, .iconOnly:
            false
        }
    }
}

public extension QuotaDisplaySettings {
    mutating func setStatusBarLayoutMode(_ mode: StatusBarLayoutMode) {
        statusBarLayoutMode = mode
    }
}
