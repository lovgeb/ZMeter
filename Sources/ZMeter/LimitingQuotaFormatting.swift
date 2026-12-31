import Foundation
import ZMeterCore
import ZMeterShared

extension QuotaWindowKind {
    func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .session: chinese ? "5小时" : "5h"
        case .weekly: chinese ? "本周" : "Weekly"
        }
    }

    func lowercaseTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .session: chinese ? "5小时" : "5h"
        case .weekly: chinese ? "本周" : "weekly"
        }
    }
}

/// Localized copy helpers for the active pace-weighted limiting quota selection.
enum LimitingQuotaFormatter {
    /// Live status banner shown in Menu Bar settings when `Auto: Limiting` is active, e.g.:
    /// - EN: `"Currently limiting: Claude · Weekly (runs out in 2h)"`
    /// - ZH: `"当前受限：Claude · 本周（预计 2h 后耗尽）"`
    static func settingsBannerText(
        for selection: LimitingQuotaSelection,
        orientation: StatusBarQuotaOrientation = .remaining,
        providerNameOverride: String? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        let providerName = providerNameOverride ?? selection.providerName
        let windowTitle = selection.window.displayTitle(chinese: chinese)
        let detail = statusDetail(for: selection, orientation: orientation, chinese: chinese)
        let prefix = L("Currently limiting", chinese: chinese)
        if chinese {
            return "\(prefix)：\(providerName) · \(windowTitle)（\(detail)）"
        }
        return "\(prefix): \(providerName) · \(windowTitle) (\(detail))"
    }

    /// Top limiting summary line rendered in the menu bar hover tooltip, e.g.:
    /// - EN: `"Limiting: Claude · Weekly 12% left · runs out in 2h · resets Thu 09:00"`
    /// - ZH: `"当前受限：Claude · 本周 剩 12% · 预计 2h 后耗尽 · 周四 09:00 重置"`
    static func tooltipHeaderLine(
        for selection: LimitingQuotaSelection,
        orientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .clockTime,
        providerNameOverride: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        let providerName = providerNameOverride ?? selection.providerName
        let prefix = L("Limiting", chinese: chinese)
        let windowTitle = selection.window.displayTitle(chinese: chinese)
        let percentLabel = percentFragment(
            remainingPercent: selection.remainingPercent,
            orientation: orientation,
            chinese: chinese
        )
        var segments: [String] = []
        if let percentLabel {
            segments.append("\(windowTitle) \(percentLabel)")
        } else {
            segments.append(windowTitle)
        }
        if let paceNote = paceDetail(for: selection, chinese: chinese) {
            segments.append(paceNote)
        }
        if let resetText = SharedDateFormatter.resetsLabel(
            for: selection.resetsAt,
            style: resetTimeDisplayStyle,
            now: now,
            detailed: false,
            capitalized: false,
            calendar: calendar,
            locale: locale ?? Locale(identifier: chinese ? "zh_CN" : "en_US_POSIX"),
            chinese: chinese
        ) {
            segments.append(resetText)
        }
        let body = segments.joined(separator: " · ")
        if chinese {
            return "\(prefix)：\(providerName) · \(body)"
        }
        return "\(prefix): \(providerName) · \(body)"
    }

    /// Concise VoiceOver fragment naming the active limiting provider and window.
    static func accessibilityFragment(
        for selection: LimitingQuotaSelection,
        providerNameOverride: String? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        let providerName = providerNameOverride ?? selection.providerName
        let windowTitle = selection.window.lowercaseTitle(chinese: chinese)
        let base = chinese
            ? "当前受限 \(providerName) \(windowTitle)"
            : "limiting \(providerName) \(windowTitle)"
        guard let paceNote = paceDetail(for: selection, chinese: chinese) else {
            return base
        }
        return chinese ? "\(base)（\(paceNote)）" : "\(base) (\(paceNote))"
    }

    private static func statusDetail(
        for selection: LimitingQuotaSelection,
        orientation: StatusBarQuotaOrientation,
        chinese: Bool
    ) -> String {
        if let paceNote = paceDetail(for: selection, chinese: chinese) {
            return paceNote
        }
        if let percent = percentFragment(
            remainingPercent: selection.remainingPercent,
            orientation: orientation,
            chinese: chinese
        ) {
            return percent
        }
        return chinese ? "剩余最低" : "lowest remaining"
    }

    private static func paceDetail(
        for selection: LimitingQuotaSelection,
        chinese: Bool
    ) -> String? {
        switch selection.tier {
        case .exhausted:
            return chinese ? "已用尽" : "depleted"
        case .predictedShortfall:
            guard let interval = selection.projectedDepletionInterval else { return nil }
            let duration = QuotaPaceFormatter.compactDuration(interval)
            return chinese ? "预计 \(duration) 后耗尽" : "runs out in \(duration)"
        case .remainingPercent:
            return nil
        }
    }

    private static func percentFragment(
        remainingPercent: Double,
        orientation: StatusBarQuotaOrientation,
        chinese: Bool
    ) -> String? {
        guard let pct = orientation.displayedPercent(fromRemaining: remainingPercent)
            .flatMap(SafeNumerics.clampedRoundedPercent) else { return nil }
        switch orientation {
        case .remaining:
            return chinese ? "剩 \(pct)%" : "\(pct)% left"
        case .used:
            return chinese ? "已用 \(pct)%" : "\(pct)% used"
        }
    }
}
