import SwiftUI
import ZMeterCore

extension ProvidersAndKeysSectionView {
    func apiKeyPlaceholder(
        for item: ProviderListItem,
        hasKeychain: Bool,
        isKiroLocalConfig: Bool
    ) -> String {
        if hasKeychain {
            return L("Saved in Keychain — enter to replace")
        }
        if isKiroLocalConfig {
            return L("Optional Keychain override token")
        }
        return item.inputPlaceholder
    }

    func submitAPIKeyDraft(for item: ProviderListItem, supportsCustomEnv: Bool) {
        if supportsCustomEnv {
            submitUnmappedProviderKeyOrEnvVar(for: item)
        } else {
            submitProviderKeyFromCapabilityControls(for: item)
        }
    }

    func kiroLocalConfigNotice(colorScheme: ColorScheme) -> some View {
        HStack(alignment: .center, spacing: 5) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ZColor.positive(for: colorScheme))
            Text(L("Auto-detected from local kiro-cli token database"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
