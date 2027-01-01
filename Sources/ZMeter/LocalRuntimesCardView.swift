import SwiftUI
import ZMeterCore

/// Compact popover card displaying active and installed local LLM runtimes
/// (Ollama, LM Studio, oMLX), their loaded models, RAM/VRAM usage, context limits,
/// and daily local token volume.
struct LocalRuntimesCardView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var liveActivityStore: LiveActivityStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme

    private static let maxDisplayedModelsPerRuntime = 4

    private var monitoredKinds: [LocalRuntimeKind] {
        LocalRuntimeKind.allCases.filter { store.isLocalRuntimeMonitored($0) }
    }

    private var snapshotsByKind: [LocalRuntimeKind: LocalRuntimeSnapshot] {
        Dictionary(
            store.localRuntimes.map { ($0.kind, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var runningCount: Int {
        monitoredKinds.filter { snapshotsByKind[$0]?.isRunning == true }.count
    }

    var body: some View {
        let kinds = monitoredKinds
        if !kinds.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                headerRow(totalCount: kinds.count)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(kinds.enumerated()), id: \.element.id) { index, kind in
                        if index > 0 {
                            CardHairline()
                        }
                        runtimeBlock(
                            kind: kind,
                            snapshot: snapshotsByKind[kind]
                        )
                    }
                }
            }
            .cardSurface()
        }
    }

    private func headerRow(totalCount: Int) -> some View {
        let isLive = runningCount > 0
        let statusColor = isLive
            ? ZColor.positive(for: colorScheme)
            : Color.secondary.opacity(0.75)
        let badgeText = isLive
            ? String(format: L("%d/%d live"), runningCount, totalCount)
            : L("Idle")

        return HStack(alignment: .center, spacing: 6) {
            Text(L("LOCAL RUNTIMES"))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 5.5, height: 5.5)
                Text(badgeText)
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(isLive ? statusColor : .secondary)
                    .lineLimit(1)
            }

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
    }

    private func runtimeBlock(
        kind: LocalRuntimeKind,
        snapshot: LocalRuntimeSnapshot?
    ) -> some View {
        let isRunning = snapshot?.isRunning == true
        let models = snapshot?.loadedModels ?? []

        return VStack(alignment: .leading, spacing: 5) {
            runtimeHeaderRow(kind: kind, snapshot: snapshot, isRunning: isRunning)
            if isRunning, !models.isEmpty {
                runtimeModelsList(models)
            }
        }
    }

    private func runtimeHeaderRow(
        kind: LocalRuntimeKind,
        snapshot: LocalRuntimeSnapshot?,
        isRunning: Bool
    ) -> some View {
        let dailyTokens = snapshot?.dailyTokens ?? 0
        let port = snapshot?.port ?? store.quotaSettings.localRuntimeSettings.port(for: kind)
        let reason = snapshot?.statusReason ?? (isRunning ? .running : .stopped)
        let showPort = port != kind.defaultPort || reason.isError
        let dotColor = statusDotColor(for: reason, isRunning: isRunning)
        let tooltip = Self.statusTooltip(for: snapshot, port: port)

        return HStack(alignment: .center, spacing: 6) {
            AgentIconView(clientID: kind.rawValue, size: 14)
            Text(kind.displayName)
                .font(ZType.rowTitleBold)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)

            if showPort {
                Text(":\(port)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)
            runtimeSummaryMetric(
                dailyTokens: dailyTokens,
                snapshot: snapshot,
                reason: reason,
                isRunning: isRunning
            )
        }
        .help(tooltip ?? "")
    }

    @ViewBuilder
    private func runtimeSummaryMetric(
        dailyTokens: Int,
        snapshot: LocalRuntimeSnapshot?,
        reason: LocalRuntimeStatusReason,
        isRunning: Bool
    ) -> some View {
        if dailyTokens > 0 {
            Text("\(Fmt.tokens(dailyTokens)) \(L("tok"))")
                .font(ZType.captionSemibold.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        } else if isRunning, let snapshot, snapshot.totalMemoryBytes > 0 {
            Text(Fmt.memoryBytes(snapshot.totalMemoryBytes))
                .font(ZType.captionSemibold.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if isRunning {
            Text(L("No models loaded"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            HStack(alignment: .center, spacing: 5) {
                runtimeStatusPill(for: reason)
                runtimeRecoveryActionButton(for: reason)
            }
        }
    }

    private func runtimeStatusPill(for reason: LocalRuntimeStatusReason) -> some View {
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
    private func runtimeRecoveryActionButton(for reason: LocalRuntimeStatusReason) -> some View {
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

    private func statusDotColor(for reason: LocalRuntimeStatusReason, isRunning: Bool) -> Color {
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
        for snapshot: LocalRuntimeSnapshot?,
        port: Int,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let snapshot, !snapshot.isRunning else { return nil }
        switch snapshot.statusReason {
        case .timedOut:
            return String(format: L("Timed out on port %d", chinese: chinese), port)
        case let .httpError(statusCode):
            return "\(String(format: L("HTTP %d", chinese: chinese), statusCode)) (:\(port))"
        case .invalidResponse:
            return "\(L("Invalid response", chinese: chinese)) (:\(port))"
        case .stopped, .running:
            return nil
        }
    }

    private func runtimeModelsList(_ models: [LocalRuntimeModel]) -> some View {
        let shownModels = Array(models.prefix(Self.maxDisplayedModelsPerRuntime))
        let overflowCount = max(0, models.count - shownModels.count)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(shownModels) { model in
                modelRow(model)
            }
            if overflowCount > 0 {
                Text(String(format: L("+%d more"), overflowCount))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }
        }
    }

    private func modelRow(_ model: LocalRuntimeModel) -> some View {
        let memoryLabel: String? = model.effectiveMemoryBytes.map { bytes in
            let formatted = Fmt.memoryBytes(bytes)
            return model.usesVRAM ? "\(formatted) VRAM" : "\(formatted) RAM"
        }
        let contextLabel: String? = model.contextLength.map { count in
            "\(Fmt.contextTokens(count)) ctx"
        }

        return HStack(alignment: .center, spacing: 6) {
            Text(model.name)
                .font(ZType.captionMedium)
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.leading, 20)

            Spacer(minLength: 6)

            if let contextLabel {
                metricPill(contextLabel)
            }
            if let memoryLabel {
                metricPill(memoryLabel)
            }
        }
    }

    private func metricPill(_ text: String) -> some View {
        let fill = Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055)
        return Text(text)
            .font(ZType.microMedium.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}
