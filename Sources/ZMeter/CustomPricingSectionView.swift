import SwiftUI
import ZMeterCore

/// Compact Custom Pricing card rendered in Settings -> Advanced.
/// Displays `custom-pricing.json` load status, the auto-`$0` local-model toggle,
/// and side-by-side Open and Reload actions.
struct CustomPricingSectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var usageStore: UsageStore
    @Environment(\.colorScheme) var colorScheme

    var isHighlighted: Bool = false

    @State private var userExpandedOverride: Bool?

    var body: some View {
        let resolver = usageStore.localPricingResolver
        let status = resolver.overlayStatus
        let catalog = usageStore.modelPricingCatalog
        let isSyncing = usageStore.isSyncingPricingCatalog
        let syncFailure = usageStore.pricingCatalogSyncFailure
        let currentNow = store.now()
        let chinese = prefersChinese
        let hasActiveDiagnostic = status.isInvalid
            || usageStore.customPricingFileNotice != nil
            || syncFailure != nil
            || Self.inlineDiagnosticMessage(
                for: status,
                fileNotice: usageStore.customPricingFileNotice,
                chinese: chinese
            ) != nil
        let isCatalogSynced = catalog != nil && !(catalog?.isStale(now: currentNow) ?? true) && syncFailure == nil
        let defaultExpanded = status.isActive || hasActiveDiagnostic || isHighlighted
        let shouldAutoExpand = hasActiveDiagnostic || isHighlighted
        let expandedBinding = Binding<Bool>(
            get: { userExpandedOverride ?? defaultExpanded },
            set: { userExpandedOverride = $0 }
        )
        let summaryTint: Color = if hasActiveDiagnostic {
            ZColor.warning(for: colorScheme)
        } else if isCatalogSynced || status.isActive {
            ZColor.positive(for: colorScheme)
        } else {
            .secondary
        }

        SettingsGroupCard(
            L("CUSTOM PRICING", chinese: chinese),
            isHighlighted: isHighlighted,
            isExpanded: expandedBinding
        ) {
            Text(Self.collapsedSummaryTitle(
                for: status,
                catalog: catalog,
                isSyncing: isSyncing,
                failure: syncFailure,
                now: currentNow,
                chinese: chinese
            ))
            .font(ZType.micro.monospacedDigit())
            .foregroundStyle(summaryTint)
            .lineLimit(1)
        } content: {
            liveCatalogRow(
                catalog: catalog,
                isSyncing: isSyncing,
                failure: syncFailure,
                now: currentNow,
                chinese: chinese
            )
            CardHairline()
            autoSyncCatalogToggleRow(chinese: chinese)
            CardHairline()
            statusRow(status: status, chinese: chinese)
            CardHairline()
            autoZeroToggleRow(chinese: chinese)
            CardHairline()
            actionButtonsRow(chinese: chinese)
        }
        .onChange(of: shouldAutoExpand) { autoExpand in
            if autoExpand {
                userExpandedOverride = true
            }
        }
    }

    private func liveCatalogRow(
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

    private func autoSyncCatalogToggleRow(chinese: Bool) -> some View {
        SettingsToggleRow(
            title: L("Auto-sync pricing catalog", chinese: chinese),
            subtitle: L("Refreshes daily with conditional checks and offline cache", chinese: chinese),
            isOn: Binding(
                get: { usageStore.autoSyncPricingCatalog },
                set: { store.setAutoSyncPricingCatalog($0) }
            )
        )
    }

    private func statusRow(status: LocalPricingOverlayStatus, chinese: Bool) -> some View {
        let diagnosticMessage = Self.inlineDiagnosticMessage(
            for: status,
            fileNotice: store.customPricingFileNotice,
            chinese: chinese
        )
        let isFileNotice = store.customPricingFileNotice != nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Override file", chinese: chinese))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(Self.statusSubtitle(for: status, chinese: chinese))
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                statusBadge(for: status, chinese: chinese)
            }

            if let diagnosticMessage {
                diagnosticNoticeBox(
                    message: diagnosticMessage,
                    showDismiss: isFileNotice,
                    chinese: chinese
                )
            }
        }
    }

    private func statusBadge(for status: LocalPricingOverlayStatus, chinese: Bool) -> some View {
        let label = Self.statusBadgeTitle(for: status, chinese: chinese)
        let tint: Color = if status.isActive {
            ZColor.positive(for: colorScheme)
        } else if status.isInvalid {
            ZColor.warning(for: colorScheme)
        } else {
            .secondary
        }
        let fillOpacity: Double = status.isActive || status.isInvalid ? 0.16 : 0.08

        return Text(label)
            .font(ZType.microMedium)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(tint.opacity(fillOpacity), in: Capsule())
            .fixedSize()
    }

    private func autoZeroToggleRow(chinese: Bool) -> some View {
        SettingsToggleRow(
            title: L("Auto-price local models at $0", chinese: chinese),
            subtitle: L("Applies to ollama, LM Studio, llama.cpp, and open-weight models", chinese: chinese),
            isOn: Binding(
                get: { store.autoPriceLocalModels },
                set: { store.setAutoPriceLocalModels($0) }
            )
        )
    }

    private func actionButtonsRow(chinese: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                store.openCustomPricingFile()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("Open custom-pricing.json", chinese: chinese))
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 10,
                verticalPadding: 6,
                cornerRadius: 999,
                baseOpacity: 0.08
            ))
            .help(L("Create or open custom-pricing.json in Application Support", chinese: chinese))

            Button {
                store.reloadCustomPricing()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("Reload", chinese: chinese))
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 12,
                verticalPadding: 6,
                cornerRadius: 999,
                baseOpacity: 0.08
            ))
            .help(L("Reload custom-pricing.json and recalculate costs", chinese: chinese))
        }
    }
}
