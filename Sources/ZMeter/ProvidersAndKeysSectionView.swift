import SwiftUI
import ZMeterCore

/// Multi-provider Keychain credential editor and local extension host manager
/// embedded inside `QuotaSettingsView` (designed for `popoverWidth = 368pt`).
struct ProvidersAndKeysSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var zAiKeyInputBinding: Binding<String>?

    @State private var expandedProviderKey: String? = "z.ai"
    @State private var providerInputs: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeaderRow
            builtInProvidersList
            LocalExtensionsSectionView()
        }
        .onAppear {
            store.refreshAllProviderKeyStates()
        }
    }

    private var sectionHeaderRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("PROVIDERS & KEYS"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                store.reloadExtensions()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 5, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.07)
            )
            .help(L("Reload local extensions"))

            Button {
                store.openExtensionsFolder()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5, weight: .medium))
                    Text(L("Extensions"))
                        .font(ZType.microMedium)
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.08)
            )
            .help(L("Open Extensions Folder"))
        }
    }

    private var builtInProvidersList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ProviderCredentialRegistry.builtInProviders) { descriptor in
                providerCard(for: descriptor)
            }
        }
    }

    private func providerCard(for descriptor: ProviderCredentialDescriptor) -> some View {
        let isExpanded = expandedProviderKey == descriptor.canonicalKey
        let source = store.keySource(forProvider: descriptor.canonicalKey)
        let cardShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                toggleProvider(descriptor.canonicalKey)
            } label: {
                HStack(alignment: .center, spacing: 6) {
                    Text(descriptor.displayName())
                        .font(isExpanded ? ZType.rowTitleBold : ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    KeySourceBadgeView(source: source)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                providerEditorBody(for: descriptor)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            Color.primary.opacity(colorScheme == .dark ? (isExpanded ? 0.05 : 0.025) : (isExpanded ? 0.035 : 0.02)),
            in: cardShape
        )
        .overlay {
            cardShape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07),
                lineWidth: 0.5
            )
        }
    }

    private func inputBinding(for key: String) -> Binding<String> {
        if key == "z.ai", let zAiKeyInputBinding {
            return zAiKeyInputBinding
        }
        return Binding(
            get: { providerInputs[key] ?? "" },
            set: { providerInputs[key] = $0 }
        )
    }

    private func providerEditorBody(for descriptor: ProviderCredentialDescriptor) -> some View {
        let key = descriptor.canonicalKey
        let binding = inputBinding(for: key)
        let inputValue = binding.wrappedValue
        let trimmed = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let isTesting = store.isTestingKeyTarget("provider:\(key)")
        let hasKeychain = store.hasKeychainKey(forProvider: key)
        let canSave = !trimmed.isEmpty && !store.isTestingAPIKey
        let canClear = (hasKeychain || !inputValue.isEmpty) && !store.isTestingAPIKey
        let placeholder = hasKeychain
            ? L("Saved in Keychain — enter to replace")
            : descriptor.inputPlaceholder()

        return VStack(alignment: .leading, spacing: 6) {
            KeychainSecretFieldView(
                placeholder: placeholder,
                text: binding,
                onSubmit: {
                    guard canSave else { return }
                    submitProviderKey(for: key)
                }
            )
            KeychainActionRowView(
                isTesting: isTesting,
                canSave: canSave,
                canClear: canClear,
                onSave: { submitProviderKey(for: key) },
                onClear: {
                    binding.wrappedValue = ""
                    if hasKeychain {
                        store.clearSavedAPIKey(forProvider: key)
                    }
                }
            )
            if let notice = store.statusNotice(forProvider: key) {
                CredentialStatusNoticeView(notice: notice)
            }
        }
    }

    private func toggleProvider(_ key: String) {
        let nextKey = expandedProviderKey == key ? nil : key
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim) { expandedProviderKey = nextKey }
        } else {
            expandedProviderKey = nextKey
        }
    }

    private func submitProviderKey(for key: String) {
        let binding = inputBinding(for: key)
        let value = binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task { @MainActor in
            let saved = await store.saveAndTestAPIKey(value, forProvider: key)
            if saved, binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) == value {
                binding.wrappedValue = ""
            }
        }
    }
}

struct KeySourceBadgeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let source: APIKeySource

    var body: some View {
        if source == .none {
            Text(source.displayLabel())
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            let positiveColor = ZColor.positive(for: colorScheme)
            HStack(spacing: 4) {
                Circle()
                    .fill(positiveColor)
                    .frame(width: 5.5, height: 5.5)
                Text(source.displayLabel())
                    .font(ZType.microMedium)
                    .foregroundStyle(positiveColor)
                    .lineLimit(1)
            }
        }
    }
}

struct KeychainSecretFieldView: View {
    @Environment(\.colorScheme) private var colorScheme
    let placeholder: String
    @Binding var text: String
    let onSubmit: () -> Void

    var body: some View {
        let inputShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(alignment: .center, spacing: 6) {
            SecureField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(ZType.caption)
                .foregroundStyle(.primary)
                .onSubmit(onSubmit)

            HStack(spacing: 3) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9, weight: .medium))
                Text(L("Keychain"))
                    .font(ZType.micro)
            }
            .foregroundStyle(Color.secondary.opacity(0.85))
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045), in: inputShape)
        .overlay {
            inputShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09), lineWidth: 0.5)
        }
    }
}

struct KeychainActionRowView: View {
    let isTesting: Bool
    let canSave: Bool
    let canClear: Bool
    let onSave: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onSave) {
                HStack(spacing: 4) {
                    if isTesting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    }
                    Text(isTesting ? L("Testing…") : L("Save & Test"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(Color.accentColor.opacity(canSave ? 0.92 : 0.42), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSave)

            Button(action: onClear) {
                Text(L("Clear"))
                    .font(ZType.microMedium)
                    .foregroundStyle(canClear ? Color.primary : Color.secondary.opacity(0.6))
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 9,
                verticalPadding: 4.5,
                cornerRadius: 6,
                baseOpacity: 0.10
            ))
            .disabled(!canClear)

            Spacer(minLength: 0)
        }
    }
}

struct CredentialStatusNoticeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let notice: Store.QuotaStatusNotice

    var body: some View {
        let noticeColor: Color = switch notice.kind {
        case .success: ZColor.positive(for: colorScheme)
        case .warning: ZColor.warning(for: colorScheme)
        case .error: ZColor.critical(for: colorScheme)
        }
        let noticeIcon = notice.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        HStack(alignment: .top, spacing: 4) {
            Image(systemName: noticeIcon)
                .font(.system(size: 10))
                .foregroundStyle(noticeColor)
                .padding(.top, 1)
            Text(notice.message)
                .font(ZType.micro)
                .foregroundStyle(noticeColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
