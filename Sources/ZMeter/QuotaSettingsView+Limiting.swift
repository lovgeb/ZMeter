import SwiftUI
import ZMeterCore
import ZMeterShared

struct AutoLimitingProviderRowState: Equatable {
    let accountKey: String
    let displayName: String
    let isEligible: Bool
    let isLimitingProvider: Bool
    let limitingWindow: QuotaWindowKind?
}

private struct LimitingMetricChipStyle {
    let label: String
    let percentText: String
    let remainingPercent: Double?
    let isLimiting: Bool
    let isEligible: Bool
}

extension StatusBarQuotaSourceMode {
    var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    func shortTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .pinned: L("Pinned", chinese: chinese)
        case .autoLimiting: L("Auto: Limiting", chinese: chinese)
        case .frontmostApp: L("Frontmost App", chinese: chinese)
        }
    }
}

extension QuotaSettingsView {
    func autoLimitingHeaderBadge(colorScheme: ColorScheme) -> some View {
        let tint = SharedQuotaColors.positive(for: colorScheme)
        return Text(L("Auto"))
            .font(ZType.microSemibold)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(tint.opacity(colorScheme == .dark ? 0.16 : 0.12), in: Capsule())
    }

    func frontmostAppHeaderBadge(colorScheme: ColorScheme) -> some View {
        let tint = SharedQuotaColors.maintenance(for: colorScheme)
        return Text(L("Frontmost"))
            .font(ZType.microSemibold)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(tint.opacity(colorScheme == .dark ? 0.16 : 0.12), in: Capsule())
    }

    func frontmostAppFallbackNotice(colorScheme: ColorScheme) -> some View {
        let tint = SharedQuotaColors.maintenance(for: colorScheme)
        return HStack(alignment: .center, spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(L("Follows the active AI app; falls back to pinned providers below."))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            tint.opacity(colorScheme == .dark ? 0.12 : 0.08),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(tint.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        }
    }

    func menuBarSourceRow(reduceMotion: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Source"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            CapsuleSegmentedPicker(
                options: StatusBarQuotaSourceMode.allCases,
                title: { $0.shortTitle },
                selection: Binding(
                    get: { store.quotaSettings.statusBarSourceMode },
                    set: { mode in
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            store.setStatusBarSourceMode(mode)
                        }
                    }
                ),
                expandEqually: true
            )
        }
    }

    @ViewBuilder
    func autoLimitingContent(
        allDetectedWindowQuotas: [ProviderQuota],
        colorScheme: ColorScheme,
        reduceMotion: Bool
    ) -> some View {
        let settings = store.quotaSettings
        let limitingSelection = store.limitingQuotaSelection

        if let selection = limitingSelection {
            autoLimitingStatusBanner(
                selection: selection,
                orientation: settings.quotaOrientation,
                colorScheme: colorScheme
            )
        } else {
            Text(
                allDetectedWindowQuotas.isEmpty
                    ? L("No 5h/weekly quota detected")
                    : L("All quota providers hidden")
            )
            .font(ZType.micro)
            .foregroundStyle(.secondary)
            .padding(.vertical, 2)
        }

        if !allDetectedWindowQuotas.isEmpty {
            eligibleProvidersList(
                allDetectedWindowQuotas: allDetectedWindowQuotas,
                colorScheme: colorScheme,
                reduceMotion: reduceMotion
            )
        }
    }

    private func eligibleProvidersList(
        allDetectedWindowQuotas: [ProviderQuota],
        colorScheme: ColorScheme,
        reduceMotion: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("ELIGIBLE PROVIDERS"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            VStack(spacing: 0) {
                ForEach(Array(allDetectedWindowQuotas.enumerated()), id: \.element.accountKey) { index, quota in
                    if index > 0 {
                        Divider()
                            .opacity(0.45)
                            .padding(.horizontal, 8)
                    }
                    autoLimitingProviderRow(
                        quota: quota,
                        colorScheme: colorScheme,
                        reduceMotion: reduceMotion
                    )
                }
            }
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                        lineWidth: 0.5
                    )
            }
        }
    }

    private func autoLimitingStatusBanner(
        selection: LimitingQuotaSelection,
        orientation: StatusBarQuotaOrientation,
        colorScheme: ColorScheme
    ) -> some View {
        let accent = bannerTint(for: selection, colorScheme: colorScheme)
        let providerName = PersonalInfoRedaction.limitingProviderName(
            providerKey: selection.providerKey,
            fallbackName: selection.providerName,
            in: store.quotas,
            hidePersonalInfo: store.quotaSettings.hidePersonalInfo
        )
        let bannerText = LimitingQuotaFormatter.settingsBannerText(
            for: selection,
            orientation: orientation,
            providerNameOverride: providerName
        )
        return HStack(alignment: .center, spacing: 6) {
            Circle()
                .fill(accent)
                .frame(width: 6, height: 6)
            Text(bannerText)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            accent.opacity(colorScheme == .dark ? 0.12 : 0.08),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(accent.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
    }

    static func autoLimitingRowState(
        for quota: ProviderQuota,
        in allQuotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        limitingSelection: LimitingQuotaSelection?
    ) -> AutoLimitingProviderRowState {
        let accountKey = quota.accountKey
        let isEligible = !settings.isProviderHidden(accountKey)
        let isLimitingProvider = isEligible && limitingSelection?.providerKey == accountKey
        let displayName = quota.displayTitle(in: allQuotas, hidePersonalInfo: settings.hidePersonalInfo)
        return AutoLimitingProviderRowState(
            accountKey: accountKey,
            displayName: displayName,
            isEligible: isEligible,
            isLimitingProvider: isLimitingProvider,
            limitingWindow: isLimitingProvider ? limitingSelection?.window : nil
        )
    }

    private func autoLimitingProviderRow(
        quota: ProviderQuota,
        colorScheme: ColorScheme,
        reduceMotion: Bool
    ) -> some View {
        let rowState = Self.autoLimitingRowState(
            for: quota,
            in: store.quotas,
            settings: store.quotaSettings,
            limitingSelection: store.limitingQuotaSelection
        )
        let actionHint = rowState.isEligible ? L("Exclude from auto-selection") : L("Include in auto-selection")
        return Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                if rowState.isEligible {
                    store.hideQuotaProvider(rowState.accountKey)
                } else {
                    store.unhideQuotaProvider(rowState.accountKey)
                }
            }
        } label: {
            HStack(alignment: .center, spacing: 7) {
                Image(systemName: rowState.isEligible ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(
                        rowState.isEligible
                            ? SharedQuotaColors.positive(for: colorScheme)
                            : Color.secondary.opacity(0.65)
                    )
                Text(rowState.displayName)
                    .font(rowState.isLimitingProvider ? ZType.rowTitleBold : ZType.rowTitle)
                    .foregroundStyle(rowState.isEligible ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                autoLimitingWindowReadout(
                    quota: quota,
                    limitingWindow: rowState.limitingWindow,
                    isEligible: rowState.isEligible,
                    colorScheme: colorScheme
                )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(actionHint)
        .accessibilityLabel(rowState.displayName)
        .accessibilityHint(actionHint)
    }

    private func autoLimitingWindowReadout(
        quota: ProviderQuota,
        limitingWindow: QuotaWindowKind?,
        isEligible: Bool,
        colorScheme: ColorScheme
    ) -> some View {
        let orientation = store.quotaSettings.quotaOrientation
        let sessionPct = QuotaOrientationFormatter.roundedPercent(
            fromRemaining: quota.sessionRemainingPercent,
            orientation: orientation
        )
        let weeklyPct = QuotaOrientationFormatter.roundedPercent(
            fromRemaining: quota.weeklyRemainingPercent,
            orientation: orientation
        )
        return HStack(alignment: .center, spacing: 4) {
            if let sessionPct {
                windowMetricChip(
                    LimitingMetricChipStyle(
                        label: "5h",
                        percentText: "\(sessionPct)%",
                        remainingPercent: quota.sessionRemainingPercent,
                        isLimiting: limitingWindow == .session,
                        isEligible: isEligible
                    ),
                    colorScheme: colorScheme
                )
            }
            if sessionPct != nil, weeklyPct != nil {
                Text("·")
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.65))
            }
            if let weeklyPct {
                windowMetricChip(
                    LimitingMetricChipStyle(
                        label: L("Weekly"),
                        percentText: "\(weeklyPct)%",
                        remainingPercent: quota.weeklyRemainingPercent,
                        isLimiting: limitingWindow == .weekly,
                        isEligible: isEligible
                    ),
                    colorScheme: colorScheme
                )
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func windowMetricChip(
        _ chip: LimitingMetricChipStyle,
        colorScheme: ColorScheme
    ) -> some View {
        let valueColor: Color = if !chip.isEligible {
            .secondary
        } else if chip.isLimiting {
            SharedQuotaColors.critical(for: colorScheme)
        } else if let remaining = chip.remainingPercent, remaining <= 20 {
            SharedQuotaColors.critical(for: colorScheme)
        } else if let remaining = chip.remainingPercent, remaining >= 60 {
            SharedQuotaColors.positive(for: colorScheme)
        } else {
            .primary
        }
        return HStack(spacing: 2) {
            Text(chip.label)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
            Text(chip.percentText)
                .font((chip.isLimiting ? ZType.microSemibold : ZType.microMedium).monospacedDigit())
                .foregroundStyle(valueColor)
        }
    }

    private func bannerTint(
        for selection: LimitingQuotaSelection,
        colorScheme: ColorScheme
    ) -> Color {
        switch selection.tier {
        case .exhausted, .predictedShortfall:
            SharedQuotaColors.critical(for: colorScheme)
        case .remainingPercent:
            if selection.remainingPercent <= 20 {
                SharedQuotaColors.warning(for: colorScheme)
            } else {
                SharedQuotaColors.positive(for: colorScheme)
            }
        }
    }
}
