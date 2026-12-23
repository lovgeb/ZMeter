import SwiftUI
import ZMeterCore

/// Inline editor for adding or updating a Keychain-backed webhook destination.
struct QuotaWebhookEditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var label: String
    @Binding var format: WebhookDestinationFormat
    @Binding var providerKey: String?
    @Binding var urlInput: String

    let validationError: WebhookURLValidationError?
    let hasSavedURL: Bool
    let scopeOptions: [(key: String, name: String)]
    let scopeTitle: String
    let onSave: () -> Void
    let onClearURL: (() -> Void)?
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            labelField
            formatAndScopeRow
            keychainURLField
            if let validationError {
                errorRow(validationError)
            }
            actionButtonsRow
        }
    }

    private var labelField: some View {
        let inputShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return TextField(L("Webhook name (optional)"), text: $label)
            .textFieldStyle(.plain)
            .font(ZType.caption)
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045), in: inputShape)
            .overlay {
                inputShape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09),
                    lineWidth: 0.5
                )
            }
    }

    private var formatAndScopeRow: some View {
        HStack(alignment: .center, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(WebhookDestinationFormat.allCases) { item in
                    let selected = format == item
                    Button {
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            format = item
                        }
                    } label: {
                        Text(item.displayTitle())
                            .font(selected ? ZType.microSemibold : ZType.microMedium)
                    }
                    .buttonStyle(FilterPillButtonStyle(isSelected: selected))
                }
            }

            Spacer(minLength: 4)

            Menu {
                Button(L("All providers")) {
                    providerKey = nil
                }
                if !scopeOptions.isEmpty {
                    Divider()
                    ForEach(scopeOptions, id: \.key) { item in
                        Button(item.name) {
                            providerKey = item.key
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(scopeTitle)
                        .font(ZType.microMedium)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.primary.opacity(0.08), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(L("Provider scope"))
        }
    }

    private var keychainURLField: some View {
        let inputShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .center, spacing: 6) {
            SecureField(
                hasSavedURL
                    ? L("Saved in Keychain — enter to replace")
                    : L("Enter webhook URL"),
                text: $urlInput
            )
            .textFieldStyle(.plain)
            .font(ZType.caption)
            .foregroundStyle(.primary)
            .onSubmit(onSave)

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
            inputShape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09),
                lineWidth: 0.5
            )
        }
    }

    private func errorRow(_ error: WebhookURLValidationError) -> some View {
        let critical = ZColor.critical(for: colorScheme)
        return HStack(alignment: .top, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(critical)
                .padding(.top, 1)
            Text(error.localizedMessage())
                .font(ZType.micro)
                .foregroundStyle(critical)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionButtonsRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onSave) {
                Text(L("Save"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.92), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if hasSavedURL, let onClearURL {
                Button(action: onClearURL) {
                    Text(L("Clear URL"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(
                    HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3.5, cornerRadius: 6, baseOpacity: 0.08)
                )
            }

            Spacer(minLength: 0)

            Button(action: onCancel) {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3.5, cornerRadius: 6, baseOpacity: 0.06)
            )
        }
    }
}
