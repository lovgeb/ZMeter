import AppKit
import SwiftUI
import ZMeterCore

/// Jet-black MacBook notch live activity overlay with hover-expanded two-column tray.
struct NotchHUDView: View {
    @ObservedObject var viewModel: NotchHUDViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct CompactBarLayout {
        let width: CGFloat
        let height: CGFloat
        let hasPhysicalNotch: Bool
        let notchSpacerWidth: CGFloat
        let isExpanded: Bool
    }

    var body: some View {
        let snapshot = viewModel.snapshot
        let compactWidth = viewModel.geometry?.compactWidth ?? NotchGeometry.virtualCompactWidth
        let compactHeight = viewModel.geometry?.compactHeight ?? NotchGeometry.virtualCompactHeight
        let expandedWidth = viewModel.geometry?.expandedPanelWidth ?? NotchGeometry.expandedWidth
        let hasPhysicalNotch = viewModel.geometry?.hasPhysicalNotch ?? false
        let notchSpacerWidth = hasPhysicalNotch ? (viewModel.geometry?.notchWidth ?? 160) : 0
        let shouldReduce = ZMotion.shouldReduce(reduceMotion)
        let layout = CompactBarLayout(
            width: viewModel.isExpanded ? expandedWidth : compactWidth,
            height: compactHeight,
            hasPhysicalNotch: hasPhysicalNotch,
            notchSpacerWidth: notchSpacerWidth,
            isExpanded: viewModel.isExpanded
        )

        VStack(alignment: .center, spacing: 0) {
            compactBar(snapshot: snapshot, layout: layout, reduceMotion: shouldReduce)

            if viewModel.isExpanded {
                NotchHUDExpandedTrayView(
                    snapshot: snapshot,
                    width: expandedWidth,
                    onOpenSettings: viewModel.onOpenSettings
                )
                .transition(
                    shouldReduce
                        ? .identity
                        : .opacity.combined(with: .move(edge: .top))
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(
            shouldReduce ? nil : .spring(response: 0.18, dampingFraction: 0.88),
            value: viewModel.isExpanded
        )
        .onTapGesture {
            viewModel.onOpenPopover?()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Notch Live Activity"))
        .accessibilityHint(L("Hover to expand agents and quotas"))
    }

    private func compactBar(
        snapshot: NotchHUDSnapshot,
        layout: CompactBarLayout,
        reduceMotion: Bool
    ) -> some View {
        let shape = BottomRoundedRect(bottomRadius: layout.isExpanded ? 0 : 10)
        return HStack(alignment: .center, spacing: 0) {
            leftWing(snapshot: snapshot, reduceMotion: reduceMotion)
                .frame(maxWidth: .infinity, alignment: .leading)

            if layout.hasPhysicalNotch, !layout.isExpanded {
                Spacer(minLength: layout.notchSpacerWidth)
                    .frame(width: layout.notchSpacerWidth)
            } else if !layout.hasPhysicalNotch {
                virtualCameraDot()
                    .padding(.horizontal, 8)
            } else {
                Spacer(minLength: 12)
            }

            rightWing(snapshot: snapshot)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(width: layout.width, height: layout.height)
        .background(Color.black, in: shape)
        .overlay {
            if !layout.isExpanded {
                shape.stroke(Color.white.opacity(0.14), lineWidth: 0.6)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func leftWing(snapshot: NotchHUDSnapshot, reduceMotion: Bool) -> some View {
        switch snapshot.priorityState {
        case let .quotaLow(providerName, remainingPercent, isCritical):
            let tint = isCritical ? NotchHUDPalette.critical : NotchHUDPalette.amber
            HStack(spacing: 5) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text("\(providerName) \(remainingPercent)%")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
        case let .agentsWorking(count):
            HStack(spacing: 5) {
                LiveDot(active: true, reduceMotion: reduceMotion)
                    .scaleEffect(0.75)
                    .frame(width: 10, height: 10)
                Text(prefersChinese ? "\(count) 活跃" : "\(count) \(L("active"))")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
            }
        case let .quotaGlance(providerName, _):
            HStack(spacing: 5) {
                Circle()
                    .fill(NotchHUDPalette.emerald.opacity(0.75))
                    .frame(width: 5.5, height: 5.5)
                Text(providerName)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineLimit(1)
            }
        case .idle:
            HStack(spacing: 5) {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.48))
                Text(L("Idle"))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func rightWing(snapshot: NotchHUDSnapshot) -> some View {
        let remaining = snapshot.primaryQuotaRemainingPercent
        let displayed = snapshot.primaryQuotaDisplayedPercent
        if let remaining, let displayed {
            let ringTint = NotchHUDPalette.quotaTint(
                isLow: snapshot.primaryQuotaIsLow,
                isCritical: snapshot.primaryQuotaIsCritical,
                accentIndex: 0
            )
            HStack(spacing: 5) {
                NotchMiniQuotaRing(
                    remainingPercent: remaining,
                    tint: snapshot.isQuotaStale ? NotchHUDPalette.amber : ringTint,
                    size: 13,
                    lineWidth: 2
                )
                Text("\(displayed)%")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(snapshot.primaryQuotaIsLow ? ringTint : Color.white.opacity(0.92))
                    .lineLimit(1)
            }
        } else if snapshot.isQuotaStale {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(NotchHUDPalette.amber)
                Text("—")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.60))
            }
        } else {
            Text("—")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }

    private func virtualCameraDot() -> some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.10))
                .frame(width: 9, height: 9)
                .overlay {
                    Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.5)
                }
            Circle()
                .fill(Color.black)
                .frame(width: 4, height: 4)
        }
    }
}
