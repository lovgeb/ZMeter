import Foundation
import ZMeterCore
import ZMeterShared

extension StatusBarToken {
    func chipLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .gauge: L("Gauge", chinese: chinese)
        case .tokens: L("Tokens", chinese: chinese)
        case .sessionPercent: L("5h %", chinese: chinese)
        case .weeklyPercent: L("Weekly %", chinese: chinese)
        case .limitingPercent: L("Auto %", chinese: chinese)
        case .paceETA: L("Pace ETA", chinese: chinese)
        case .resetClock: L("Readout reset", chinese: chinese)
        case .spend: L("Readout spend", chinese: chinese)
        case let .separator(sep): sep.chipLabel(chinese: chinese)
        }
    }
}

extension StatusBarReadoutLayout {
    func summaryTitle(chinese: Bool = prefersChinese) -> String {
        if let matched = matchingReadoutMode {
            return matched.shortTitle(chinese: chinese)
        }
        return L("Custom", chinese: chinese)
    }

    static let compactDualPercentPreset = StatusBarReadoutLayout(tokens: [
        .gauge, .sessionPercent, .separator(.dot), .weeklyPercent
    ])

    static let paceAndResetPreset = StatusBarReadoutLayout(tokens: [
        .gauge, .sessionPercent, .separator(.dot), .paceETA, .separator(.dot), .resetClock
    ])
}

struct StatusBarTokenEvaluationContext {
    let tokens: String
    let spend: String
    let quotaOrientation: StatusBarQuotaOrientation
    let resetTimeDisplayStyle: ResetTimeDisplayStyle
    let paceSchedule: QuotaPaceSchedule
    let now: Date
    let calendar: Calendar
    let locale: Locale?
    let chinese: Bool

    init(
        tokens: String = "—",
        spend: String = "—",
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        paceSchedule: QuotaPaceSchedule = .default,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) {
        self.tokens = tokens
        self.spend = spend
        self.quotaOrientation = quotaOrientation
        self.resetTimeDisplayStyle = resetTimeDisplayStyle
        self.paceSchedule = paceSchedule
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.chinese = chinese
    }
}

extension StatusBarView {
    private enum ResolvedTokenPart {
        case text(String)
        case separator(StatusBarSeparator)

        var isSeparator: Bool {
            if case .separator = self { return true }
            return false
        }
    }

    /// Evaluates an ordered `StatusBarReadoutLayout` for a given `StatusBarQuotaItem`.
    /// - Returns `nil` when the layout contains no text metrics (e.g. `[.gauge]`).
    /// - Returns `"—"` when all requested text metrics are unavailable.
    /// - Strips leading, trailing, and adjacent duplicate separators after omitting missing metrics.
    static func evaluateLayout(
        _ layout: StatusBarReadoutLayout,
        item: StatusBarQuotaItem?,
        context: StatusBarTokenEvaluationContext
    ) -> String? {
        guard layout.hasTextMetrics else { return nil }
        var parts: [ResolvedTokenPart] = []
        parts.reserveCapacity(layout.tokens.count)

        for token in layout.tokens {
            switch token {
            case .gauge:
                continue
            case let .separator(sep):
                guard let last = parts.last, !last.isSeparator else { continue }
                parts.append(.separator(sep))
            default:
                if let formatted = evaluateMetricToken(token, item: item, context: context), !formatted.isEmpty {
                    parts.append(.text(formatted))
                }
            }
        }

        while parts.last?.isSeparator == true {
            parts.removeLast()
        }

        guard !parts.isEmpty else { return "—" }
        return joinResolvedParts(parts)
    }

    private static func joinResolvedParts(_ parts: [ResolvedTokenPart]) -> String {
        var result = ""
        var previousWasText = false
        for part in parts {
            switch part {
            case let .text(text):
                if previousWasText {
                    result += " "
                }
                result += text
                previousWasText = true
            case let .separator(sep):
                result += sep.renderedText
                previousWasText = false
            }
        }
        return result
    }

    private static func evaluateMetricToken(
        _ token: StatusBarToken,
        item: StatusBarQuotaItem?,
        context: StatusBarTokenEvaluationContext
    ) -> String? {
        switch token {
        case .gauge, .separator:
            nil
        case .tokens:
            context.tokens
        case .spend:
            context.spend
        case .sessionPercent:
            formattedPercent(item?.quota.sessionRemainingPercent, orientation: context.quotaOrientation)
        case .weeklyPercent:
            formattedPercent(item?.quota.weeklyRemainingPercent, orientation: context.quotaOrientation)
        case .limitingPercent:
            primaryPercentText(for: item, quotaOrientation: context.quotaOrientation)
        case .paceETA:
            paceETAText(for: item, context: context)
        case .resetClock:
            primaryResetText(
                for: item,
                style: context.resetTimeDisplayStyle,
                now: context.now,
                calendar: context.calendar,
                locale: context.locale,
                chinese: context.chinese
            )
        }
    }

    private static func formattedPercent(
        _ rawRemainingPercent: Double?,
        orientation: StatusBarQuotaOrientation
    ) -> String? {
        orientation.displayedPercent(fromRemaining: rawRemainingPercent)
            .flatMap(SafeNumerics.clampedRoundedPercent)
            .map { "\($0)%" }
    }

    static func paceETAText(
        for item: StatusBarQuotaItem?,
        context: StatusBarTokenEvaluationContext
    ) -> String? {
        guard let quota = item?.quota else { return nil }
        let assessment: QuotaPaceAssessment? = if item?.limitingWindow == .weekly {
            QuotaPaceCalculator.evaluateWeekly(
                for: quota,
                now: context.now,
                schedule: context.paceSchedule,
                calendar: context.calendar
            ) ?? QuotaPaceCalculator.evaluateSession(
                for: quota,
                now: context.now,
                schedule: context.paceSchedule,
                calendar: context.calendar
            )
        } else {
            QuotaPaceCalculator.evaluateSession(
                for: quota,
                now: context.now,
                schedule: context.paceSchedule,
                calendar: context.calendar
            ) ?? QuotaPaceCalculator.evaluateWeekly(
                for: quota,
                now: context.now,
                schedule: context.paceSchedule,
                calendar: context.calendar
            )
        }
        guard let assessment, assessment.hasProjection else { return nil }
        if assessment.isExhausted {
            return "0m"
        }
        guard let depletion = assessment.projectedDepletionInterval else { return nil }
        return QuotaPaceFormatter.compactDuration(depletion)
    }

    static func resolvedLayout(
        for item: StatusBarQuotaItem?,
        baseLayout: StatusBarReadoutLayout,
        providerLayouts: [String: StatusBarReadoutLayout]
    ) -> StatusBarReadoutLayout {
        guard let key = item?.quota.accountKey, let override = providerLayouts[key] else {
            return baseLayout
        }
        return override.sanitized
    }

    static func readoutText(
        mode: StatusBarQuotaMode,
        readoutLayout: StatusBarReadoutLayout,
        providerReadoutLayouts: [String: StatusBarReadoutLayout] = [:],
        context: StatusBarTokenEvaluationContext
    ) -> String? {
        let primary = mode.items.first
        let effective = resolvedLayout(
            for: primary,
            baseLayout: readoutLayout,
            providerLayouts: providerReadoutLayouts
        )
        return evaluateLayout(effective, item: primary, context: context)
    }
}
