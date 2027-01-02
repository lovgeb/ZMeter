import SwiftUI
import ZMeterCore

/// General Settings row for choosing the app and widget interface language.
/// Displays a concise sync subtitle and a two-section native-script menu
/// (`Automatic` with detected macOS locale, followed by the eight bundled locales).
struct SettingsLanguagePickerRow: View {
    let title: String
    let subtitle: String
    @Binding var selection: AppLanguagePreference
    let isOverridden: Bool
    let detectedSystemLanguage: AppLanguageCode
    let activeLanguage: AppLanguageCode

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Menu {
                Section(L("Automatic", language: activeLanguage)) {
                    Button {
                        selection = .system
                    } label: {
                        menuRowLabel(
                            title: AppLanguagePreference.systemOptionTitle(
                                detectedLanguage: detectedSystemLanguage,
                                displayLanguage: activeLanguage
                            ),
                            isSelected: selection == .system
                        )
                    }
                }
                Divider()
                Section(L("Languages", language: activeLanguage)) {
                    ForEach(AppLanguagePreference.explicitLanguages) { option in
                        Button {
                            selection = option
                        } label: {
                            menuRowLabel(
                                title: explicitOptionLabel(for: option),
                                isSelected: selection == option
                            )
                        }
                    }
                }
            } label: {
                Text(selection.displayTitle(language: activeLanguage))
                    .font(ZType.captionMedium)
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .fixedSize()
            .disabled(isOverridden)
            .opacity(isOverridden ? 0.55 : 1.0)
            .accessibilityLabel(title)
            .accessibilityValue(selection.displayTitle(language: activeLanguage))
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func menuRowLabel(title: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func explicitOptionLabel(for option: AppLanguagePreference) -> String {
        guard let code = option.languageCode else {
            return option.displayTitle(language: activeLanguage)
        }
        return "\(code.nativeName)  (\(code.rawValue))"
    }
}
