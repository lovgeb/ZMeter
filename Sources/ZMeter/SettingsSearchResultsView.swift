import SwiftUI
import ZMeterCore

/// Compact search bar rendered inside `SettingsNavigationHeader`, focused on `⌘F`.
struct SettingsSearchField: View {
    @Binding var query: String
    var focusRequestID: Int = 0
    var isDisabled: Bool = false
    var onSubmit: (() -> Void)?

    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7.5, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(L("Search settings…"), text: $query)
                .textFieldStyle(.plain)
                .font(ZType.caption)
                .focused($isFocused)
                .disabled(isDisabled)
                .onSubmit {
                    onSubmit?()
                }
                .accessibilityLabel(L("Search settings…"))

            if query.isEmpty {
                Text("⌘F")
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .accessibilityHidden(true)
            } else {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("Clear search"))
                .accessibilityLabel(L("Clear search"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                isFocused
                    ? Color.accentColor.opacity(ZChromeInteraction.focusBorderOpacity)
                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                lineWidth: isFocused ? ZChromeInteraction.focusBorderWidth : 0.5
            )
        }
        .onChange(of: focusRequestID) { _ in
            guard !isDisabled else { return }
            isFocused = true
        }
    }
}

/// Filtered search results card displayed when a Settings search query is active.
struct SettingsSearchResultsView: View {
    let results: [SettingsSearchResult]
    let onSelect: (SettingsSearchResult) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if results.isEmpty {
            VStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.tertiary)
                Text(L("No matching settings"))
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.secondary)
                Text(L("Try searching by tab, section, provider name, or CLI alias"))
                    .font(ZType.micro)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 12)
            .cardSurface(.standard)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                    if index > 0 {
                        CardHairline()
                    }
                    resultRow(result)
                }
            }
            .cardSurface(.standard, verticalPadding: 6)
        }
    }

    private func resultRow(_ result: SettingsSearchResult) -> some View {
        Button {
            onSelect(result)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: result.kind == .provider ? "key.fill" : result.tab.symbolName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(result.title)
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = result.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(ZType.micro)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 6)

                Text(result.tab.title())
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055),
                        in: Capsule()
                    )

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRowHighlight()
    }
}
