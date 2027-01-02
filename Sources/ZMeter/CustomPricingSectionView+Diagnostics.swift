import SwiftUI
import ZMeterCore

extension CustomPricingSectionView {
    func liveCatalogRow(
        catalog: ModelPricingCatalog?,
        isSyncing: Bool,
        failure: ModelPricingCatalogSyncFailure?,
        now: Date,
        chinese: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Live pricing catalog", chinese: chinese))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(Self.catalogSubtitle(
                        for: catalog,
                        isSyncing: isSyncing,
                        now: now,
                        chinese: chinese
                    ))
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    catalogStatusBadge(
                        catalog: catalog,
                        isSyncing: isSyncing,
                        failure: failure,
                        now: now,
                        chinese: chinese
                    )
                    syncNowButton(isSyncing: isSyncing, chinese: chinese)
                }
            }

            if let failure {
                catalogSyncFailureNoticeBox(
                    failure: failure,
                    hasCachedCatalog: catalog != nil,
                    isSyncing: isSyncing,
                    chinese: chinese
                )
            }
        }
    }

    private func syncNowButton(isSyncing: Bool, chinese: Bool) -> some View {
        Button {
            store.syncPricingCatalogNow()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isSyncing ? Color.accentColor : Color.secondary)
                Text(L("Sync now", chinese: chinese))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 9,
            verticalPadding: 4,
            cornerRadius: 999,
            baseOpacity: 0.08
        ))
        .disabled(isSyncing)
        .help(L("Fetch latest model rates from models.dev", chinese: chinese))
        .fixedSize()
    }

    private func catalogStatusBadge(
        catalog: ModelPricingCatalog?,
        isSyncing: Bool,
        failure: ModelPricingCatalogSyncFailure?,
        now: Date,
        chinese: Bool
    ) -> some View {
        let label = Self.catalogBadgeTitle(
            for: catalog,
            isSyncing: isSyncing,
            failure: failure,
            now: now,
            chinese: chinese
        )
        let isFreshSynced = !isSyncing && failure == nil && catalog != nil && !(catalog?.isStale(now: now) ?? true)
        let tint: Color = if isSyncing {
            .accentColor
        } else if failure != nil {
            ZColor.warning(for: colorScheme)
        } else if isFreshSynced {
            ZColor.positive(for: colorScheme)
        } else {
            .secondary
        }
        let fillOpacity: Double = (isFreshSynced || failure != nil || isSyncing) ? 0.16 : 0.08

        return Text(label)
            .font(ZType.microMedium)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(tint.opacity(fillOpacity), in: Capsule())
            .fixedSize()
    }

    func autoSyncCatalogToggleRow(chinese: Bool) -> some View {
        SettingsToggleRow(
            title: L("Auto-sync pricing catalog", chinese: chinese),
            subtitle: L("Refreshes daily with conditional checks and offline cache", chinese: chinese),
            isOn: Binding(
                get: { usageStore.autoSyncPricingCatalog },
                set: { store.setAutoSyncPricingCatalog($0) }
            )
        )
    }

    func diagnosticNoticeBox(
        message: String,
        showDismiss: Bool,
        chinese: Bool
    ) -> some View {
        SettingsInlineNoticeStrip(
            tone: .warning,
            iconName: "exclamationmark.circle",
            title: message,
            statusColors: store.quotaSettings.statusColors
        ) { warningColor in
            SettingsNoticeCapsuleButton(
                title: L("Reveal in Finder", chinese: chinese),
                tint: warningColor
            ) {
                store.revealCustomPricingFileInFinder()
            }

            if showDismiss {
                BannerDismissButton {
                    store.dismissCustomPricingFileNotice()
                }
            }
        }
    }

    func catalogSyncFailureNoticeBox(
        failure: ModelPricingCatalogSyncFailure,
        hasCachedCatalog: Bool,
        isSyncing: Bool,
        chinese: Bool
    ) -> some View {
        SettingsInlineNoticeStrip(
            tone: .warning,
            iconName: "exclamationmark.circle",
            title: L("Pricing catalog sync failed", chinese: chinese),
            detail: failure.localizedMessage(hasCachedCatalog: hasCachedCatalog, chinese: chinese),
            layout: .stacked,
            statusColors: store.quotaSettings.statusColors
        ) {
            SettingsNoticePillButton(
                title: L("Retry", chinese: chinese),
                isDisabled: isSyncing
            ) {
                store.syncPricingCatalogNow()
            }
            Spacer(minLength: 4)
            SettingsNoticePillButton(
                title: L("Dismiss", chinese: chinese),
                foreground: .secondary,
                baseOpacity: 0.06
            ) {
                store.dismissPricingCatalogSyncFailure()
            }
        }
    }

    static func catalogBadgeTitle(
        for catalog: ModelPricingCatalog?,
        isSyncing: Bool = false,
        failure: ModelPricingCatalogSyncFailure? = nil,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        if isSyncing {
            return L("Syncing", chinese: chinese)
        }
        if let catalog {
            if failure != nil || catalog.isStale(now: now) {
                return L("Cached", chinese: chinese)
            }
            return L("Synced", chinese: chinese)
        }
        return L("Fallback", chinese: chinese)
    }

    static func catalogSubtitle(
        for catalog: ModelPricingCatalog?,
        isSyncing: Bool = false,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        if let catalog {
            let countText = chinese
                ? "\(catalog.modelCount) 个模型"
                : (catalog.modelCount == 1 ? "1 model" : "\(catalog.modelCount) models")
            if isSyncing {
                let syncingText = chinese ? "正在同步…" : "Syncing…"
                return "models.dev · \(countText) · \(syncingText)"
            }
            let ageText = QuotaHealthState.staleAgeLabel(
                since: catalog.fetchedAt,
                now: now,
                chinese: chinese
            ) ?? (chinese ? "刚刚" : "just now")
            let updatedText = chinese ? "更新于 \(ageText)" : "Updated \(ageText)"
            return "models.dev · \(countText) · \(updatedText)"
        }
        if isSyncing {
            return chinese ? "models.dev · 正在检查更新…" : "models.dev · Checking for updates…"
        }
        return chinese ? "models.dev · 使用内置备用费率" : "models.dev · Bundled fallback rates"
    }

    static func collapsedSummaryTitle(
        for status: LocalPricingOverlayStatus,
        catalog: ModelPricingCatalog?,
        isSyncing: Bool = false,
        failure: ModelPricingCatalogSyncFailure? = nil,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        let overridePart: String? = switch status {
        case let .loaded(count, _) where count > 0:
            chinese ? "\(count) 条自定义" : (count == 1 ? "1 override" : "\(count) overrides")
        case .invalid:
            L("Fallback", chinese: chinese)
        case .loaded, .missing:
            nil
        }

        let catalogPart: String? = if isSyncing {
            L("Syncing", chinese: chinese)
        } else if let catalog {
            if failure != nil || catalog.isStale(now: now) {
                L("Cached", chinese: chinese)
            } else {
                L("Synced", chinese: chinese)
            }
        } else {
            nil
        }

        switch (catalogPart, overridePart) {
        case let (catalogText?, overrideText?):
            return "\(catalogText) · \(overrideText)"
        case let (catalogText?, nil):
            return catalogText
        case let (nil, overrideText?):
            return overrideText
        case (nil, nil):
            return collapsedSummaryTitle(for: status, chinese: chinese)
        }
    }

    static func statusBadgeTitle(
        for status: LocalPricingOverlayStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        if status.isActive {
            return L("Active", chinese: chinese)
        }
        if status.isInvalid {
            return L("Fallback", chinese: chinese)
        }
        return L("Default", chinese: chinese)
    }

    static func collapsedSummaryTitle(
        for status: LocalPricingOverlayStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        switch status {
        case let .loaded(count, _) where count > 0:
            if chinese {
                return "\(count) 条自定义"
            }
            return count == 1 ? "1 override" : "\(count) overrides"
        case .invalid:
            return L("Fallback", chinese: chinese)
        case .loaded, .missing:
            return L("Default pricing", chinese: chinese)
        }
    }

    static func statusSubtitle(
        for status: LocalPricingOverlayStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        switch status {
        case let .loaded(count, skippedCount) where count > 0:
            if skippedCount > 0 {
                if chinese {
                    return "已加载 \(count) 条自定义费率（已跳过 \(skippedCount) 条）· \(LocalPricingResolver.fileName)"
                }
                let rateWord = count == 1 ? "rate" : "rates"
                return "\(count) custom \(rateWord) loaded (\(skippedCount) skipped) · \(LocalPricingResolver.fileName)"
            }
            if chinese {
                return "已加载 \(count) 条自定义费率 · \(LocalPricingResolver.fileName)"
            }
            let rateWord = count == 1 ? "rate" : "rates"
            return "\(count) custom \(rateWord) loaded · \(LocalPricingResolver.fileName)"
        case let .loaded(_, skippedCount) where skippedCount > 0:
            return chinese
                ? "无有效自定义费率（已跳过 \(skippedCount) 条）· \(LocalPricingResolver.fileName)"
                : "No valid custom rates (\(skippedCount) skipped) · \(LocalPricingResolver.fileName)"
        case .loaded:
            return chinese
                ? "无自定义费率 · \(LocalPricingResolver.fileName)"
                : "No custom rates · \(LocalPricingResolver.fileName)"
        case .missing:
            return chinese
                ? "使用内置与本地 $0 规则 · \(LocalPricingResolver.fileName)"
                : "Built-in & $0 local rules · \(LocalPricingResolver.fileName)"
        case .invalid:
            return chinese
                ? "JSON 无效（已回退内置费率）· \(LocalPricingResolver.fileName)"
                : "Invalid JSON (using fallback) · \(LocalPricingResolver.fileName)"
        }
    }

    static func inlineDiagnosticMessage(
        for status: LocalPricingOverlayStatus,
        fileNotice: Store.CustomPricingFileNotice?,
        chinese: Bool = prefersChinese
    ) -> String? {
        if let fileNotice {
            let trimmed = ZMeterLogger.redact(fileNotice.message)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        switch status {
        case let .invalid(reason):
            let redacted = ZMeterLogger.redact(reason)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if redacted.isEmpty {
                return L("Invalid JSON syntax — fell back to built-in rates.", chinese: chinese)
            }
            return String(
                format: L("Could not parse custom-pricing.json: %@", chinese: chinese),
                redacted
            )
        case let .loaded(_, skippedCount) where skippedCount > 0:
            if chinese {
                return "已跳过 \(skippedCount) 条无效自定义定价条目。请检查 \(LocalPricingResolver.fileName)。"
            }
            let entryWord = skippedCount == 1 ? "entry" : "entries"
            return "Skipped \(skippedCount) invalid \(entryWord) in \(LocalPricingResolver.fileName)."
        case .loaded, .missing:
            return nil
        }
    }
}
