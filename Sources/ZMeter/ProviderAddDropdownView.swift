import SwiftUI
import ZMeterCore

/// Inline searchable dropdown panel for adding catalog providers/agents or creating custom entries.
struct ProviderAddDropdownView: View {
    @Environment(\.colorScheme) private var colorScheme

    let detectedKeys: Set<String>
    let existingKeys: Set<String>
    let customProviders: [CustomProviderEntry]
    @Binding var searchQuery: String
    @Binding var showCustomInput: Bool
    @Binding var customNameInput: String
    var isSearchFocused: FocusState<Bool>.Binding
    var isCustomNameFocused: FocusState<Bool>.Binding
    let onSelectCatalogEntry: (ProviderCatalogEntry) -> Void
    let onFocusExisting: (String) -> Void
    let onCreateCustom: (String) -> Void

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let matching = ProviderCatalog.allEntries.filter { ProviderCatalog.matches($0, query: trimmedQuery) }
        let unadded = matching.filter { !existingKeys.contains($0.key) }
        let existing = trimmedQuery.isEmpty ? [] : matching.filter { existingKeys.contains($0.key) }
        let exact = ProviderCatalog.hasExactMatch(query: trimmedQuery, customProviders: customProviders)
        let canCreate = !trimmedQuery.isEmpty && !exact

        return VStack(alignment: .leading, spacing: 6) {
            searchBar(canCreate: canCreate, hasUnadded: !unadded.isEmpty)
            if showCustomInput {
                customInputRow
            } else {
                resultsList(unadded: unadded, existing: existing, canCreate: canCreate)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035), in: shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09), lineWidth: 0.5)
        }
    }

    private func searchBar(canCreate: Bool, hasUnadded: Bool) -> some View {
        let inputShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(L("Search providers or agents…"), text: $searchQuery)
                .textFieldStyle(.plain)
                .font(ZType.caption)
                .focused(isSearchFocused)
                .onSubmit {
                    if !hasUnadded, canCreate {
                        onCreateCustom(trimmedQuery)
                    }
                }
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibleIconButton(L("Clear"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05), in: inputShape)
        .overlay {
            inputShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09), lineWidth: 0.5)
        }
    }

    private func resultsList(
        unadded: [ProviderCatalogEntry],
        existing: [ProviderCatalogEntry],
        canCreate: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if unadded.isEmpty, existing.isEmpty {
                Text(L("No matching provider found"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(unadded) { entry in
                            candidateRow(entry)
                        }
                        ForEach(existing) { entry in
                            existingRow(entry, isDetected: detectedKeys.contains(entry.key))
                        }
                    }
                }
                .frame(maxHeight: 196)
            }
            CardHairline()
            customActionFooter(canCreate: canCreate)
        }
    }

    @ViewBuilder
    private func customActionFooter(canCreate: Bool) -> some View {
        if canCreate {
            Button { onCreateCustom(trimmedQuery) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.accentColor)
                    Text(String(format: L("Add custom provider “%@”"), trimmedQuery))
                        .font(ZType.captionSemibold)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverRowHighlight()
        } else {
            Button {
                customNameInput = trimmedQuery
                showCustomInput = true
                isCustomNameFocused.wrappedValue = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(L("Custom provider…"))
                        .font(ZType.microSemibold)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverRowHighlight()
        }
    }

    private func candidateRow(_ entry: ProviderCatalogEntry) -> some View {
        let tagText: String = entry.isBuiltInCredentialProvider
            ? L("Built-in")
            : (entry.agentIDs.isEmpty ? "API" : L("Agent"))
        return Button { onSelectCatalogEntry(entry) } label: {
            HStack(spacing: 7) {
                AgentIconView(
                    clientID: entry.iconClientID,
                    size: 16,
                    ringColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                )
                Text(entry.displayName())
                    .font(ZType.captionMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(tagText)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 0.5)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), in: Capsule())
                Spacer(minLength: 4)
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRowHighlight()
    }

    private func existingRow(_ entry: ProviderCatalogEntry, isDetected: Bool) -> some View {
        Button { onFocusExisting(entry.key) } label: {
            HStack(spacing: 7) {
                AgentIconView(
                    clientID: entry.iconClientID,
                    size: 16,
                    ringColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                )
                Text(entry.displayName())
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(isDetected ? L("Detected") : L("Added"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRowHighlight()
    }

    private var customInputRow: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let trimmed = customNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("Create custom provider"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField(L("Provider name (e.g. My Gateway)"), text: $customNameInput)
                    .textFieldStyle(.plain)
                    .font(ZType.caption)
                    .focused(isCustomNameFocused)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05), in: shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09), lineWidth: 0.5)
                    }
                    .onSubmit {
                        if !trimmed.isEmpty { onCreateCustom(trimmed) }
                    }
                Button { onCreateCustom(trimmed) } label: {
                    Text(L("Add"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(Color.accentColor.opacity(trimmed.isEmpty ? 0.42 : 0.92), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(trimmed.isEmpty)
                Button {
                    showCustomInput = false
                    customNameInput = ""
                    isSearchFocused.wrappedValue = true
                } label: {
                    Text(L("Cancel"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(
                    HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 4, cornerRadius: 6, baseOpacity: 0.07)
                )
            }
        }
    }
}
