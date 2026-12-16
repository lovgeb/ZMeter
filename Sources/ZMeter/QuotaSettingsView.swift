import SwiftUI

/// Inline quota display configuration panel embedded at the top of the popover.
/// Lets the user pick 1–3 tracked window providers for the macOS menu bar,
/// switch between Rings and tightly paired vertical Bars with a live preview,
/// and opt supplementary providers into the Today card (deduplicated against
/// whatever is already shown in the menu bar).
struct QuotaSettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onDone: (() -> Void)? = nil

    private struct MenuBarCandidate: Identifiable {
        var id: String { key }
        let key: String
        let displayName: String
        let quota: ProviderQuota?
        let isSelected: Bool
    }

    var body: some View {
        let detected = store.quotas
        let settings = store.quotaSettings
        let shownStatusBar = store.statusBarQuotas
        let shownStatusBarKeys = Set(shownStatusBar.map(\.canonicalKey))

        let effectiveSelectedKeys: [String] = settings.hasCustomized
            ? settings.statusBarProviderKeys
            : shownStatusBar.map(\.canonicalKey)

        let windowDetected = detected.filter(\.hasWindowQuota)
        let windowByKey = Dictionary(
            windowDetected.map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let candidates: [MenuBarCandidate] = {
            var seen = Set<String>()
            var rows: [MenuBarCandidate] = []
            for key in effectiveSelectedKeys where seen.insert(key).inserted {
                let q = windowByKey[key]
                rows.append(MenuBarCandidate(
                    key: key,
                    displayName: q?.provider ?? QuotaParser.displayName(forProvider: key),
                    quota: q,
                    isSelected: true
                ))
            }
            for q in windowDetected where seen.insert(q.canonicalKey).inserted {
                rows.append(MenuBarCandidate(
                    key: q.canonicalKey,
                    displayName: q.provider,
                    quota: q,
                    isSelected: false
                ))
            }
            return rows
        }()

        let selectedCount = effectiveSelectedKeys.count
        let activeSelectedCount = effectiveSelectedKeys.filter { windowByKey[$0] != nil }.count
        let allDetectedWithMetrics = detected.filter { !$0.metrics.isEmpty }

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("SETTINGS"))
                    .font(ZType.section)
                    .tracking(ZType.sectionTracking)
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    let close = {
                        if let onDone {
                            onDone()
                        } else {
                            store.showQuotaSettings = false
                        }
                    }
                    if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                        withAnimation(anim, close)
                    } else {
                        close()
                    }
                } label: {
                    Text(L("Done"))
                        .font(ZType.microSemibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.92)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            HStack(alignment: .center, spacing: 8) {
                Text(L("Launch at Login"))
                    .font(ZType.rowTitle)
                    .foregroundColor(.primary)
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { _ in store.toggleLaunchAtLogin() }
                ))
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
            }
            .hoverRowHighlight()

            CardHairline()

            // Section 1: Menu Bar
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 6) {
                    Text(L("MENU BAR"))
                        .font(ZType.microSemibold)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(selectedCount)/\(QuotaDisplaySettings.maxStatusBarProviders)")
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
                        )
                }

                // Style selector + live gauge preview
                HStack(alignment: .center, spacing: 8) {
                    Text(L("Style"))
                        .font(ZType.rowTitle)
                        .foregroundColor(.primary)
                    Spacer(minLength: 4)
                    CapsuleSegmentedToggle(
                        leftTitle: L("Rings"),
                        rightTitle: L("Bars"),
                        isRightSelected: Binding(
                            get: { store.quotaSettings.statusBarStyle == .bars },
                            set: { isBars in
                                store.setStatusBarStyle(isBars ? .bars : .rings)
                            }
                        )
                    )
                    previewWell(
                        shownStatusBar: shownStatusBar,
                        style: settings.statusBarStyle,
                        ringStyle: settings.ringStyle
                    )
                }

                HStack(alignment: .center, spacing: 8) {
                    Text(L("Inner ring"))
                        .font(ZType.rowTitle)
                        .foregroundColor(settings.statusBarStyle == .rings ? .primary : .secondary)
                    Spacer(minLength: 4)
                    CapsuleSegmentedPicker(
                        options: StatusBarRingStyle.allCases,
                        title: { $0.shortTitle },
                        selection: Binding(
                            get: { store.quotaSettings.ringStyle },
                            set: { store.setStatusBarRingStyle($0) }
                        ),
                        expandEqually: false
                    )
                    .disabled(settings.statusBarStyle != .rings)
                    .opacity(settings.statusBarStyle == .rings ? 1.0 : 0.42)
                }

                styleLegendStrip(
                    style: settings.statusBarStyle,
                    ringStyle: settings.ringStyle,
                    shownCount: max(shownStatusBar.count, 1)
                )

                if candidates.isEmpty {
                    Text(L("No 5h/weekly quota detected"))
                        .font(ZType.micro)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 2)
                } else {
                    VStack(spacing: 4) {
                        ForEach(candidates) { item in
                            menuBarRow(
                                item: item,
                                selectedKeys: effectiveSelectedKeys,
                                selectedCount: selectedCount,
                                activeSelectedCount: activeSelectedCount
                            )
                        }
                    }
                }
            }

            CardHairline()

            // Section 2: Top Bar supplementary providers
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 6) {
                    Text(L("TOP BAR"))
                        .font(ZType.microSemibold)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 4)
                    Text(L("Auto-hidden if shown in menu bar"))
                        .font(ZType.micro)
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                }

                if allDetectedWithMetrics.isEmpty {
                    Text(L("No additional subscriptions detected"))
                        .font(ZType.micro)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 2)
                } else {
                    VStack(spacing: 4) {
                        ForEach(allDetectedWithMetrics) { quota in
                            todayCardRow(
                                quota: quota,
                                isShownInMenuBar: shownStatusBarKeys.contains(quota.canonicalKey),
                                isOptedIn: settings.hasCustomized
                                    && settings.todayCardProviderKeys.contains(quota.canonicalKey)
                            )
                        }
                    }
                }
            }

            CardHairline()

            // Section 3: Quota Alerts
            alertsSection(settings: settings)

            // Discovery footer (non-PII)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Auto-detected via tokscale & omp"))
                    .font(ZType.micro)
                    .foregroundColor(.secondary.opacity(0.82))
                if !store.unavailableQuotaProviders.isEmpty {
                    let list = store.unavailableQuotaProviders.joined(separator: " · ")
                    Text(prefersChinese
                         ? "\(list)：omp 暂无实时配额数据"
                         : "\(list): no live quota from omp")
                        .font(ZType.micro)
                        .foregroundColor(.secondary.opacity(0.76))
                }
            }
        }
        .cardSurface(.elevated)
        .onAppear {
            store.refreshNotificationAuthorizationStatus()
        }
    }

    private func alertsSection(settings: QuotaDisplaySettings) -> some View {
        let authStatus = store.notificationAuthStatus

        return VStack(alignment: .leading, spacing: 7) {
            Text(L("ALERTS"))
                .font(ZType.microSemibold)
                .foregroundColor(.secondary)

            HStack(alignment: .center, spacing: 8) {
                Text(L("Quota alerts"))
                    .font(ZType.rowTitle)
                    .foregroundColor(.primary)
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { store.quotaSettings.alertsEnabled },
                    set: { store.setQuotaAlertsEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
            }
            .hoverRowHighlight()

            HStack(alignment: .center, spacing: 8) {
                Text(L("Low threshold"))
                    .font(ZType.rowTitle)
                    .foregroundColor(settings.alertsEnabled ? .primary : .secondary)
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    ForEach(QuotaDisplaySettings.thresholdPresets, id: \.self) { percent in
                        let selected = settings.lowThresholdPercent == percent
                        Button {
                            let apply = { store.setQuotaAlertThreshold(percent) }
                            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                                withAnimation(anim, apply)
                            } else {
                                apply()
                            }
                        } label: {
                            Text("\(percent)%")
                                .font((selected ? ZType.microSemibold : ZType.microMedium).monospacedDigit())
                        }
                        .buttonStyle(FilterPillButtonStyle(isSelected: selected))
                    }
                }
                .disabled(!settings.alertsEnabled)
                .opacity(settings.alertsEnabled ? 1.0 : 0.45)
            }

            HStack(alignment: .center, spacing: 8) {
                Text(L("Notify on reset"))
                    .font(ZType.rowTitle)
                    .foregroundColor(settings.alertsEnabled ? .primary : .secondary)
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { store.quotaSettings.notifyOnReset },
                    set: { store.setQuotaAlertNotifyOnReset($0) }
                ))
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
                .disabled(!settings.alertsEnabled)
                .opacity(settings.alertsEnabled ? 1.0 : 0.45)
            }
            .hoverRowHighlight()

            HStack(alignment: .center, spacing: 6) {
                alertPermissionLabel(status: authStatus)
                Spacer(minLength: 6)
                if authStatus == .denied {
                    Button {
                        store.openNotificationSettings()
                    } label: {
                        Text(L("Open System Settings"))
                            .font(ZType.microMedium)
                            .foregroundColor(.primary)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10))
                } else {
                    Button {
                        store.sendTestQuotaNotification()
                    } label: {
                        Text(L("Send test"))
                            .font(ZType.microMedium)
                            .foregroundColor(.primary)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10))
                    .disabled(authStatus == .unavailable)
                    .opacity(authStatus == .unavailable ? 0.45 : 1.0)
                }
            }
            .padding(.top, 1)
        }
    }

    private func alertPermissionLabel(status: QuotaNotificationAuthStatus) -> some View {
        let iconName: String
        let iconColor: Color
        let message: String

        switch status {
        case .authorized:
            iconName = "checkmark.circle.fill"
            iconColor = ZColor.positive(for: colorScheme)
            message = L("Notifications allowed")
        case .denied:
            iconName = "exclamationmark.triangle.fill"
            iconColor = ZColor.warning(for: colorScheme)
            message = L("Notifications blocked")
        case .notDetermined:
            iconName = "bell"
            iconColor = .secondary
            message = L("Permission requested on enable")
        case .unavailable:
            iconName = "bell.slash"
            iconColor = .secondary
            message = L("Notifications require app bundle")
        }

        return HStack(alignment: .center, spacing: 4) {
            Image(systemName: iconName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(iconColor)
            Text(message)
                .font(ZType.micro)
                .foregroundColor(status == .denied ? ZColor.warning(for: colorScheme) : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func previewWell(
        shownStatusBar: [ProviderQuota],
        style: StatusBarQuotaStyle,
        ringStyle: StatusBarRingStyle
    ) -> some View {
        let isSample = shownStatusBar.isEmpty
        let previewQuotas = isSample ? Self.samplePreviewQuotas : shownStatusBar

        return MetricWell(horizontalPadding: 7, verticalPadding: 4, cornerRadius: 6) {
            ZStack {
                StatusBarQuotaGauge(mode: .rings(previewQuotas, style: ringStyle))
                    .opacity(style == .rings ? 1 : 0)
                StatusBarQuotaGauge(mode: .bars(previewQuotas))
                    .opacity(style == .bars ? 1 : 0)
            }
            .frame(width: 56, height: 18, alignment: .center)
            .opacity(isSample ? 0.5 : 1.0)
            .animation(ZMotion.micro(reduceMotion: reduceMotion), value: style)
            .animation(ZMotion.micro(reduceMotion: reduceMotion), value: ringStyle)
        }
        .fixedSize()
        .help(styleTooltip(style: style, ringStyle: ringStyle, shown: shownStatusBar))
    }

    private func styleLegendStrip(
        style: StatusBarQuotaStyle,
        ringStyle: StatusBarRingStyle,
        shownCount: Int
    ) -> some View {
        let orderSuffix: String = shownCount > 1
            ? (prefersChinese ? " · 按下方顺序" : " · in list order")
            : ""
        return ZStack(alignment: .leading) {
            ForEach(StatusBarRingStyle.allCases) { candidate in
                HStack(alignment: .center, spacing: 5) {
                    Image(systemName: "circle.circle")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 11, alignment: .center)
                    Text(candidate.legend() + orderSuffix)
                        .font(ZType.micro)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .opacity(style == .rings && ringStyle == candidate ? 1 : 0)
            }

            HStack(alignment: .center, spacing: 5) {
                HStack(alignment: .bottom, spacing: 1.5) {
                    RoundedRectangle(cornerRadius: 0.8)
                        .fill(Color.secondary)
                        .frame(width: 2.5, height: 9)
                    RoundedRectangle(cornerRadius: 0.8)
                        .fill(Color.secondary.opacity(0.65))
                        .frame(width: 2.5, height: 6)
                }
                .frame(width: 11, height: 10, alignment: .center)
                Text(L("Bars legend") + orderSuffix)
                    .font(ZType.micro)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .opacity(style == .bars ? 1 : 0)
        }
        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: style)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: ringStyle)
    }

    private func styleTooltip(
        style: StatusBarQuotaStyle,
        ringStyle: StatusBarRingStyle,
        shown: [ProviderQuota]
    ) -> String {
        let legend = style == .rings ? ringStyle.legend() : L("Bars legend")
        guard shown.count > 1 else { return legend }
        let names = shown.map(\.provider).joined(separator: " → ")
        let orderLabel = prefersChinese ? "从左到右：\(names)" : "Left to right: \(names)"
        return "\(legend)\n\(orderLabel)"
    }

    private func menuBarRow(
        item: MenuBarCandidate,
        selectedKeys: [String],
        selectedCount: Int,
        activeSelectedCount: Int
    ) -> some View {
        let selectedIndex = selectedKeys.firstIndex(of: item.key)
        let isOnlySelected = item.isSelected && selectedCount <= QuotaDisplaySettings.minStatusBarProviders
        let isLastActive = item.isSelected && item.quota != nil && activeSelectedCount <= 1
        let cannotDeselect = isOnlySelected || isLastActive
        let atCapacity = !item.isSelected && selectedCount >= QuotaDisplaySettings.maxStatusBarProviders

        return HStack(alignment: .center, spacing: 7) {
            Button {
                let apply = { store.toggleStatusBarProvider(item.key) }
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim, apply)
                } else {
                    apply()
                }
            } label: {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundColor(
                            item.isSelected
                                ? Color.accentColor
                                : Color.secondary.opacity(atCapacity ? 0.35 : 0.7)
                        )
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.displayName)
                            .font(item.isSelected ? ZType.rowTitleBold : ZType.rowTitle)
                            .foregroundColor(atCapacity ? .secondary : .primary)
                            .lineLimit(1)
                        Text(windowSubtitle(for: item.quota))
                            .font(ZType.micro.monospacedDigit())
                            .foregroundColor(item.quota == nil ? ZColor.warning(for: colorScheme) : .secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(cannotDeselect || atCapacity)
            .help(cannotDeselect ? L("Keep 1–3 providers in menu bar") : (atCapacity ? L("Max 3") : ""))

            if atCapacity {
                Text(L("Max 3"))
                    .font(ZType.micro)
                    .foregroundColor(.secondary.opacity(0.75))
            } else if let idx = selectedIndex, selectedCount > 1 {
                HStack(spacing: 2) {
                    Button {
                        let move = { store.moveStatusBarProvider(item.key, offset: -1) }
                        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                            withAnimation(anim, move)
                        } else {
                            move()
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(idx == 0 ? .secondary.opacity(0.3) : .secondary)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.04))
                    .disabled(idx == 0)
                    .help(L("Move up"))

                    Button {
                        let move = { store.moveStatusBarProvider(item.key, offset: 1) }
                        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                            withAnimation(anim, move)
                        } else {
                            move()
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(idx == selectedCount - 1 ? .secondary.opacity(0.3) : .secondary)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.04))
                    .disabled(idx == selectedCount - 1)
                    .help(L("Move down"))
                }
            }
        }
        .hoverRowHighlight()
    }

    private func todayCardRow(
        quota: ProviderQuota,
        isShownInMenuBar: Bool,
        isOptedIn: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(quota.provider)
                    .font(ZType.rowTitle)
                    .foregroundColor(isShownInMenuBar ? .secondary : .primary)
                    .lineLimit(1)
                Text(metricsSummary(for: quota))
                    .font(ZType.micro.monospacedDigit())
                    .foregroundColor(.secondary.opacity(isShownInMenuBar ? 0.75 : 0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            if isShownInMenuBar {
                Text(L("In menu bar"))
                    .font(ZType.microMedium)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
                    )
            } else {
                Toggle("", isOn: Binding(
                    get: { isOptedIn },
                    set: { _ in store.toggleTodayCardProvider(quota.canonicalKey) }
                ))
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
            }
        }
        .hoverRowHighlight()
    }

    private func windowSubtitle(for quota: ProviderQuota?) -> String {
        guard let quota else { return L("Unavailable") }
        var parts: [String] = []
        if let s = quota.sessionRemainingPercent {
            parts.append("5h \(Int(s.rounded()))%")
        }
        if let w = quota.weeklyRemainingPercent {
            parts.append((prefersChinese ? "周 " : "weekly ") + "\(Int(w.rounded()))%")
        }
        return parts.joined(separator: " · ")
    }

    private func metricsSummary(for quota: ProviderQuota) -> String {
        quota.metrics.prefix(3).compactMap { m in
            if let pct = m.remainingPercent {
                return "\(m.label) \(Int(pct.rounded()))%"
            }
            if let label = m.remainingLabel, !label.isEmpty {
                return "\(m.label) \(label)"
            }
            return nil
        }.joined(separator: " · ")
    }

    private static let samplePreviewQuotas: [ProviderQuota] = [
        ProviderQuota(
            provider: "Sample",
            plan: "",
            sessionRemainingPercent: 75,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 45,
            weeklyResetsAt: nil,
            metrics: []
        ),
    ]
}
