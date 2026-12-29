import SwiftUI
import ZMeterCore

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
    var saveTitle: String = L("Save & Test")
    let isTesting: Bool
    let canSave: Bool
    let canClear: Bool
    let onSave: () -> Void
    let onClear: () -> Void
    var canTest: Bool = false
    var isTestingConnection: Bool = false
    var onTest: (() -> Void)?
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onSave) {
                HStack(spacing: 4) {
                    if isTesting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    }
                    Text(isTesting ? L("Testing…") : saveTitle)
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

            if let onTest {
                testConnectionButton(action: onTest)
            }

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

            if let onRemove {
                Button(action: onRemove) {
                    HStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(L("Remove"))
                            .font(ZType.microMedium)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 4,
                    cornerRadius: 6,
                    baseOpacity: 0.06
                ))
            }
        }
    }

    private func testConnectionButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isTestingConnection {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.65)
                }
                Text(isTestingConnection ? L("Testing…") : L("Test"))
                    .font(ZType.microMedium)
                    .foregroundStyle(
                        canTest || isTestingConnection ? Color.accentColor : Color.secondary.opacity(0.6)
                    )
                    .lineLimit(1)
            }
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 9,
            verticalPadding: 4.5,
            cornerRadius: 6,
            baseOpacity: 0.10
        ))
        .disabled(!canTest || isTestingConnection)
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
