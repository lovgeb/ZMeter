import SwiftUI
import ZMeterCore

/// Renders dismissible upstream provider outage banners in the popover,
/// visually separated from local CLI `quotaHealthBanner` errors.
struct ProviderOutageBannerListView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let incidents = store.visibleProviderIncidents
        if !incidents.isEmpty {
            VStack(spacing: 6) {
                ForEach(incidents) { status in
                    ProviderOutageBannerCard(
                        status: status,
                        lastCheckedAt: store.lastProviderStatusFetch,
                        now: store.statusBarNow,
                        onOpenStatusPage: { store.openProviderStatusPage(for: status) },
                        onDismiss: { store.dismissProviderIncident(for: status.providerKey) }
                    )
                }
            }
        }
    }
}

struct ProviderOutageBannerCard: View {
    let status: ProviderServiceStatus
    var lastCheckedAt: Date?
    var now: Date = .init()
    let onOpenStatusPage: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = SharedQuotaColors.outageColor(for: status.severity, colorScheme: colorScheme)
        let title = bannerTitle
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: severityIconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(ZType.captionSemibold.monospacedDigit())
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(status.summary)
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                BannerDismissButton(action: onDismiss)
            }

            HStack(spacing: 6) {
                Button(action: onOpenStatusPage) {
                    HStack(spacing: 4) {
                        Text(L("Open Status Page"))
                            .font(ZType.microSemibold)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(
                        accent.opacity(colorScheme == .dark ? 0.20 : 0.14),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            accent.opacity(colorScheme == .dark ? 0.36 : 0.30),
                            lineWidth: 0.5
                        )
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
            .padding(.leading, 19)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            accent.opacity(colorScheme == .dark ? 0.11 : 0.09),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accent.opacity(colorScheme == .dark ? 0.30 : 0.24), lineWidth: 0.5)
        }
    }

    var effectiveCheckedAt: Date {
        if let lastCheckedAt, lastCheckedAt > status.checkedAt {
            return lastCheckedAt
        }
        return status.checkedAt
    }

    var bannerTitle: String {
        let base = "\(status.providerName) · \(status.severity.label())"
        let reference = now == .distantPast ? Date() : now
        if let age = QuotaHealthState.staleAgeLabel(since: effectiveCheckedAt, now: reference) {
            return "\(base) · \(age)"
        }
        return base
    }

    private var severityIconName: String {
        switch status.severity {
        case .majorOutage, .partialOutage:
            "exclamationmark.octagon.fill"
        case .degraded:
            "exclamationmark.triangle.fill"
        case .maintenance:
            "wrench.and.screwdriver.fill"
        case .operational:
            "checkmark.circle.fill"
        }
    }
}
