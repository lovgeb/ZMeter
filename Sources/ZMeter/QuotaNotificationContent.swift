import Foundation
import ZMeterCore
import ZMeterShared

enum QuotaNotificationContentBuilder {
    static func formatResetStamp(
        _ date: Date,
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        now: Date = Date()
    ) -> String {
        SharedDateFormatter.shortResetStamp(
            for: date,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
    }

    static func content(
        for event: QuotaAlertEvent,
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        now: Date = Date()
    ) -> (title: String, body: String) {
        let windowLabel = event.window.localizedLabel(chinese: chinese)
        let clickHint = L("Click to open ZMeter", chinese: chinese)

        switch event.kind {
        case let .low(remainingPercent, _, resetsAt):
            let stamp = resetsAt.map { formatResetStamp(
                $0,
                chinese: chinese,
                calendar: calendar,
                locale: locale,
                now: now
            ) }
            let ctx = WindowFormatContext(
                displayName: event.displayName, windowLabel: windowLabel, remainingPercent: remainingPercent,
                resetStamp: stamp, clickHint: clickHint, chinese: chinese
            )
            return formatLowContent(ctx)

        case let .pace(remainingPercent, projectedDepletionDate, shortfallBeforeReset, _):
            let ctx = PaceFormatContext(
                displayName: event.displayName, windowLabel: windowLabel, remainingPercent: remainingPercent,
                projectedDepletionDate: projectedDepletionDate, shortfallBeforeReset: shortfallBeforeReset,
                clickHint: clickHint, chinese: chinese, calendar: calendar, locale: locale, now: now
            )
            return paceContent(ctx)

        case let .reset(remainingPercent, resetsAt):
            let stamp = resetsAt.map { formatResetStamp(
                $0,
                chinese: chinese,
                calendar: calendar,
                locale: locale,
                now: now
            ) }
            let ctx = WindowFormatContext(
                displayName: event.displayName, windowLabel: windowLabel, remainingPercent: remainingPercent,
                resetStamp: stamp, clickHint: clickHint, chinese: chinese
            )
            return formatResetContent(ctx)

        case let .authExpired(source, reauthCommand):
            return authExpiredContent(
                source: source,
                reauthCommand: reauthCommand,
                clickHint: clickHint,
                chinese: chinese
            )
        }
    }

    private struct WindowFormatContext {
        let displayName: String
        let windowLabel: String
        let remainingPercent: Double
        let resetStamp: String?
        let clickHint: String
        let chinese: Bool
    }

    private static func formatLowContent(_ ctx: WindowFormatContext) -> (title: String, body: String) {
        let pct = SafeNumerics.clampedRoundedPercent(ctx.remainingPercent) ?? 0
        let title = ctx.chinese
            ? "\(ctx.displayName) \(ctx.windowLabel)配额偏低（剩 \(pct)%）"
            : "\(ctx.displayName) \(ctx.windowLabel) quota low (\(pct)% left)"
        guard let stamp = ctx.resetStamp else { return (title, ctx.clickHint) }
        let body = ctx.chinese
            ? "\(stamp) \(L("resets", chinese: true)) · \(ctx.clickHint)"
            : "\(L("Resets at", chinese: false)) \(stamp) · \(ctx.clickHint)"
        return (title, body)
    }

    private static func formatResetContent(_ ctx: WindowFormatContext) -> (title: String, body: String) {
        let pct = SafeNumerics.clampedRoundedPercent(ctx.remainingPercent) ?? 0
        let title = ctx.chinese
            ? "\(ctx.displayName) \(ctx.windowLabel)配额已重置（剩 \(pct)%）"
            : "\(ctx.displayName) \(ctx.windowLabel) quota reset (\(pct)% left)"
        if let stamp = ctx.resetStamp {
            let body = "\(L("Next reset", chinese: ctx.chinese)) \(stamp) · \(ctx.clickHint)"
            return (title, body)
        }
        let available = L("Quota is available again", chinese: ctx.chinese)
        return (title, "\(available) · \(ctx.clickHint)")
    }

    private struct PaceFormatContext {
        let displayName: String
        let windowLabel: String
        let remainingPercent: Double
        let projectedDepletionDate: Date
        let shortfallBeforeReset: TimeInterval
        let clickHint: String
        let chinese: Bool
        let calendar: Calendar
        let locale: Locale?
        let now: Date
    }

    private static func paceContent(_ ctx: PaceFormatContext) -> (title: String, body: String) {
        let pct = SafeNumerics.clampedRoundedPercent(ctx.remainingPercent) ?? 0
        let title = ctx.chinese
            ? "\(ctx.displayName) \(ctx.windowLabel)消耗过快（剩 \(pct)%）"
            : "\(ctx.displayName) \(ctx.windowLabel) pace warning (\(pct)% left)"
        let depletionStamp = formatResetStamp(
            ctx.projectedDepletionDate,
            chinese: ctx.chinese,
            calendar: ctx.calendar,
            locale: ctx.locale,
            now: ctx.now
        )
        let forecast: String
        if ctx.shortfallBeforeReset >= QuotaPaceCalculator.minReportableShortfall {
            let shortfall = QuotaPaceFormatter.compactDuration(ctx.shortfallBeforeReset)
            forecast = ctx.chinese
                ? "预计 \(depletionStamp) 用尽（早于重置 \(shortfall)）"
                : "Runs out around \(depletionStamp) (\(shortfall) before reset)"
        } else {
            forecast = ctx.chinese
                ? "预计 \(depletionStamp) 用尽"
                : "Runs out around \(depletionStamp)"
        }
        return (title, "\(forecast) · \(ctx.clickHint)")
    }

    private static func authExpiredContent(
        source: QuotaSource,
        reauthCommand: String?,
        clickHint: String,
        chinese: Bool
    ) -> (title: String, body: String) {
        let sourceName = source.displayName(chinese: chinese)
        let title = chinese
            ? "\(sourceName) 凭据已过期"
            : "\(sourceName) credentials expired"
        if let command = reauthCommand, !command.isEmpty {
            let body = chinese
                ? "在终端运行 \(command) · \(clickHint)"
                : "Run \(command) in Terminal · \(clickHint)"
            return (title, body)
        }
        let fallback = L("Sign in again in Providers & Keys", chinese: chinese)
        return (title, "\(fallback) · \(clickHint)")
    }

    static func testContent(
        thresholdPercent: Int,
        chinese: Bool = prefersChinese
    ) -> (title: String, body: String) {
        let threshold = QuotaDisplaySettings.sanitizeThreshold(thresholdPercent)
        let title = L("ZMeter quota alerts active", chinese: chinese)
        let clickHint = L("Click to open ZMeter", chinese: chinese)
        let body = chinese
            ? "剩余配额 ≤ \(threshold)% 时提醒 · \(clickHint)"
            : "Low-quota warning at \(threshold)% · \(clickHint)"
        return (title, body)
    }

    static func testContent(
        thresholds: [Int],
        paceAlertsEnabled: Bool = false,
        chinese: Bool = prefersChinese
    ) -> (title: String, body: String) {
        let cleaned = QuotaDisplaySettings.sanitizeThresholds(thresholds)
        if cleaned.count == 1, !paceAlertsEnabled {
            return testContent(thresholdPercent: cleaned[0], chinese: chinese)
        }

        let title = L("ZMeter quota alerts active", chinese: chinese)
        let clickHint = L("Click to open ZMeter", chinese: chinese)
        var parts: [String] = []

        if !cleaned.isEmpty {
            let separator = chinese ? "、" : ", "
            let list = cleaned.map { "\($0)%" }.joined(separator: separator)
            let tierCopy = chinese
                ? "剩余配额 ≤ \(list) 时提醒"
                : "Low-quota warnings at \(list)"
            parts.append(tierCopy)
        }

        if paceAlertsEnabled {
            parts.append(L("Fast burn alerts on", chinese: chinese))
        }

        if parts.isEmpty {
            parts.append(L("Quota alerts ready", chinese: chinese))
        }

        parts.append(clickHint)
        return (title, parts.joined(separator: " · "))
    }
}
