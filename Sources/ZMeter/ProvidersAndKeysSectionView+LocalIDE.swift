import SwiftUI
import ZMeterCore

extension ProvidersAndKeysSectionView {
    func providerCardTitleStack(for item: ProviderListItem, isExpanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.displayName)
                .font(isExpanded ? ZType.rowTitleBold : ZType.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if store.isLocalIDEProvider(item.key),
               let detectedIDE = store.localIDEQuotaStatus(forProvider: item.key)?.detectedIDE
            {
                Text(detectedIDE)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    func localIDEStatusPanel(
        for item: ProviderListItem,
        colorScheme: ColorScheme,
        onRemove: (() -> Void)?
    ) -> some View {
        let status = store.localIDEQuotaStatus(forProvider: item.key)
        let isTesting = store.isTestingLocalIDEProvider(item.key)
        let panelShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let borderColor = Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09)
        let fillColor = Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03)

        return VStack(alignment: .leading, spacing: 8) {
            localIDEReadOnlyBanner(
                providerKey: item.key,
                status: status,
                colorScheme: colorScheme
            )
            if let sourcePath = status?.displaySourcePath {
                localIDESourceInfoBlock(sourcePath: sourcePath, detectedIDE: status?.detectedIDE)
            }
            localIDEFooterBar(for: item, status: status, isTesting: isTesting, onRemove: onRemove)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(fillColor, in: panelShape)
        .overlay {
            panelShape.strokeBorder(borderColor, lineWidth: 0.5)
        }
    }

    private func localIDESourceInfoBlock(sourcePath: String, detectedIDE: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let detectedIDE {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L("IDE"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.secondary)
                    Text(detectedIDE)
                        .font(ZType.microSemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L("Source"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                Text(sourcePath)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
        }
    }

    private func localIDEFooterBar(
        for item: ProviderListItem,
        status: LocalIDEQuotaMetadata?,
        isTesting: Bool,
        onRemove: (() -> Void)?
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(localIDEMetadataLine(providerKey: item.key, status: status))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            if let onRemove {
                Button(L("Remove"), role: .destructive, action: onRemove)
                    .font(ZType.microMedium)
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 7,
                        verticalPadding: 3,
                        cornerRadius: 6,
                        baseOpacity: 0.06
                    ))
            }

            Button {
                store.testLocalIDEQuotaRead(forProvider: item.key)
            } label: {
                HStack(spacing: 4) {
                    if isTesting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    }
                    Text(isTesting ? L("Reading…") : L("Test Read"))
                        .font(ZType.microSemibold)
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 8,
                verticalPadding: 3.5,
                cornerRadius: 6,
                baseOpacity: 0.11
            ))
            .disabled(store.isTestingAPIKey)
        }
    }

    private func localIDEReadOnlyBanner(
        providerKey: String,
        status: LocalIDEQuotaMetadata?,
        colorScheme: ColorScheme
    ) -> some View {
        let hasError = status?.error != nil
        let iconName = hasError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        let iconColor = hasError ? ZColor.warning(for: colorScheme) : ZColor.positive(for: colorScheme)
        let message: String = if let error = status?.error {
            error.localizedUserMessage()
        } else if providerKey == "jetbrains-ai" {
            L("Reading quotas automatically from local JetBrains IDE data. No API key required.")
        } else {
            L("Reading quotas automatically from local Windsurf app data. No API key required.")
        }

        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(iconColor)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(hasError ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func localIDEMetadataLine(
        providerKey: String,
        status: LocalIDEQuotaMetadata?
    ) -> String {
        let timestamp = status?.lastReadAt ?? store.lastSuccessfulQuotaFetch
        let timeText = formatLocalIDERelativeTime(timestamp, now: store.now())
        let readLabel = String(format: L("Last read: %@"), timeText)
        let summary = status?.metricsSummary
            ?? (providerKey == "jetbrains-ai" ? "Monthly credits" : "Daily & Weekly credits")
        return "\(readLabel) · \(summary)"
    }

    private func formatLocalIDERelativeTime(_ date: Date?, now: Date) -> String {
        guard let date else { return "—" }
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 {
            return L("Just now")
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        return "\(hours)h"
    }
}
