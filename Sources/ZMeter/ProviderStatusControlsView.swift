import SwiftUI
import ZMeterCore
import ZMeterShared

struct ProviderListItem: Identifiable, Equatable {
    var id: String { key }
    let key: String
    let displayName: String
    let iconClientID: String
    let isBuiltInCredentialProvider: Bool
    let isDetectedLocally: Bool
    let isManuallyAdded: Bool
    let isCustom: Bool
    let inputPlaceholder: String

    var isRemovable: Bool {
        isCustom || (isManuallyAdded && !isDetectedLocally)
    }
}

enum ProviderStatusPresentation {
    static func healthTooltip(
        providerName: String,
        status: ProviderServiceStatus?,
        checksEnabled: Bool,
        checkFailed: Bool = false,
        chinese: Bool = prefersChinese
    ) -> String {
        guard checksEnabled else {
            return "\(providerName) · \(L("Status checks disabled", chinese: chinese))"
        }
        guard let status else {
            let key = checkFailed ? "Status check unavailable" : "Status not checked yet"
            return "\(providerName) · \(L(key, chinese: chinese))"
        }
        let label = status.severity.label(chinese: chinese)
        if status.isIncident, !status.trimmedSummary.isEmpty {
            return "\(providerName) · \(label) — \(status.trimmedSummary)"
        }
        return "\(providerName) · \(label)"
    }

    static func menuItemTitle(
        for item: ProviderStatusSummaryItem,
        checksEnabled: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        guard item.supportsLivePolling, checksEnabled, let status = item.status else {
            return item.displayName
        }
        return "\(item.displayName) · \(status.severity.label(chinese: chinese))"
    }

    static func menuItemTooltip(
        for item: ProviderStatusSummaryItem,
        checksEnabled: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        let host = item.statusPageURL.host ?? item.statusPageURL.absoluteString
        guard item.supportsLivePolling else {
            return "\(String(format: L("Open %@ status page", chinese: chinese), item.displayName)) (\(host))"
        }
        let health = healthTooltip(
            providerName: item.displayName,
            status: item.status,
            checksEnabled: checksEnabled,
            checkFailed: item.checkFailed,
            chinese: chinese
        )
        return "\(health) (\(host))"
    }
}

struct ProviderHealthDotView: View {
    @Environment(\.colorScheme) private var colorScheme
    let providerName: String
    let status: ProviderServiceStatus?
    let checksEnabled: Bool
    var checkFailed: Bool = false

    var body: some View {
        let tooltip = ProviderStatusPresentation.healthTooltip(
            providerName: providerName,
            status: status,
            checksEnabled: checksEnabled,
            checkFailed: checkFailed
        )
        let dotColor: Color = if checksEnabled, let status {
            SharedQuotaColors.outageColor(for: status.severity, colorScheme: colorScheme)
        } else {
            Color.secondary.opacity(colorScheme == .dark ? 0.55 : 0.45)
        }

        Circle()
            .fill(dotColor)
            .frame(width: 6.5, height: 6.5)
            .help(tooltip)
            .accessibilityLabel(tooltip)
    }
}

struct ProviderStatusCheckNowButton: View {
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(L("Check Now"))
                    .font(ZType.microSemibold)
                    .lineLimit(1)
            }
            .foregroundStyle(isDisabled ? Color.secondary : Color.primary)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 7,
                verticalPadding: 2.5,
                cornerRadius: 999,
                baseOpacity: 0.08
            )
        )
        .disabled(isDisabled)
        .help(L("Check provider statuses now"))
    }
}

struct ProviderStatusLinkButton: View {
    let providerName: String
    let url: URL
    let action: () -> Void

    var body: some View {
        let host = url.host ?? url.absoluteString
        Button(action: action) {
            HStack(spacing: 3.5) {
                Text(L("Status Page"))
                    .font(ZType.microMedium)
                    .lineLimit(1)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 7,
            verticalPadding: 3,
            cornerRadius: 6,
            baseOpacity: 0.06
        ))
        .help("\(String(format: L("Open %@ status page"), providerName)) (\(host))")
    }
}

extension ProvidersAndKeysSectionView {
    func buildItems(detectedKeys: Set<String>) -> (detected: [ProviderListItem], added: [ProviderListItem]) {
        let quotaKeys = Set(store.quotas.map { ProviderCatalog.normalizeProviderKey($0.canonicalKey) })
        let addedKeySet = Set(store.quotaSettings.addedProviderKeys)
        let customKeys = Set(store.quotaSettings.customProviders.map(\.key))
        var detectedItems: [ProviderListItem] = []
        var addedItems: [ProviderListItem] = []
        var placedKeys = Set<String>()

        for entry in ProviderCatalog.allEntries {
            let isDetected = detectedKeys.contains(entry.key)
            let isAdded = addedKeySet.contains(entry.key)
            let hasCred = entry.isBuiltInCredentialProvider && store.keySource(forProvider: entry.key) != .none
            guard isDetected || isAdded || hasCred else { continue }
            placedKeys.insert(entry.key)
            let item = ProviderListItem(
                key: entry.key,
                displayName: entry.displayName(),
                iconClientID: entry.iconClientID,
                isBuiltInCredentialProvider: entry.isBuiltInCredentialProvider,
                isDetectedLocally: isDetected,
                isManuallyAdded: isAdded,
                isCustom: false,
                inputPlaceholder: entry.inputPlaceholder()
            )
            if isDetected { detectedItems.append(item) } else { addedItems.append(item) }
        }
        detectedItems.sort { sortDetected($0, before: $1, quotaKeys: quotaKeys) }
        appendExtraItems(into: &addedItems, placedKeys: &placedKeys, customKeys: customKeys)
        return (detectedItems, addedItems)
    }

    private func sortDetected(_ lhs: ProviderListItem, before rhs: ProviderListItem, quotaKeys: Set<String>) -> Bool {
        let lRank = detectedSortRank(lhs, quotaKeys: quotaKeys)
        let rRank = detectedSortRank(rhs, quotaKeys: quotaKeys)
        if lRank != rRank { return lRank < rRank }
        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }

    private func appendExtraItems(
        into addedItems: inout [ProviderListItem],
        placedKeys: inout Set<String>,
        customKeys: Set<String>
    ) {
        for key in store.quotaSettings.addedProviderKeys where !placedKeys.contains(key) && !customKeys.contains(key) {
            placedKeys.insert(key)
            let name = store.providerDisplayName(for: key)
            addedItems.append(ProviderListItem(
                key: key,
                displayName: name,
                iconClientID: ProviderCatalog.iconClientID(for: key),
                isBuiltInCredentialProvider: ProviderCredentialRegistry.descriptor(for: key) != nil,
                isDetectedLocally: false,
                isManuallyAdded: true,
                isCustom: false,
                inputPlaceholder: String(format: L("Enter %@ API key"), name)
            ))
        }
        for custom in store.quotaSettings.customProviders where !placedKeys.contains(custom.key) {
            placedKeys.insert(custom.key)
            addedItems.append(ProviderListItem(
                key: custom.key,
                displayName: custom.displayName,
                iconClientID: custom.key,
                isBuiltInCredentialProvider: false,
                isDetectedLocally: false,
                isManuallyAdded: true,
                isCustom: true,
                inputPlaceholder: String(format: L("Enter %@ API key"), custom.displayName)
            ))
        }
    }

    private func detectedSortRank(_ item: ProviderListItem, quotaKeys: Set<String>) -> Int {
        let hasLiveQuota = quotaKeys.contains(item.key)
        let hasCredential = store.keySource(forProvider: item.key) != .none
        if item.isBuiltInCredentialProvider, hasLiveQuota { return 0 }
        if item.isBuiltInCredentialProvider, hasCredential { return 1 }
        if item.isBuiltInCredentialProvider { return 2 }
        return hasCredential ? 3 : 4
    }
}
