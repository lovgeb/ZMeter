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
    let pendingClearURL: Bool
    let scopeOptions: [(key: String, name: String)]
    let scopeTitle: String
    let onSave: () -> Void
    let onClearURL: (() -> Void)?
    let onUndoClearURL: (() -> Void)?
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            labelField
            formatAndScopeRow
            keychainURLField
            if let validationError {
                WebhookValidationErrorRow(error: validationError)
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
            if pendingClearURL {
                pendingClearBanner
            } else {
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

    private var pendingClearBanner: some View {
        let warning = ZColor.warning(for: colorScheme)
        return HStack(alignment: .center, spacing: 6) {
            Text(L("URL marked for removal on Save"))
                .font(ZType.microMedium)
                .foregroundStyle(warning)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(warning.opacity(colorScheme == .dark ? 0.16 : 0.12), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(warning.opacity(0.35), lineWidth: 0.5)
                }
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if let onUndoClearURL {
                Button(action: onUndoClearURL) {
                    Text(L("Undo"))
                        .font(ZType.microMedium)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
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

            if hasSavedURL, !pendingClearURL, let onClearURL {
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

struct WebhookValidationErrorRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let error: WebhookURLValidationError

    var body: some View {
        let critical = ZColor.critical(for: colorScheme)
        HStack(alignment: .top, spacing: 4) {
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
}

struct WebhookDeleteConfirmationStrip: View {
    @Environment(\.colorScheme) private var colorScheme

    let destinationTitle: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        let critical = ZColor.critical(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let prompt = String(format: L("Delete %@ and its Keychain URL?"), destinationTitle)

        HStack(alignment: .center, spacing: 6) {
            Text(prompt)
                .font(ZType.microMedium)
                .foregroundStyle(critical)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onCancel) {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10)
            )
            .fixedSize()

            Button(action: onConfirm) {
                Text(L("Delete"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(critical.opacity(0.92), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(critical.opacity(colorScheme == .dark ? 0.14 : 0.09), in: shape)
        .overlay {
            shape.strokeBorder(critical.opacity(0.28), lineWidth: 0.5)
        }
    }
}

struct WebhookFormatBadge: View {
    let format: WebhookDestinationFormat

    var body: some View {
        Text(format.displayTitle())
            .font(ZType.micro)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

struct WebhookDeliveryStatusLine: View {
    @Environment(\.colorScheme) private var colorScheme

    let status: WebhookDeliveryStatus?
    let hasURL: Bool

    private static let deliveryTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        if let status {
            switch status {
            case let .succeeded(date):
                let positive = ZColor.positive(for: colorScheme)
                let stamp = Self.deliveryTimeFormatter.string(from: date)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(positive)
                    Text("\(L("Delivered")) \(stamp)")
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(positive)
                        .lineLimit(1)
                }
            case let .failed(message, _):
                let critical = ZColor.critical(for: colorScheme)
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(critical)
                    Text(message)
                        .font(ZType.micro)
                        .foregroundStyle(critical)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else if !hasURL {
            Text(L("URL not set"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
