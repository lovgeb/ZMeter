import AppKit
import SwiftUI
import ZMeterCore

enum NotchHUDPalette {
    static let emerald = Color(red: 0.31, green: 0.87, blue: 0.64)
    static let indigo = Color(red: 0.75, green: 0.76, blue: 1.0)
    static let cyan = Color(red: 0.30, green: 0.84, blue: 0.96)
    static let amber = Color(red: 0.96, green: 0.65, blue: 0.14)
    static let critical = Color(red: 1.0, green: 0.38, blue: 0.34)

    static func quotaTint(isLow: Bool, isCritical: Bool, accentIndex: Int) -> Color {
        if isCritical {
            return critical
        }
        if isLow {
            return amber
        }
        switch accentIndex % 3 {
        case 0: return emerald
        case 1: return indigo
        default: return cyan
        }
    }
}

@MainActor
final class NotchHUDViewModel: ObservableObject {
    @Published var snapshot: NotchHUDSnapshot = .empty
    @Published var geometry: NotchGeometry?
    @Published var isExpanded = false

    var onOpenPopover: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onToggleExpanded: (() -> Void)?
    var onCollapse: (() -> Void)?
}

/// Custom shape with flat top edge and rounded bottom corners, compatible with macOS 13+.
struct BottomRoundedRect: Shape {
    let bottomRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(bottomRadius, min(rect.width / 2, rect.height))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addArc(
            center: CGPoint(x: rect.maxX - radius, y: rect.maxY - radius),
            radius: radius,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addArc(
            center: CGPoint(x: rect.minX + radius, y: rect.maxY - radius),
            radius: radius,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Miniature circular progress ring used in the Notch HUD compact bar and expanded tray.
struct NotchMiniQuotaRing: View {
    let displayedPercent: Double
    let tint: Color
    var size: CGFloat = 14
    var lineWidth: CGFloat = 2

    static func trimFraction(for displayedPercent: Double) -> Double {
        guard displayedPercent.isFinite else { return 0 }
        return min(max(displayedPercent, 0), 100) / 100.0
    }

    var body: some View {
        let clamped = Self.trimFraction(for: displayedPercent)
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

/// Two-column expanded hover tray listing up to three active agents and three tracked quotas.
struct NotchHUDExpandedTrayView: View {
    let snapshot: NotchHUDSnapshot
    let width: CGFloat
    let onOpenSettings: (() -> Void)?
    var onCollapse: (() -> Void)?

    var body: some View {
        let shape = BottomRoundedRect(bottomRadius: 14)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                agentsColumn
                    .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 0.5)
                    .padding(.vertical, 2)

                quotasColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.5)

            footerStrip
        }
        .frame(width: width)
        .background(Color.black.opacity(0.96), in: shape)
        .overlay {
            shape.stroke(Color.white.opacity(0.16), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }

    private var footerStrip: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("Click to open ZMeter"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.56))
            Spacer()
            Button {
                onCollapse?()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(L("Collapse"))
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(Color.white.opacity(0.72))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Collapse tray"))
            Button {
                onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibleIconButton(L("Settings"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.03))
    }

    private var agentsColumn: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L("Active Agents"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.58))

            if snapshot.agents.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.42))
                    Text(L("All agents idle"))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.50))
                }
                .padding(.vertical, 6)
            } else {
                ForEach(snapshot.agents) { agent in
                    agentRow(agent)
                }
            }
        }
    }

    private func agentRow(_ agent: NotchHUDAgentRow) -> some View {
        let detail = if let model = agent.topModel, !model.isEmpty {
            "\(model) · \(agent.tokenSummary)"
        } else {
            agent.tokenSummary
        }
        return HStack(alignment: .center, spacing: 8) {
            AgentIconView(clientID: agent.id, size: 22)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10, weight: .regular, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Circle()
                .fill(NotchHUDPalette.emerald)
                .frame(width: 5.5, height: 5.5)
        }
        .padding(.vertical, 2)
    }

    private var quotasColumn: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Text(L("Quotas"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                if snapshot.isQuotaStale {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(NotchHUDPalette.amber)
                }
            }

            if snapshot.quotas.isEmpty {
                Text(L("No quota data"))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.50))
                    .padding(.vertical, 6)
            } else {
                ForEach(snapshot.quotas) { quota in
                    quotaRow(quota)
                }
            }
        }
    }

    private func quotaRow(_ quota: NotchHUDQuotaRow) -> some View {
        let tint = NotchHUDPalette.quotaTint(
            isLow: quota.isLow,
            isCritical: quota.isCritical,
            accentIndex: quota.accentIndex
        )
        return HStack(alignment: .center, spacing: 7) {
            NotchMiniQuotaRing(
                displayedPercent: Double(quota.displayedPercent),
                tint: tint,
                size: 15,
                lineWidth: 2
            )
            Text(quota.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(quota.percentCaption)
                .font(.system(size: 10, weight: .medium, design: .monospaced).monospacedDigit())
                .foregroundStyle(quota.isLow ? tint : Color.white.opacity(0.64))
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

/// Compact inline preview strip rendered inside `QuotaSettingsView`'s NOTCH HUD section.
struct NotchHUDSettingsPreview: View {
    let snapshot: NotchHUDSnapshot
    let isEnabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = BottomRoundedRect(bottomRadius: 8)
        let previewActiveCount = max(snapshot.activeAgentCount, 2)
        let fallbackPercent = snapshot.quotaOrientation == .used ? 28 : 72
        let previewPercent = snapshot.primaryQuotaDisplayedPercent ?? fallbackPercent
        let ringTint = NotchHUDPalette.quotaTint(
            isLow: snapshot.primaryQuotaIsLow,
            isCritical: snapshot.primaryQuotaIsCritical,
            accentIndex: 0
        )

        HStack(alignment: .center, spacing: 0) {
            HStack(spacing: 4) {
                Circle()
                    .fill(NotchHUDPalette.emerald)
                    .frame(width: 5, height: 5)
                Text(prefersChinese ? "\(previewActiveCount) 活跃" : "\(previewActiveCount) \(L("active"))")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.90))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Circle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 7, height: 7)
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                NotchMiniQuotaRing(
                    displayedPercent: Double(previewPercent),
                    tint: ringTint,
                    size: 11,
                    lineWidth: 1.8
                )
                Text("\(previewPercent)%")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.90))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 186, height: 22)
        .background(Color.black, in: shape)
        .overlay {
            shape.stroke(Color.white.opacity(0.16), lineWidth: 0.5)
        }
        .opacity(isEnabled ? 1.0 : 0.45)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: isEnabled)
    }
}
