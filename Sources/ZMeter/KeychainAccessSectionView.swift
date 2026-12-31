import SwiftUI
import ZMeterCore

/// Settings card for opting out of macOS Keychain access and relying on
/// environment variables or local CLI configuration files instead.
struct KeychainAccessSectionView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        SettingsGroupCard(L("KEYCHAIN ACCESS")) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Disable Keychain access"))
                            .font(ZType.rowTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(L("Skip macOS Keychain and use environment variables or local config"))
                            .font(ZType.micro)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { store.isKeychainAccessDisabled },
                            set: { store.setDisableKeychainAccess($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(ZSwitchStyle())
                    .disabled(store.hasKeychainEnvironmentOverride)
                    .fixedSize()
                }
                .hoverRowHighlight()
                .accessibilityElement(children: .combine)

                if store.hasKeychainEnvironmentOverride {
                    Text(L("Overridden by ZMETER_DISABLE_KEYCHAIN_ACCESS environment variable"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            CardHairline()

            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.8))
                    .padding(.top, 1)
                Text(
                    L(
                        "Background refreshes never prompt for Keychain passwords. " +
                            "Also supports ZMETER_DISABLE_KEYCHAIN_ACCESS=1."
                    )
                )
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
