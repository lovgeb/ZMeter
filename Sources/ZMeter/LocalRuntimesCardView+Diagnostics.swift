import SwiftUI
import ZMeterCore

extension LocalRuntimesCardView {
    @ViewBuilder
    func headerActionButtons() -> some View {
        Button {
            store.refreshLocalRuntimes(force: true)
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 0,
            verticalPadding: 0,
            cornerRadius: 999,
            baseOpacity: 0.08
        ))
        .help(L("Retry local runtimes"))
        .accessibleIconButton(L("Retry local runtimes"))

        Button {
            store.openLocalRuntimesSettings()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 0,
            verticalPadding: 0,
            cornerRadius: 999,
            baseOpacity: 0.08
        ))
        .help(L("Open Local Runtimes settings"))
        .accessibleIconButton(L("Open Local Runtimes settings"))
    }

    func runtimeStatusPill(for reason: LocalRuntimeStatusReason) -> some View {
        let label = Self.statusLabel(for: reason)
        if !reason.isError {
            return AnyView(
                Text(label)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            )
        }
        let tint: Color = switch reason {
        case .timedOut:
            ZColor.warning(for: colorScheme)
        case .httpError, .invalidResponse:
            ZColor.critical(for: colorScheme)
        case .running, .stopped:
            .secondary
        }
        return AnyView(
            Text(label)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(
                    tint.opacity(colorScheme == .dark ? 0.16 : 0.12),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        tint.opacity(colorScheme == .dark ? 0.34 : 0.26),
                        lineWidth: 0.5
                    )
                }
                .fixedSize()
        )
    }

    @ViewBuilder
    func runtimeRecoveryActionButton(for reason: LocalRuntimeStatusReason) -> some View {
        switch reason {
        case .httpError, .invalidResponse:
            Button {
                store.openLocalRuntimesSettings()
            } label: {
                Text(L("Settings"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 6.5,
                verticalPadding: 2,
                cornerRadius: 999,
                baseOpacity: 0.10
            ))
            .fixedSize()
        case .timedOut, .stopped:
            Button {
                store.refreshLocalRuntimes(force: true)
            } label: {
                Text(L("Retry"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 6.5,
                verticalPadding: 2,
                cornerRadius: 999,
                baseOpacity: 0.10
            ))
            .fixedSize()
        case .running:
            EmptyView()
        }
    }

    func statusDotColor(for reason: LocalRuntimeStatusReason, isRunning: Bool) -> Color {
        if isRunning {
            return ZColor.positive(for: colorScheme)
        }
        switch reason {
        case .timedOut:
            return ZColor.warning(for: colorScheme)
        case .httpError, .invalidResponse:
            return ZColor.critical(for: colorScheme)
        case .running:
            return ZColor.positive(for: colorScheme)
        case .stopped:
            return Color.secondary.opacity(0.42)
        }
    }

    static func statusLabel(
        for reason: LocalRuntimeStatusReason,
        chinese: Bool = prefersChinese
    ) -> String {
        switch reason {
        case .running:
            L("No models loaded", chinese: chinese)
        case .stopped:
            L("Server stopped", chinese: chinese)
        case .timedOut:
            L("Timed out", chinese: chinese)
        case let .httpError(statusCode):
            String(format: L("HTTP %d", chinese: chinese), statusCode)
        case .invalidResponse:
            L("Invalid response", chinese: chinese)
        }
    }

    static func statusTooltip(
        for reason: LocalRuntimeStatusReason,
        port: Int,
        chinese: Bool = prefersChinese
    ) -> String? {
        switch reason {
        case .timedOut:
            String(format: L("Timed out on port %d", chinese: chinese), port)
        case let .httpError(statusCode):
            "\(String(format: L("HTTP %d", chinese: chinese), statusCode)) (:\(port))"
        case .invalidResponse:
            "\(L("Invalid response", chinese: chinese)) (:\(port))"
        case .stopped, .running:
            nil
        }
    }

    static func statusTooltip(
        for snapshot: LocalRuntimeSnapshot?,
        port: Int,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let snapshot, !snapshot.isRunning else { return nil }
        return statusTooltip(for: snapshot.statusReason, port: port, chinese: chinese)
    }
}
