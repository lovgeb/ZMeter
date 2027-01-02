import SwiftUI
import ZMeterCore

/// Settings card for opting out of macOS Keychain access and relying on
/// environment variables or local CLI configuration files instead.
struct KeychainAccessSectionView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        SettingsGroupCard(L("KEYCHAIN ACCESS")) {
            VStack(alignment: .leading, spacing: 4) {
                SettingsToggleRow(
                    title: L("Disable Keychain access"),
                    subtitle: L("Skip macOS Keychain and use environment variables or local config"),
                    isOn: Binding(
                        get: { store.isKeychainAccessDisabled },
                        set: { store.setDisableKeychainAccess($0) }
                    ),
                    isDisabled: store.hasKeychainEnvironmentOverride
                )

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
